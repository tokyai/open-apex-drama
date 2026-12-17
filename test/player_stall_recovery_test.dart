import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/remote/openhongguo_service.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/data/repository/repositories.dart';
import 'package:apexduanju/models/danmaku_cue.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/player/playback_health.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' show Media, Playable;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_clock.dart';
import 'support/fake_platform_player.dart';

/// 测试专用仓库：返回一条带备用地址的流，其余接口复用 Mock 实现。
class _BackupPlaybackRepository implements PlaybackRepository {
  _BackupPlaybackRepository(this._bundle);

  final PlaybackBundle _bundle;
  final MockPlaybackRepository _base = MockPlaybackRepository();
  final List<String> invalidated = [];
  int foregroundResolves = 0;

  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) =>
      _base.episodes(seriesId);

  @override
  Future<PlaybackBundle> resolve(String episodeId) async => _bundle;

  @override
  Future<PlaybackBundle> resolveForPlayback(String episodeId) {
    foregroundResolves++;
    return resolve(episodeId);
  }

  @override
  void invalidate(String episodeId) => invalidated.add(episodeId);

  @override
  Future<List<DanmakuCue>> danmaku(String seriesId, String episodeId) =>
      _base.danmaku(seriesId, episodeId);
}

/// 记录传入原生层的媒体，验证备用流沿用本集请求头。
class _RecoveryPlayer extends FakePlatformPlayer {
  final List<Media> opened = [];

  @override
  Future<void> open(Playable playable, {bool play = true}) {
    opened.add(playable as Media);
    return super.open(playable, play: play);
  }

  // 真实播放器同一次开流失败可能连续上报多条错误。
  void failStream() {
    errorController.add('HTTP 403');
    errorController.add('connection failed');
  }

  // 暂停时 native 层仍可能处于缓冲状态。
  void bufferWhilePaused() {
    state = state.copyWith(playing: false, buffering: true);
  }
}

/// 首次解析正常，后续解析全部抛业务异常，用于模拟播放中断网 / 上游抖动。
class _FailAfterFirstResolveRepository implements PlaybackRepository {
  _FailAfterFirstResolveRepository(this._firstBundle);

  final PlaybackBundle _firstBundle;
  final MockPlaybackRepository _base = MockPlaybackRepository();
  bool _firstServed = false;

  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) =>
      _base.episodes(seriesId);

  @override
  Future<PlaybackBundle> resolve(String episodeId) async {
    if (!_firstServed) {
      _firstServed = true;
      return _firstBundle;
    }
    throw const ApiException(
      code: 'ANONYMOUS_LIMITED',
      message: 'empty result',
      retryable: true,
    );
  }

  @override
  Future<PlaybackBundle> resolveForPlayback(String episodeId) =>
      resolve(episodeId);

  @override
  void invalidate(String episodeId) {}

  @override
  Future<List<DanmakuCue>> danmaku(String seriesId, String episodeId) =>
      _base.danmaku(seriesId, episodeId);
}

void main() {
  late FakeClock clock;
  late _RecoveryPlayer player;
  late _BackupPlaybackRepository repository;
  const String primary = 'https://cdn.example/main.m3u8';
  const String backup = 'https://cdn.example/backup.m3u8';
  const headers = {'Referer': 'https://example.org/', 'User-Agent': 'Test'};

  setUp(() {
    clock = FakeClock();
    player = _RecoveryPlayer();
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  PlayerEnvironment environment() =>
      PlayerEnvironment(now: clock.now, platformPlayerFactory: () => player);

  // 仓库有 300ms 延迟，开流前还要等一帧再等 350ms。
  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();
  }

  Future<void> startPlayer(WidgetTester tester, {String url = primary}) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // widget 测试默认 lifecycleState 为 null，而停滞检测只在前台触发。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    final PlaybackBundle bundle = PlaybackBundle(
      episodeId: '${mockHero.id}-ep1',
      streams: <StreamInfo>[
        StreamInfo(
          definition: '720p',
          url: url,
          backupUrl: backup,
          httpHeaders: headers,
          height: 720,
        ),
      ],
    );

    repository = _BackupPlaybackRepository(bundle);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(repository),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(drama: mockHero, environment: environment()),
        ),
      ),
    );
    await settle(tester);
    expect(player.opened, hasLength(1));
  }

  Future<void> stall(WidgetTester tester) async {
    // 定时器首次触发只记录基线；墙钟推进 20 秒后再触发才判定停滞。
    // position 始终是 Duration.zero，FakePlatformPlayer 不会自行推进。
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    clock.advance(PlaybackHealth.stallTimeout);
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
  }

  testWidgets('进度停滞 20 秒后复用原请求头和备用地址，不额外解析', (tester) async {
    await startPlayer(tester);
    await stall(tester);
    expect(player.opened.last.uri, backup);
    expect(player.opened.last.httpHeaders, headers);
    expect(repository.foregroundResolves, 1);
    expect(repository.invalidated, isEmpty);
  });

  testWidgets('连续报错保留进度，备用和重新解析各尝试一次后停止', (tester) async {
    await startPlayer(tester);
    const position = Duration(seconds: 25);
    player.tickPosition(position);
    player.failStream();
    await settle(tester);
    expect(player.opened.last.uri, backup);
    expect(player.state.position, position);
    expect(repository.foregroundResolves, 1);

    player.failStream();
    await settle(tester);
    expect(player.opened.last.uri, primary);
    expect(repository.invalidated, ['${mockHero.id}-ep1']);
    expect(player.state.position, position);

    player.failStream();
    await settle(tester);
    expect(find.text('播放失败，请重试'), findsOneWidget);
    expect(repository.foregroundResolves, 2);
    expect(player.opened, hasLength(3));
    expect(player.state.playing, isFalse);
  });

  testWidgets('自动切集后新集仍可使用一次备用地址', (tester) async {
    await startPlayer(tester);
    player.failStream();
    await settle(tester);
    player.emitEpisodeEnd();
    await settle(tester);
    player.failStream();
    await settle(tester);
    expect(player.opened.map((item) => item.uri), [
      primary,
      backup,
      primary,
      backup,
    ]);
    expect(repository.invalidated, isEmpty);
  });

  testWidgets('暂停时仍在缓冲也不会自动恢复播放', (tester) async {
    await startPlayer(tester);
    player.bufferWhilePaused();
    await stall(tester);
    expect(player.opened, hasLength(1));
    expect(player.state.playing, isFalse);
  });

  testWidgets('本地文件播放停滞不触发在线重试', (tester) async {
    await startPlayer(tester, url: 'file:///offline/episode.mp4');
    await stall(tester);
    expect(player.opened, hasLength(1));
    expect(repository.invalidated, isEmpty);
  });

  testWidgets('停滞恢复报错后当前集自行恢复播放时应自动清除错误提示', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    final PlaybackBundle bundle = PlaybackBundle(
      episodeId: 'mock-hero-ep1',
      streams: <StreamInfo>[
        StreamInfo(
          definition: '720p',
          url: 'https://cdn.example/main.m3u8',
          backupUrl: '',
          height: 720,
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            _FailAfterFirstResolveRepository(bundle),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(drama: mockHero, environment: environment()),
        ),
      ),
    );
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();

    player.tickPosition(const Duration(seconds: 10));
    await tester.pump();

    // 停滞 20 秒触发 refresh 恢复，解析抛 ApiException 后显示错误提示。
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    clock.advance(PlaybackHealth.stallTimeout);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(find.text('内容暂时获取失败，请稍后重试'), findsOneWidget);

    // 停留在同一位置不应误清错误提示。
    player.tickPosition(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(find.text('内容暂时获取失败，请稍后重试'), findsOneWidget);

    // 网络恢复后底层流继续播放、进度推进，错误提示应自动消失。
    player.tickPosition(const Duration(seconds: 11));
    await tester.pumpAndSettle();
    expect(find.text('内容暂时获取失败，请稍后重试'), findsNothing);
  });

  testWidgets(
    '切集解析失败时旧集残余进度推进不应清除新集错误提示',
    (WidgetTester tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final PlaybackBundle bundle = PlaybackBundle(
        episodeId: 'mock-hero-ep1',
        streams: <StreamInfo>[
          StreamInfo(
            definition: '720p',
            url: 'https://cdn.example/main.m3u8',
            backupUrl: '',
            height: 720,
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
            playbackRepositoryProvider.overrideWithValue(
              _FailAfterFirstResolveRepository(bundle),
            ),
            rankRepositoryProvider.overrideWithValue(MockRankRepository()),
          ],
          child: MaterialApp(
            theme: AppTheme.light,
            home: PlayerScreen(drama: mockHero, environment: environment()),
          ),
        ),
      );
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.pumpAndSettle();

      player.tickPosition(const Duration(seconds: 10));
      await tester.pump();

      // 切到第 2 集，第 2 集解析失败。
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      await tester.pumpAndSettle();

      expect(find.text('内容暂时获取失败，请稍后重试'), findsOneWidget);

      // 旧集播放器仍在推进进度，不应清除第 2 集的错误提示。
      player.tickPosition(const Duration(seconds: 12));
      await tester.pumpAndSettle();
      expect(find.text('内容暂时获取失败，请稍后重试'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}
