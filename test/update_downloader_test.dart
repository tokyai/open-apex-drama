import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:apexduanju/services/update_downloader.dart';
import 'package:apexduanju/services/update_manifest.dart' show UpdateTarget;
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';

String shaOf(String text) => crypto.sha256.convert(text.codeUnits).toString();

/// 起一个固定回包的本地源；[delay] 用来模拟慢镜像。
Future<HttpServer> serve(
  String body, {
  Duration delay = Duration.zero,
}) async {
  final HttpServer server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  unawaited(
    server.forEach((HttpRequest request) async {
      await Future<void>.delayed(delay);
      request.response
        ..statusCode = HttpStatus.ok
        ..headers.contentLength = body.length;
      request.response.add(body.codeUnits);
      await request.response.close();
    }),
  );
  return server;
}

void main() {
  late Directory tempDir;
  late HttpServer server;
  late String assetUrl;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('update_downloader_');
    server = await serve('fake-apk-content');
    assetUrl = 'http://127.0.0.1:${server.port}/ApexDrama-v9.9.9-arm64-v8a.apk';
  });

  tearDown(() async {
    await server.close(force: true);
    // 落选流可能还在收尾、句柄未释放，删不掉就留给系统临时目录清理。
    try {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  });

  test('下载完成后写正式文件，二次调用直接复用不再请求', () async {
    final String? first = await UpdateDownloader.download(
      assetUrl,
      directory: tempDir,
      urls: <String>[assetUrl],
      expectedSha256: shaOf('fake-apk-content'),
    );
    expect(first, isNotNull);
    expect(File(first!).readAsStringSync(), 'fake-apk-content');
    // 完成后不应残留 .part
    expect(File('$first.part').existsSync(), isFalse);

    // 关掉服务端，若仍去下载会失败；能拿到路径说明走了复用分支。
    await server.close(force: true);
    final String? second = await UpdateDownloader.download(
      assetUrl,
      directory: tempDir,
      urls: <String>[assetUrl],
      expectedSha256: shaOf('fake-apk-content'),
    );
    expect(second, first);
    expect(File(second!).readAsStringSync(), 'fake-apk-content');
  });

  test('下载失败不留下可复用的正式文件', () async {
    final String badUrl = 'http://127.0.0.1:1/ApexDrama-v9.9.9-arm64-v8a.apk';
    final String? path = await UpdateDownloader.download(
      badUrl,
      directory: tempDir,
      urls: <String>[badUrl],
      expectedSha256: shaOf('whatever'),
    );
    expect(path, isNull);
    expect(tempDir.listSync(), isEmpty);
  });

  test('多路并发：先下完且对得上摘要的候选胜出，不等慢的那路', () async {
    final HttpServer slow = await serve(
      'slow-mirror',
      delay: const Duration(milliseconds: 400),
    );
    final HttpServer fast = await serve('fast-mirror');
    addTearDown(() async {
      slow.close(force: true);
      fast.close(force: true);
    });

    final String? path = await UpdateDownloader.download(
      assetUrl,
      directory: tempDir,
      urls: <String>[
        'http://127.0.0.1:${slow.port}/pkg',
        'http://127.0.0.1:${fast.port}/pkg',
      ],
      expectedSha256: shaOf('fast-mirror'),
    );
    expect(path, isNotNull);
    expect(File(path!).readAsStringSync(), 'fast-mirror');
    // 落选流清理完成后不残留任何 .part
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(
      tempDir.listSync().where((FileSystemEntity e) => e.path.endsWith('.part')),
      isEmpty,
    );
  });

  test('多路全部失败返回 null 且不留文件', () async {
    final String? path = await UpdateDownloader.download(
      assetUrl,
      directory: tempDir,
      urls: <String>[
        'http://127.0.0.1:1/a.apk',
        'http://127.0.0.1:1/b.apk',
      ],
      expectedSha256: shaOf('x'),
    );
    expect(path, isNull);
    expect(tempDir.listSync(), isEmpty);
  });

  group('完整性校验', () {
    test('有可信摘要：被污染的快路作废，干净的慢路照常落盘', () async {
      final HttpServer rogue = await serve('trojan');
      final HttpServer clean = await serve(
        'clean',
        delay: const Duration(milliseconds: 300),
      );
      addTearDown(() async {
        rogue.close(force: true);
        clean.close(force: true);
      });

      final List<UpdatePhase> phases = <UpdatePhase>[];
      final String? path = await UpdateDownloader.download(
        assetUrl,
        directory: tempDir,
        urls: <String>[
          'http://127.0.0.1:${rogue.port}/pkg',
          'http://127.0.0.1:${clean.port}/pkg',
        ],
        expectedSha256: shaOf('clean'),
        onPhase: phases.add,
      );
      expect(path, isNotNull);
      expect(File(path!).readAsStringSync(), 'clean');
      // 下完先进入校验阶段，界面据此切换提示。
      expect(phases, contains(UpdatePhase.verifying));
    });

    test('有可信摘要：所有候选都对不上则返回 null 且不留文件', () async {
      final String? path = await UpdateDownloader.download(
        assetUrl,
        directory: tempDir,
        urls: <String>[assetUrl],
        expectedSha256: shaOf('official-bytes'),
      );
      expect(path, isNull);
      expect(tempDir.listSync(), isEmpty);
    });

    test('两路几乎同时下完：只落盘一份，落选的收尾不抛未处理异常', () async {
      final HttpServer a = await serve('same-bytes');
      final HttpServer b = await serve('same-bytes');
      addTearDown(() async {
        a.close(force: true);
        b.close(force: true);
      });
      for (int round = 0; round < 5; round++) {
        final String? path = await UpdateDownloader.download(
          'http://127.0.0.1:${server.port}/pkg-r$round.apk',
          directory: tempDir,
          urls: <String>[
            'http://127.0.0.1:${a.port}/pkg-r$round.apk',
            'http://127.0.0.1:${b.port}/pkg-r$round.apk',
          ],
          expectedSha256: shaOf('same-bytes'),
        );
        expect(path, isNotNull);
        expect(File(path!).readAsStringSync(), 'same-bytes');
        // 只留正式文件与它的已校验标记，没有第二份、没有 .part。
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(
          tempDir.listSync().where((FileSystemEntity e) => e.path.endsWith('.part')),
          isEmpty,
        );
        expect(
          tempDir.listSync().where((FileSystemEntity e) => !e.path.endsWith('.sha256')),
          hasLength(round + 1),
        );
      }
    });

    test('没有可信摘要：两家独立来源字节一致才落盘', () async {
      final HttpServer a = await serve('same-bytes');
      final HttpServer b = await serve('same-bytes');
      addTearDown(() async {
        a.close(force: true);
        b.close(force: true);
      });

      final String? path = await UpdateDownloader.download(
        assetUrl,
        directory: tempDir,
        // 主机名不同才算两家来源。
        urls: <String>[
          'http://localhost:${a.port}/pkg',
          'http://127.0.0.1:${b.port}/pkg',
        ],
      );
      expect(path, isNotNull);
      expect(File(path!).readAsStringSync(), 'same-bytes');
    });

    test('没有可信摘要：两家字节不一致则谁也不落盘', () async {
      final HttpServer a = await serve('aaa');
      final HttpServer b = await serve('bbb');
      addTearDown(() async {
        a.close(force: true);
        b.close(force: true);
      });

      final String? path = await UpdateDownloader.download(
        assetUrl,
        directory: tempDir,
        urls: <String>[
          'http://localhost:${a.port}/pkg',
          'http://127.0.0.1:${b.port}/pkg',
        ],
      );
      expect(path, isNull);
      expect(tempDir.listSync(), isEmpty);
    });

    test('没有可信摘要：只剩一家来源时不落盘', () async {
      final String? path = await UpdateDownloader.download(
        assetUrl,
        directory: tempDir,
        urls: <String>[assetUrl],
      );
      expect(path, isNull);
      expect(tempDir.listSync(), isEmpty);
    });

    test('没有可信摘要：同一家的两个地址不算两家', () async {
      final HttpServer other = await serve('fake-apk-content');
      addTearDown(() => other.close(force: true));

      final String? path = await UpdateDownloader.download(
        assetUrl,
        directory: tempDir,
        urls: <String>[assetUrl, 'http://127.0.0.1:${other.port}/pkg'],
      );
      expect(path, isNull);
      expect(tempDir.listSync(), isEmpty);
    });

    test('缓存复用只认带已校验标记且内容未变的文件', () async {
      const String name = 'ApexDrama-v9.9.9-arm64-v8a.apk';
      final File stale = File(
        '${tempDir.path}${Platform.pathSeparator}apexduanju-update-$name',
      );
      final File marker = File('${stale.path}.sha256');

      // 旧版本下载的包：没有标记，服务端已关也必须重新下载（而不是直接用）。
      stale.writeAsStringSync('leftover');
      await server.close(force: true);
      expect(
        await UpdateDownloader.download(
          assetUrl,
          directory: tempDir,
          urls: <String>[assetUrl],
        ),
        isNull,
      );
      expect(stale.existsSync(), isFalse);

      // 正常下到一份带标记的包，改了内容后不能再当缓存用，要重新下载。
      server = await serve('fake-apk-content');
      assetUrl = 'http://127.0.0.1:${server.port}/$name';
      final String? good = await UpdateDownloader.download(
        assetUrl,
        directory: tempDir,
        urls: <String>[assetUrl],
        expectedSha256: shaOf('fake-apk-content'),
      );
      expect(good, isNotNull);
      expect(marker.existsSync(), isTrue);
      stale.writeAsStringSync('tampered');
      final String? again = await UpdateDownloader.download(
        assetUrl,
        directory: tempDir,
        urls: <String>[assetUrl],
        expectedSha256: shaOf('fake-apk-content'),
      );
      expect(again, good);
      expect(stale.readAsStringSync(), 'fake-apk-content');
    });

    test('缓存复用也要服从本次传入的可信摘要', () async {
      const String name = 'ApexDrama-v9.9.9-arm64-v8a.apk';
      final File cached = File(
        '${tempDir.path}${Platform.pathSeparator}apexduanju-update-$name',
      )..writeAsStringSync('old-bytes');
      File('${cached.path}.sha256').writeAsStringSync(shaOf('old-bytes'));

      server = await serve('new-bytes');
      assetUrl = 'http://127.0.0.1:${server.port}/$name';
      final String? path = await UpdateDownloader.download(
        assetUrl,
        directory: tempDir,
        urls: <String>[assetUrl],
        expectedSha256: shaOf('new-bytes'),
      );
      expect(path, isNotNull);
      expect(File(path!).readAsStringSync(), 'new-bytes');
    });

    test('资产名带路径分隔符或 .. 直接返回 null', () async {
      final String? path = await UpdateDownloader.download(
        'http://127.0.0.1:${server.port}/..%2Fevil.apk',
        directory: tempDir,
        urls: <String>['http://127.0.0.1:${server.port}/..%2Fevil.apk'],
        expectedSha256: shaOf('x'),
      );
      expect(path, isNull);
      expect(tempDir.listSync(), isEmpty);
    });

    test('落盘的文件只有符合本平台约定命名才算可安装', () {
      const String version = '9.9.9';
      const String dir = r'C:\Temp';
      bool openable(String name, UpdateTarget target) =>
          UpdateDownloader.isOpenablePackage(
            '$dir${Platform.pathSeparator}${UpdateDownloader.filePrefix}$name',
            version: version,
            target: target,
          );

      expect(
        openable('ApexDrama-v9.9.9-arm64-v8a.apk', UpdateTarget.android),
        isTrue,
      );
      expect(
        openable('ApexDrama-9.9.9-windows-x64-setup.exe', UpdateTarget.windows),
        isTrue,
      );
      // 发布页被当成安装包存下来、别的平台的包、换皮脚本都不认。
      expect(openable('latest', UpdateTarget.windows), isFalse);
      expect(
        openable('ApexDrama-v9.9.9-arm64-v8a.apk', UpdateTarget.windows),
        isFalse,
      );
      expect(openable('evil.bat', UpdateTarget.windows), isFalse);
      expect(
        openable('ApexDrama-v9.9.8-arm64-v8a.apk', UpdateTarget.android),
        isFalse,
      );
      // 不是下载器自己的命名前缀也不认。
      expect(
        UpdateDownloader.isOpenablePackage(
          '$dir${Platform.pathSeparator}ApexDrama-v9.9.9-arm64-v8a.apk',
          version: version,
          target: UpdateTarget.android,
        ),
        isFalse,
      );
    });
  });

  group('stall 计时器', () {
    late HttpServer trickle;

    test('整体耗时超过 stall 时长但持续有数据，仍能下完', () async {
      // 分块必须够大：HttpResponse 会把小写入攒进缓冲区，1 字节一块在
      // 客户端会被合并成一次读取，测不出「逐块重置」。
      const int chunks = 8;
      const int chunkSize = 65536;
      trickle = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => trickle.close(force: true));
      final BytesBuilder bytes = BytesBuilder(copy: false);
      unawaited(
        trickle.forEach((HttpRequest request) async {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentLength = chunks * chunkSize;
          for (int i = 0; i < chunks; i++) {
            request.response.add(List<int>.filled(chunkSize, 65 + i));
            await request.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 150));
          }
          await request.response.close();
        }),
      );
      for (int i = 0; i < chunks; i++) {
        bytes.add(List<int>.filled(chunkSize, 65 + i));
      }

      final String? path = await UpdateDownloader.download(
        'http://127.0.0.1:${trickle.port}/pkg',
        directory: tempDir,
        urls: <String>['http://127.0.0.1:${trickle.port}/pkg'],
        stallTimeout: const Duration(milliseconds: 400),
        expectedSha256: crypto.sha256.convert(bytes.takeBytes()).toString(),
      );
      expect(path, isNotNull);
      expect(File(path!).lengthSync(), chunks * chunkSize);
    });

    test('中途长时间收不到数据会被判定卡死并清理半截文件', () async {
      trickle = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => trickle.close(force: true));
      unawaited(
        trickle.forEach((HttpRequest request) async {
          request.response
            ..statusCode = HttpStatus.ok
            ..headers.contentLength = 1024;
          request.response.add(<int>[1, 2, 3]);
          await request.response.flush();
          await Future<void>.delayed(const Duration(seconds: 2));
          await request.response.close();
        }),
      );

      final String? path = await UpdateDownloader.download(
        'http://127.0.0.1:${trickle.port}/pkg',
        directory: tempDir,
        urls: <String>['http://127.0.0.1:${trickle.port}/pkg'],
        stallTimeout: const Duration(milliseconds: 300),
        expectedSha256: crypto.sha256.convert(<int>[1, 2, 3]).toString(),
      );
      expect(path, isNull);
      expect(tempDir.listSync(), isEmpty);
    });

    test('卡死清理后迟到的数据不会写进已关闭的 sink', () async {
      final HttpServer stalling = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => stalling.close(force: true));
      unawaited(
        stalling.forEach((HttpRequest request) async {
          try {
            request.response
              ..statusCode = HttpStatus.ok
              ..headers.contentLength = 10;
            request.response.add(<int>[1, 2, 3]);
            await request.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 700));
            request.response.add(<int>[4, 5, 6, 7, 8, 9, 10]);
            await request.response.flush();
            await request.response.close();
          } catch (_) {
            // 客户端取消订阅 / 断开后写入失败属预期。
          }
        }),
      );
      final HttpServer good = await serve(
        'good-bytes',
        delay: const Duration(milliseconds: 1500),
      );
      addTearDown(() => good.close(force: true));

      final List<Object> zoneErrors = <Object>[];
      await runZonedGuarded(
        () async {
          final String? path = await UpdateDownloader.download(
            'http://127.0.0.1:${good.port}/ApexDrama-v9.9.9-arm64-v8a.apk',
            directory: tempDir,
            urls: <String>[
              'http://127.0.0.1:${stalling.port}/bad',
              'http://127.0.0.1:${good.port}/good',
            ],
            stallTimeout: const Duration(milliseconds: 300),
            expectedSha256: shaOf('good-bytes'),
          );
          expect(path, isNotNull);
        },
        (Object error, StackTrace stack) {
          zoneErrors.add(error);
        },
      );
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(zoneErrors, isEmpty);
    });
  });

  group('candidateUrls', () {
    test('GitHub 资产：gh-proxy → xget → ghfast → 官方直链', () {
      const String asset =
          'https://github.com/o/r/releases/download/v1.5.0/ApexDrama-v1.5.0-arm64-v8a.apk';
      expect(UpdateDownloader.candidateUrls(asset), <String>[
        'https://gh-proxy.com/$asset',
        'https://xget.xi-xu.me/gh/o/r/releases/download/v1.5.0/ApexDrama-v1.5.0-arm64-v8a.apk',
        'https://ghfast.top/$asset',
        asset,
      ]);
    });

    test('非 GitHub 地址不拼 xget，只保留前缀中转与直链', () {
      const String asset = 'https://example.com/ApexDrama.apk';
      expect(UpdateDownloader.candidateUrls(asset), <String>[
        'https://gh-proxy.com/$asset',
        'https://ghfast.top/$asset',
        asset,
      ]);
    });

    test('按测速顺序生成候选，未列出的镜像补在末尾', () {
      const String asset =
          'https://github.com/o/r/releases/download/v1.5.0/ApexDrama-v1.5.0-arm64-v8a.apk';
      expect(
        UpdateDownloader.candidateUrls(asset, order: <String>['gh-proxy']),
        <String>[
          'https://gh-proxy.com/$asset',
          'https://xget.xi-xu.me/gh/o/r/releases/download/v1.5.0/ApexDrama-v1.5.0-arm64-v8a.apk',
          'https://ghfast.top/$asset',
          asset,
        ],
      );
    });
  });
}
