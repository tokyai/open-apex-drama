// 作者：SHIXIAOYANG，2026/12/12。隔离网络和系统 WebView，使用真实文件目录测试冷启动。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:apexduanju/multi_source/source.dart';
import 'package:apexduanju/multi_source/source_http.dart';
import 'package:apexduanju/source_core/core_bundle.dart';
import 'package:apexduanju/source_core/core_host.dart';
import 'package:apexduanju/source_core/core_update.dart';
import 'package:apexduanju/source_core/local_core_runtime.dart';
import 'package:flutter_test/flutter_test.dart';

const _source = DramaSource.huangguoai;
final _digest = 'a' * 64;
final _signature = base64Encode(List.filled(64, 7));
Future<bool> _accept(CoreBundle value) async => true;
Future<bool> _decline(CoreBundle value) async => false;

// 模拟业务失败、握手缺源和 WebView 退出三种不同后果。
class _Runtime implements LocalCoreRuntime {
  _Runtime(this.bundle, this.incomplete);
  final CoreBundle bundle;
  final bool incomplete;
  bool closed = false;

  @override
  Future<void> close() async => closed = true;

  @override
  Future<String> request(String body) async {
    final input = object(jsonDecode(body));
    if (input['action'] == 'initialize') {
      expect(input['directory'], '/core');
      return jsonEncode({
        'ok': true,
        'data': {
          'version': bundle.coreVersion,
          'runtimeABI': 1,
          'supportedSources': [
            for (final s in DramaSource.values)
              if (!incomplete || s != DramaSource.bili) s.name,
          ],
        },
      });
    }
    expect(input['source'], _source.name);
    if (input['action'] == 'crash') throw const CoreRuntimeException('宿主退出');
    if (input['action'] == 'error') return '{"ok":false}';
    if (input['action'] == 'invalid') return 'invalid';
    return jsonEncode({
      'ok': true,
      'data': {'version': bundle.version},
    });
  }
}

class _Fixture {
  _Fixture(this.root);
  final Directory root;
  int version = 1;
  int minimum = 191;
  int abi = 1;
  int badVersion = 0;
  bool corrupt = false;
  bool badSignature = false;
  bool interrupt = false;
  final downloads = <String>[];
  final started = <_Runtime>[];
  int verified = 0;

  // 每次返回独立的管理器，复用磁盘目录来模拟进程重启。
  CoreUpdate open() => CoreUpdate(
    root: root,
    appVersion: CoreUpdate.baseVersion('1.9.1'),
    server: Uri.parse('https://updates.example.com/apex'),
    download: download,
    verify: verify,
    digest: digest,
    start: start,
  );

  Future<void> verify(String payload, String signature) async {
    verified++;
    if (signature != _signature) throw const CoreBundleException('签名不匹配');
  }

  Future<String> digest(File file) async {
    final bytes = await file.readAsString();
    return bytes == 'test' ? _digest : 'b' * 64;
  }

  Future<LocalCoreRuntime> start(CoreBundle bundle, Directory data) async {
    final runtime = _Runtime(bundle, bundle.version == badVersion);
    started.add(runtime);
    return runtime;
  }

  Future<void> download(Uri uri, File file, int limit) async {
    downloads.add(uri.path);
    if (uri.path == '/apex/manifest.json') {
      final payload = jsonEncode({
        'schema': 1,
        'runtimeABI': abi,
        'minAppVersion': minimum,
        'version': version,
        'coreVersion': 'apex-$version',
        'files': [
          for (final name in CoreBundle.requiredFiles)
            {'path': name, 'size': 4, 'sha256': _digest},
        ],
      });
      await file.writeAsString(
        jsonEncode({
          'payload': base64Encode(utf8.encode(payload)),
          'signature': badSignature
              ? base64Encode(List.filled(64, 0))
              : _signature,
        }),
      );
      return;
    }
    expect(uri.path, startsWith('/apex/releases/$version/'));
    expect(limit, 4);
    if (interrupt && uri.path.endsWith('.js')) {
      throw const SocketException('网络中断');
    }
    await file.writeAsString(corrupt ? 'bad!' : 'test');
  }

  Future<CoreUpdate> install() async {
    final runtime = open();
    await runtime.check(_accept);
    final next = open();
    expect(await _read(next), version);
    return next;
  }
}

Future<int> _read(CoreUpdate core) async {
  final data = await core.request(_source, 'catalog', {});
  return number(data['version']);
}

void main() {
  late _Fixture fixture;
  late Directory directory;
  final rejected = throwsA(isA<CoreBundleException>());
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('apex-core-test-');
    fixture = _Fixture(directory);
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test('未确认只下载清单，确认后下次进程首次使用重新验签，同一进程不热切换', () async {
    final core = fixture.open();
    await core.check(_decline);
    expect(fixture.downloads, ['/apex/manifest.json']);
    await core.check(_accept);
    expect(core.status, contains('重启后生效'));
    await expectLater(_read(core), throwsA(isA<SourceFailure>()));
    expect(fixture.started, isEmpty);
    final cold = fixture.open();
    expect(await Future.wait([_read(cold), _read(cold)]), [1, 1]);
    expect(fixture.verified, 3);
    expect(fixture.started, hasLength(1));
    fixture.version = 2;
    await cold.check(_accept);
    expect(await _read(cold), 1);
    expect(await _read(fixture.open()), 2);
  });

  test('签名无效、ABI 不匹配和最低版本过高均不下载工件', () async {
    final core = fixture.open();
    fixture.badSignature = true;
    await expectLater(core.check(_accept), rejected);
    fixture.badSignature = false;
    fixture.abi = 2;
    await expectLater(core.check(_accept), rejected);
    fixture.abi = 1;
    fixture.minimum = 192;
    await expectLater(core.check(_accept), rejected);
    expect(fixture.downloads, List.filled(3, '/apex/manifest.json'));
    expect(fixture.started, isEmpty);
  });

  test('摘要不符、下载中断不会破坏可用包，低版本和重复包不会再次下载', () async {
    fixture.version = 2;
    final active = await fixture.install();
    fixture.version = 3;
    fixture.corrupt = true;
    await expectLater(active.check(_accept), rejected);
    fixture.corrupt = false;
    fixture.interrupt = true;
    await expectLater(active.check(_accept), throwsA(isA<SocketException>()));
    expect(await _read(fixture.open()), 2);
    expect(active.busy, false);
    fixture.version = 1;
    expect(await active.check(_accept), contains('旧版'));
    fixture.version = 2;
    expect(await active.check(_accept), contains('最新'));
    expect(
      directory.listSync().where((entry) => entry.path.contains('download-')),
      isEmpty,
    );
  });

  test('普通业务失败保持活动版本，宿主崩溃回滚，拒绝重新安装被隔离的版本', () async {
    final first = await fixture.install();
    fixture.version = 2;
    await first.check(_accept);
    final core = fixture.open();
    expect(await _read(core), 2);
    await expectLater(
      core.request(_source, 'error', {}),
      throwsA(isA<SourceFailure>()),
    );
    expect(await _read(core), 2);
    final failed = fixture.started.last;
    await expectLater(core.request(_source, 'crash', {}), rejected);
    expect(failed.closed, true);
    expect(await _read(core), 1);
    expect(await core.check(_accept), contains('回退'));
    expect(await _read(fixture.open()), 1);
  });

  test('磁盘包遭到修改或握手缺源时恢复旧版本，不执行摘要不符的文件', () async {
    final active = await fixture.install();
    fixture.version = 2;
    await active.check(_accept);
    await File.fromUri(directory.uri.resolve('v2/core.wasm'))
        .writeAsString('edit');
    final recovered = fixture.open();
    expect(await _read(recovered), 1);
    expect(fixture.started.map((r) => r.bundle.version), [1, 1]);
    fixture.version = fixture.badVersion = 3;
    await recovered.check(_accept);
    expect(await _read(fixture.open()), 1);
    expect(fixture.started[2].closed, true);
  });

  test('启动中断跳过候选版本，损坏的状态文件仍能重新检查下载', () async {
    final active = await fixture.install();
    fixture.version = 2;
    await active.check(_accept);
    final file = File.fromUri(directory.uri.resolve('state.json'));
    final state = object(jsonDecode(await file.readAsString()));
    state['starting'] = 2;
    await file.writeAsString(jsonEncode(state));
    expect(await _read(fixture.open()), 1);
    await file.writeAsString('{invalid');
    final repaired = fixture.open();
    await expectLater(_read(repaired), throwsA(isA<SourceFailure>()));
    fixture.version = 3;
    await repaired.check(_accept);
    expect(await _read(fixture.open()), 3);
  });

  test('启动先检查到新版仍保留本次试运行包，下载期间的第二次检查不会重复请求', () async {
    await fixture.open().check(_accept);
    fixture.version = 2;
    final core = fixture.open();
    final decision = Completer<bool>();
    Future<bool> confirm(CoreBundle bundle) => decision.future;
    final updating = core.check(confirm);
    expect(await core.check(_accept), contains('正在检查'));
    decision.complete(true);
    await updating;
    expect(await _read(core), 1);
    expect(await _read(fixture.open()), 2);
  });

  test('核心宿主限定访问域名、端口与游客档案，禁止访问应用设置', () async {
    final host = CoreHost(directory);
    for (final url in [
      'https://localhost/',
      'http://127.0.0.1/',
      'https://api.bilibili.com:8443/',
      'https://api.bilibili.com.example.com/',
      'file:///test',
    ]) {
      await expectLater(
        host.handle('1', 'http', {
          'method': 'GET',
          'url': url,
          'body': '',
          'headers': {},
        }),
        rejected,
      );
    }
    for (final path in [
      '/core/../state.json',
      '/core/state.json',
      '/core/settings.txt',
      '/core/test/profile.json',
    ]) {
      await expectLater(host.handle('2', 'readFile', {'path': path}), rejected);
    }
    const profile = '/core/yaguo-device.txt';
    await host.handle('3', 'writeFile', {
      'path': profile,
      'content': 'dGVzdA==',
    });
    expect(
      (await host.handle('4', 'readFile', {'path': profile}))['content'],
      'dGVzdA==',
    );
    await host.close();
    await expectLater(
      host.handle('5', 'readFile', {'path': profile}),
      rejected,
    );
  });
}
