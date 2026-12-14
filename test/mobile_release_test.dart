// 作者 SHIXIAOYANG，2026/12/14。
import 'dart:ffi';
import 'dart:io';

import 'package:apexduanju/services/mobile_release.dart';
import 'package:apexduanju/services/update_downloader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final hash = 'd' * 64;
  final profile = 'a' * 64;
  final ios = MobileRelease.directory(ios: true, profile: profile);
  final android = MobileRelease.directory(ios: false);
  Map<String, dynamic> manifest(String platform) => {
    'platform': platform,
    'bundleId': 'com.apex.apexduanju',
    'version': '1.9.2',
    'notes': '正式版本',
    'expires': '2030-01-01T00:00:00Z',
    'files': {
      for (final key in ['ios', 'arm64-v8a', 'armeabi-v7a'])
        key: {'size': 6, 'sha256': hash},
    },
  };

  test('iOS 只启动本机描述文件对应的同源清单，不接受清单提供的外部地址', () {
    final data = manifest('ios')..['url'] = 'https://invalid.example/wrong.apk';
    final update = MobileRelease.parse(
      data,
      ios,
      '1.9.1',
      asset: 'ios',
      now: DateTime.utc(2026),
    )!;
    expect(update.url.scheme, 'itms-services');
    expect(update.url.queryParameters['action'], 'download-manifest');
    expect(
      update.url.queryParameters['url'],
      '${MobileRelease.base}ios/$profile/releases/1.9.2/manifest.plist',
    );
    expect(MobileRelease.parse(data, ios, '1.9.2', asset: 'ios'), isNull);
    expect(MobileRelease.parse(data, ios, '2.0.0', asset: 'ios'), isNull);
    expect(
      () => MobileRelease.parse(
        data,
        ios,
        '1.9.1',
        asset: 'ios',
        now: DateTime.utc(2031),
      ),
      throwsFormatException,
    );
  });

  test('拒绝缺少描述文件、非 HTTPS 地址、平台串包、错误摘要和非法版本', () {
    expect(() => MobileRelease.directory(ios: true), throwsFormatException);
    expect(
      () =>
          MobileRelease.directory(ios: false, root: 'http://example.invalid/'),
      throwsFormatException,
    );
    expect(
      () =>
          MobileRelease.parse(manifest('android'), ios, '1.9.1', asset: 'ios'),
      throwsFormatException,
    );
    final data = manifest('android')..['version'] = '../file';
    expect(
      () => MobileRelease.parse(data, android, '1.9.1', asset: 'arm64-v8a'),
      throwsFormatException,
    );
    data['version'] = '1.9.2';
    data['files']['arm64-v8a']['sha256'] = 'bad';
    expect(
      () => MobileRelease.parse(data, android, '1.9.1', asset: 'arm64-v8a'),
      throwsFormatException,
    );
  });

  test('Android 按分包 ABI 选择版本目录，未知架构不回退', () {
    expect(MobileRelease.androidAbi(Abi.androidArm), 'armeabi-v7a');
    expect(MobileRelease.androidAbi(Abi.androidArm64), 'arm64-v8a');
    expect(
      () => MobileRelease.androidAbi(Abi.androidX64),
      throwsFormatException,
    );
    for (final abi in ['arm64-v8a', 'armeabi-v7a']) {
      final update = MobileRelease.parse(
        manifest('android'),
        android,
        '1.9.1',
        asset: abi,
      )!;
      expect(
        update.url.toString(),
        '${android}releases/1.9.2/ApexDrama-v1.9.2-$abi.apk',
      );
    }
  });

  group('移动端下载', () {
    late HttpServer server;
    late Directory temp;
    late File part;
    late Uri url;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('apex-ota-test');
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      url = Uri.parse('http://127.0.0.1:${server.port}/app.apk');
      part = File.fromUri(temp.uri.resolve('apexduanju-update-$hash.apk.part'));
      await part.writeAsString('abc');
    });
    tearDown(() async {
      await server.close(force: true);
      await temp.delete(recursive: true);
    });
    Future<File> download() => UpdateDownloader.downloadApk(
      url,
      hash,
      6,
      directory: temp,
      onProgress: (_) {},
    );
    void respond(HttpRequest request) {
      expect(request.headers.value('range'), 'bytes=3-');
      request.response.statusCode = 206;
      request.response.headers.set('Content-Range', 'bytes 3-5/6');
      request.response.write('def');
      request.response.close();
    }

    test('206 续传拼接为完整安装包', () async {
      server.listen(respond);
      final apk = await download();
      expect(await apk.readAsString(), 'abcdef');
      expect(await part.exists(), isFalse);
    });
    test('只清理旧更新缓存，保留当前续传文件和其他下载', () async {
      final stale = File.fromUri(
        temp.uri.resolve('apexduanju-update-${'1' * 64}.apk'),
      );
      final other = File.fromUri(temp.uri.resolve('unrelated.apk'));
      await stale.writeAsString('old');
      await other.writeAsString('other');
      server.listen(respond);
      await download();
      expect(await stale.exists(), isFalse);
      expect(await other.readAsString(), 'other');
    });
    test('不支持 Range 时从头写入', () async {
      server.listen((request) {
        request.response.write('123456');
        request.response.close();
      });
      final apk = await download();
      expect(await apk.readAsString(), '123456');
    });
    test('错误区间不会生成可用安装包', () async {
      server.listen((request) {
        request.response.statusCode = 206;
        request.response.close();
      });
      await expectLater(download(), throwsA(isA<HttpException>()));
      expect(await part.readAsString(), 'abc');
    });
  });
}
