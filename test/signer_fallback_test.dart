import 'package:flutter_test/flutter_test.dart';
import 'package:openhongguo/openhongguo.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:apexduanju/data/remote/openhongguo_service.dart';
import 'package:apexduanju/data/repository/sdk_repositories.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/services/diagnostic_log.dart';
import 'package:apexduanju/services/runtime_config.dart';

/// 只实现取址、分集与释放，其余接口一律视为未被调用。
class _StubClient implements OpenhongguoClient {
  _StubClient(this.onResolve);

  final Future<PlaybackResult> Function() onResolve;
  bool released = false;

  @override
  Future<PlaybackResult> resolvePlayback(String episodeId, {String channel = ''}) {
    return onResolve();
  }

  @override
  Future<PagedResult<Episode>> listEpisodes(
    String seriesId, [
    EpisodeOptions options = const EpisodeOptions(),
  ]) async {
    throw _limited();
  }

  @override
  Future<void> release() async {
    released = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// 一档可解码的 720p 流。
Future<PlaybackResult> _playable() async => PlaybackResult(
  playback: Playback(
    episodeId: '',
    streams: <VideoStream>[
      VideoStream(
        definition: '720p',
        url: 'https://cdn.example/a.mp4',
        height: 720,
      ),
    ],
  ),
);

/// 签名服务连不上（TCP 建连超时）。
Never _signerDown() => throw const OpenhongguoException(
  ErrorCode.signerUnavailable,
  'openhongguo-signer: Post "https://sign.example/feature-hash": dial tcp '
  '203.0.113.10:443: connectex: timed out',
);

/// 服务端给匿名设备返回空结果。
Never _limited() =>
    throw const OpenhongguoException(
      ErrorCode.anonymousLimited,
      'anonymous response was empty',
    );

const String _signerUrl = 'https://sign.example';

Future<String> _report() => DiagnosticLog.instance.buildReport(
  appVersion: 'test',
  platform: 'test',
  osVersion: 'test',
);

/// 签名服务不可用时的熔断：暂时退回内置签名，冷却期满自动回头探测。
void main() {
  late DateTime now;
  late List<ClientOptions> created;
  late List<_StubClient> clients;
  late List<Future<PlaybackResult> Function()> plan;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues(<String, Object>{});
    RuntimeConfig.resetForTest();
    RuntimeConfig.signerUrl.value = _signerUrl;
    OpenhongguoService.resetForTest();
    now = DateTime.utc(2026, 12, 16, 15, 46);
    OpenhongguoService.now = () => now;
    OpenhongguoService.retireDelay = Duration.zero;
    created = <ClientOptions>[];
    clients = <_StubClient>[];
    plan = <Future<PlaybackResult> Function()>[];
    OpenhongguoService.createClient = (ClientOptions options) async {
      created.add(options);
      final _StubClient client = _StubClient(plan.removeAt(0));
      clients.add(client);
      return client;
    };
  });

  tearDown(() {
    OpenhongguoService.resetForTest();
    RuntimeConfig.resetForTest();
  });

  /// 不带退避的真实仓库：每次取址只打一次。
  SdkPlaybackRepository newRepo() => SdkPlaybackRepository(
    service: OpenhongguoService.instance,
    resolveBackoff: const <Duration>[],
  );

  test('签名服务不可用会触发降级标记', () {
    expect(OpenhongguoService.signerFallbackActive, isFalse);

    OpenhongguoService.translate(
      const OpenhongguoException(ErrorCode.signerUnavailable, 'signer down'),
    );

    expect(OpenhongguoService.signerFallbackActive, isTrue);
  });

  test('其它错误不会触发降级', () {
    OpenhongguoService.translate(
      const OpenhongguoException(ErrorCode.transport, 'offline'),
    );

    expect(OpenhongguoService.signerFallbackActive, isFalse);
  });

  test('刷新配置后可以恢复签名服务', () {
    OpenhongguoService.activateSignerFallback();
    expect(OpenhongguoService.signerFallbackActive, isTrue);

    OpenhongguoService.clearSignerFallback();

    expect(OpenhongguoService.signerFallbackActive, isFalse);
  });

  test('签名服务失败的事件带上失败环节、耗时与冷却时长', () async {
    OpenhongguoService.translate(
      const OpenhongguoException(
        ErrorCode.signerUnavailable,
        'openhongguo: signer unavailable: openhongguo-signer: Post '
        '"https://sign.example/feature-hash": dial tcp 203.0.113.10:443: '
        'connectex: timed out',
      ),
      elapsed: const Duration(milliseconds: 21064),
    );

    final String report = await _report();

    expect(
      report,
      contains(
        'signer_fallback phase=connect attempt=1 cooldown_s=30 elapsed_ms=21064',
      ),
    );
  });

  test('冷却期内的重复失败不升级冷却', () async {
    const OpenhongguoException failure = OpenhongguoException(
      ErrorCode.signerUnavailable,
      'signer down',
    );
    OpenhongguoService.translate(failure);
    now = now.add(const Duration(seconds: 5));

    OpenhongguoService.translate(failure);

    final String report = await _report();
    expect(report, contains('signer_fallback phase=other attempt=1'));
    expect(report, isNot(contains('attempt=2')));
  });

  test('签名服务失败后新建的客户端走内置签名', () async {
    plan.addAll(<Future<PlaybackResult> Function()>[_signerDown, _limited]);
    final SdkPlaybackRepository repo = newRepo();

    await expectLater(repo.resolve('ep1'), throwsA(isA<ApiException>()));
    await expectLater(repo.resolve('ep2'), throwsA(isA<ApiException>()));

    expect(_signerUrl, created[0].signerUrl);
    expect(created[1].signerUrl, isNull);
    expect(OpenhongguoService.signerFallbackActive, isTrue);
  });

  test('冷却期满后下一次取址换回签名服务，成功即清零', () async {
    plan.addAll(<Future<PlaybackResult> Function()>[
      _signerDown,
      _limited,
      _playable,
    ]);
    final SdkPlaybackRepository repo = newRepo();
    await expectLater(repo.resolve('ep1'), throwsA(isA<ApiException>()));
    await expectLater(repo.resolve('ep2'), throwsA(isA<ApiException>()));
    expect(created[1].signerUrl, isNull);

    now = now.add(const Duration(seconds: 30));
    final PlaybackBundle bundle = await repo.resolve('ep3');

    expect(true, bundle.hasPlayableStream);
    expect(_signerUrl, created[2].signerUrl);
    expect(OpenhongguoService.signerFallbackActive, isFalse);
    expect(await _report(), contains('signer_recovered'));
    // 换下来的两份旧客户端都已释放。
    await Future<void>.delayed(Duration.zero);
    expect(true, clients[0].released);
    expect(true, clients[1].released);
  });

  test('熔断期间取址被拒，下一次取址提前回头探测签名服务', () async {
    plan.addAll(<Future<PlaybackResult> Function()>[
      _signerDown,
      _limited,
      _playable,
    ]);
    final SdkPlaybackRepository repo = newRepo();
    await expectLater(repo.resolve('ep1'), throwsA(isA<ApiException>()));
    await expectLater(repo.resolve('ep2'), throwsA(isA<ApiException>()));
    expect(OpenhongguoService.signerFallbackActive, isTrue);

    // 还没到 30 秒的冷却期，但内置签名这条路已经被拒。
    now = now.add(const Duration(seconds: 11));
    await repo.resolve('ep3');

    expect(_signerUrl, created[2].signerUrl);
  });

  test('目录类接口被拒不触发提前探测', () async {
    plan.addAll(<Future<PlaybackResult> Function()>[_signerDown]);
    final SdkPlaybackRepository repo = newRepo();
    await expectLater(repo.resolve('ep1'), throwsA(isA<ApiException>()));

    now = now.add(const Duration(seconds: 11));
    await expectLater(repo.episodes('s1'), throwsA(isA<ApiException>()));

    expect(2, created.length);
    expect(created[1].signerUrl, isNull);
    expect(OpenhongguoService.signerFallbackActive, isTrue);
  });

  test('换下来的旧客户端等在途请求跑完再释放', () async {
    OpenhongguoService.retireDelay = const Duration(seconds: 60);
    plan.addAll(<Future<PlaybackResult> Function()>[_signerDown, _limited]);
    final SdkPlaybackRepository repo = newRepo();

    await expectLater(repo.resolve('ep1'), throwsA(isA<ApiException>()));
    await expectLater(repo.resolve('ep2'), throwsA(isA<ApiException>()));

    expect(false, clients[0].released);
  });
}
