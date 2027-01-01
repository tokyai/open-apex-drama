import 'dart:async';
import 'dart:typed_data';

import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/local/watch_store.dart';
import 'package:apexduanju/data/remote/openhongguo_service.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/data/repository/repositories.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/models/series_detail.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/services/dlna/cast_controller.dart';
import 'package:apexduanju/services/dlna/cast_media.dart';
import 'package:apexduanju/services/dlna/cast_proxy.dart';
import 'package:apexduanju/services/dlna/dlna_control.dart';
import 'package:apexduanju/services/dlna/dlna_device.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_clock.dart';
import 'support/fake_platform_player.dart';

/// 自动连播的边界用例：补 [player_auto_advance_test] 没覆盖的几条分支。
///
/// - 拖到片尾后手动暂停：控制层要补弹，不能一直压着；
/// - 连播启动失败：过渡态必须收尾，错误页要能操作；
/// - 桌面截帧遮罩：截图成功时真的盖住、起播后真的撤掉；
/// - 桌面切集：复用预取结果，不重复消耗解析额度；
/// - 最后一集播完：回到普通暂停观感，不再开流。
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  final _Harness harness = _Harness();

  tearDown(harness.reset);

  /// 假播放器报的时长是两分钟（见 [FakePlatformPlayer.episodeDuration]）。
  const Duration nearEnd = Duration(minutes: 1, seconds: 59, milliseconds: 500);

  testWidgets('拖到片尾后手动暂停，控制层在 350ms 后补弹', (
    WidgetTester tester,
  ) async {
    await harness.pump(tester);
    final FakePlatformPlayer player = harness.player;

    await player.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(harness.controlsOpacity(tester), 0, reason: '前置：控制层已自动收起');

    player.tickPosition(nearEnd);
    await tester.pump();
    await player.pause();
    await tester.pump();
    expect(
      harness.controlsOpacity(tester),
      0,
      reason: '片尾暂停先压住，等 completed 确认是不是连播',
    );

    await tester.pump(const Duration(milliseconds: 400));
    expect(
      harness.controlsOpacity(tester),
      greaterThan(0.5),
      reason: '不是连播就要把控制层放出来，否则用户没有入口',
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('连播启动失败时恢复控制层并显示错误页', (WidgetTester tester) async {
    await harness.pump(tester, playback: _FailingNextEpisodeRepository());
    final FakePlatformPlayer player = harness.player;

    await player.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(harness.controlsOpacity(tester), 0);

    player.tickPosition(nearEnd);
    await tester.pump();
    player.emitEpisodeEnd();
    for (int i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }

    expect(
      harness.controlsOpacity(tester),
      greaterThan(0.5),
      reason: '过渡失败后控制层必须回来，否则错误页没法重试',
    );
    expect(find.textContaining('失败'), findsWidgets);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('桌面端截图成功时用最后一帧遮罩，起播后撤掉', (
    WidgetTester tester,
  ) async {
    harness.screenshotBytes = _kTinyPng;
    await harness.pump(tester);
    final _ScreenshotFake player = harness.shotPlayer;

    await player.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));

    await harness.captureLastFrame(tester, player, nearEnd);
    expect(player.shots, 1, reason: '片尾前应抓一帧');

    player.emitEpisodeEnd();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(
      find.byType(RawImage),
      findsOneWidget,
      reason: '过渡期应盖着最后一帧，遮住 mpv 重新 open 的黑帧',
    );

    await harness.settle(tester);
    expect(find.byType(RawImage), findsNothing, reason: '新流就绪后应撤掉');
    expect(
      player.calls.where((String call) => call.startsWith('open:')),
      hasLength(2),
      reason: '应已自动连播到下一集',
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('桌面端切集复用预取结果，第二集只解析一次', (
    WidgetTester tester,
  ) async {
    final _RecordingRepository repo = _RecordingRepository();
    await harness.pump(tester, playback: repo);
    final FakePlatformPlayer player = harness.player;

    await player.play();
    await tester.pump();
    await harness.settle(tester);
    expect(repo.resolveCount('${mockHero.id}-ep2'), 1, reason: '开播后应预解析下一集');

    await tester.drag(find.byType(PlayerScreen), const Offset(0, -400));
    await tester.pump(const Duration(milliseconds: 320));
    await harness.settle(tester);

    expect(
      repo.resolveCount('${mockHero.id}-ep2'),
      1,
      reason: '切集复用预取结果，不能再解析一次（匿名额度有限）',
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('桌面端切集遇到落入 30 秒余量内的过期预取束时先作废重解析，不拿过期地址开流', (
    WidgetTester tester,
  ) async {
    final _ExpiringPrefetchRepository repo = _ExpiringPrefetchRepository(
      now: harness.now,
    );
    await harness.pump(tester, playback: repo);
    final FakePlatformPlayer player = harness.player;

    await player.play();
    await tester.pump();
    await harness.settle(tester);
    expect(repo.resolveCount('${mockHero.id}-ep2'), 1, reason: '前置：已预解析第二集');

    // 推进 35 秒使首次预取束剩余有效期降至 25 秒（落入 30 秒安全余量内）。
    harness.advanceClock(const Duration(seconds: 35));

    await tester.drag(find.byType(PlayerScreen), const Offset(0, -400));
    await tester.pump(const Duration(milliseconds: 320));
    await harness.settle(tester);

    expect(
      repo.invalidated,
      contains('${mockHero.id}-ep2'),
      reason: '过期预取束复用前应主动 invalidate 仓库缓存',
    );
    expect(
      repo.resolveCount('${mockHero.id}-ep2'),
      2,
      reason: '过期预取束作废后应直接重新解析一次，避免先用旧地址开流',
    );
    expect(
      player.calls,
      isNot(contains('open:https://cdn.example.com/ep2-expired.mp4')),
      reason: '不得先把过期预取地址交给播放器开流',
    );
    expect(
      player.calls,
      contains('open:https://cdn.example.com/ep2-fresh.mp4'),
      reason: '应直接使用重解析后的新地址开流',
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('投屏期间屏蔽本地流报错，同集接回本地后恢复一次性错误监听并重布防预取', (
    WidgetTester tester,
  ) async {
    final _BackupStreamRepository repo = _BackupStreamRepository();
    final _FakeCastTransport transport = _FakeCastTransport()
      ..current = const Duration(seconds: 45);
    final DlnaDevice tv = DlnaDevice(
      name: '客厅电视',
      location: Uri.parse('http://192.168.1.9:8080/desc.xml'),
      avTransportUrl: Uri.parse('http://192.168.1.9:8080/av'),
    );
    await harness.pump(
      tester,
      playback: repo,
      castDevicePicker: (_) async => tv,
      castControllerFactory: () => CastController(
        proxy: _StubCastProxy(),
        transportFactory: (_) => transport,
        pollInterval: const Duration(minutes: 5),
      ),
    );
    final FakePlatformPlayer player = harness.player;

    await player.play();
    await tester.pump();
    await harness.settle(tester);
    expect(
      player.calls.where((String c) => c.startsWith('open:')).toList(),
      const <String>['open:https://cdn.example.com/ep1-primary.mp4'],
    );
    expect(repo.resolveCount('${mockHero.id}-ep2'), 1, reason: '前置：已预解析第二集');

    // 晃动鼠标唤出桌面控制层，点击「投屏」并弹出投屏控制面板。
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(600, 320));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(const Offset(610, 320));
    await tester.pumpAndSettle();
    expect(harness.controlsOpacity(tester), 1);

    await tester.tap(find.byTooltip('投屏').first);
    await tester.pumpAndSettle();
    expect(find.text('结束投屏'), findsOneWidget);

    // 投屏期间暂停态本地流报错必须被屏蔽，不得触发恢复切流或打断投屏。
    harness.emitPlayerError('connection reset during cast');
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      player.calls.where((String c) => c.startsWith('open:')).toList(),
      const <String>['open:https://cdn.example.com/ep1-primary.mp4'],
      reason: '投屏期间不得因本地流错误触发恢复',
    );
    expect(find.text('结束投屏'), findsOneWidget);

    // 结束投屏并同集接回本地：定位到电视进度、续播，并重新触发下一集预取。
    await tester.tap(find.text('结束投屏'));
    await harness.settle(tester);
    expect(
      player.calls,
      contains('seek:${const Duration(seconds: 45)}'),
      reason: '同集接回本地应定位到电视停下的进度',
    );
    expect(
      repo.resolveCount('${mockHero.id}-ep2'),
      2,
      reason: '同集接回本地后应重新预取下一集',
    );

    // 接回后本地流再次报错（即便报错前位置意外丢失归零）：应立即触发恢复切备用地址并回到 45s。
    player.tickPosition(Duration.zero);
    harness.emitPlayerError('403 forbidden after cast resume');
    await harness.settle(tester);
    expect(
      player.calls,
      contains('open:https://cdn.example.com/ep1-backup.mp4'),
      reason: '同集接回后恢复的一次性错误监听应触发备用地址恢复',
    );
    expect(
      player.state.position,
      const Duration(seconds: 45),
      reason: '非用户主动 seek 导致的错误归零仍应从 45s 接回点恢复',
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('投屏 45 秒同集接回后用户主动定位到 1 秒或零点再出错，均从用户所选位置恢复', (
    WidgetTester tester,
  ) async {
    Future<void> verifyAfterCastSeek({
      required double fraction,
      required Duration expectedMin,
      required Duration expectedMax,
    }) async {
      harness.reset();
      final _BackupStreamRepository repo = _BackupStreamRepository();
      final _FakeCastTransport transport = _FakeCastTransport()
        ..current = const Duration(seconds: 45);
      final DlnaDevice tv = DlnaDevice(
        name: '客厅电视',
        location: Uri.parse('http://192.168.1.9:8080/desc.xml'),
        avTransportUrl: Uri.parse('http://192.168.1.9:8080/av'),
      );
      await harness.pump(
        tester,
        playback: repo,
        castDevicePicker: (_) async => tv,
        castControllerFactory: () => CastController(
          proxy: _StubCastProxy(),
          transportFactory: (_) => transport,
          pollInterval: const Duration(minutes: 5),
        ),
      );
      final FakePlatformPlayer player = harness.player;
      await player.play();
      await tester.pump();
      await harness.settle(tester);

      final TestGesture mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await mouse.addPointer(location: const Offset(600, 320));
      try {
        await mouse.moveTo(const Offset(610, 320));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('投屏').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('结束投屏'));
        await harness.settle(tester);
        expect(player.state.position, const Duration(seconds: 45));

        // 唤出进度条并主动点击目标位置（1 秒或零点）。
        await mouse.moveTo(const Offset(620, 320));
        await tester.pumpAndSettle();
        final Finder bar = find.byKey(const Key('player-progress-bar'));
        expect(bar, findsOneWidget);
        final Rect rect = tester.getRect(bar);
        await tester.tapAt(
          Offset(rect.left + rect.width * fraction, rect.center.dy),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        // 同步模拟播放器回报新的实际进度（包括显式归零）。
        player.tickPosition(player.state.position);
        await tester.pump();

        final int backupIndexBefore = player.calls.length;
        harness.emitPlayerError('stream error after user seek');
        await harness.settle(tester);

        final List<String> afterError = player.calls.sublist(backupIndexBefore);
        expect(
          afterError,
          contains('open:https://cdn.example.com/ep1-backup.mp4'),
        );
        expect(
          player.state.position.inMilliseconds,
          inInclusiveRange(
            expectedMin.inMilliseconds,
            expectedMax.inMilliseconds,
          ),
          reason:
              '恢复位置应落在用户选择的 [$expectedMin, $expectedMax]，不应回退旧电视 45s（实际 ${player.state.position}）',
        );
      } finally {
        await mouse.removePointer();
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }
    }

    // 场景 1：接回 45 秒后主动定位到约 1 秒（1 / 120）再出错，应从 ~1 秒恢复而非 45 秒。
    await verifyAfterCastSeek(
      fraction: 1 / 120,
      expectedMin: const Duration(milliseconds: 200),
      expectedMax: const Duration(seconds: 3),
    );
    // 场景 2：接回 45 秒后主动定位回零点再出错，应保留零点进度从开头恢复而非 45 秒。
    await verifyAfterCastSeek(
      fraction: 0.0,
      expectedMin: Duration.zero,
      expectedMax: Duration.zero,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('连播过渡超时后加载圈也恢复（给用户反馈）', (WidgetTester tester) async {
    await harness.pump(tester, playback: _HangingNextEpisodeRepository());
    final FakePlatformPlayer player = harness.player;

    await player.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(harness.controlsOpacity(tester), 0);

    player.tickPosition(nearEnd);
    await tester.pump();
    player.emitEpisodeEnd();
    await tester.pump();
    expect(harness.controlsOpacity(tester), 0, reason: '过渡刚开始应保持收起');

    await tester.pump(const Duration(seconds: 5));
    expect(harness.controlsOpacity(tester), 0, reason: '超时前仍然保持收起');

    // 兜底上限是 10 秒：解析挂住时不能一直「冻结帧 + 无控件 + 无加载圈」。
    // 控制层恢复由 player_auto_advance_test 覆盖，这里只钉住加载圈。
    await tester.pump(const Duration(seconds: 6));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('季末续播下一季，退出后保留实际看到的季、集和进度', (tester) async {
    final last = mockHero.episodeTitles.isEmpty ? 6 : mockHero.episodeTitles.length;
    final next = mockDramas.firstWhere((d) => d.id != mockHero.id);
    final detail = SeriesDetailData(drama: mockHero, isMultiSeason: true, seasons: [
      SeasonInfo(seriesId: next.id, title: next.title, index: 2, episodeCount: next.episodes),
      SeasonInfo(seriesId: mockHero.id, title: mockHero.title, index: 1, episodeCount: last),
    ]);
    await harness.pump(tester, episodeNumber: last, detail: detail);
    final player = harness.player;
    player.tickPosition(nearEnd);
    player.emitEpisodeEnd();
    await harness.settle(tester);
    expect(find.text(next.title), findsWidgets);
    expect((await WatchStore.load()).history().first.seriesId, next.id);
    player.emitEpisodeEnd();
    await harness.settle(tester);
    player.tickPosition(const Duration(seconds: 2));
    await tester.pump();
    player.tickPosition(const Duration(seconds: 4));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    final history = (await WatchStore.load()).history();
    expect(history.first.seriesId, next.id);
    expect(history.first.lastEpisodeNumber, 2);
    expect(history.first.progressSeconds, 4);
    expect(history.firstWhere((entry) => entry.seriesId == mockHero.id).lastEpisodeNumber, last);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('最后一集播完回到普通暂停观感，不再开流', (WidgetTester tester) async {
    final int lastEpisode = mockHero.episodeTitles.isEmpty
        ? 6
        : mockHero.episodeTitles.length;
    await harness.pump(tester, episodeNumber: lastEpisode);
    final FakePlatformPlayer player = harness.player;

    await player.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(harness.controlsOpacity(tester), 0);

    player.tickPosition(nearEnd);
    await tester.pump();
    player.emitEpisodeEnd();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(
      harness.controlsOpacity(tester),
      greaterThan(0.5),
      reason: '没有下一集时不该压住控制层',
    );
    expect(
      player.calls.where((String call) => call.startsWith('open:')),
      hasLength(1),
      reason: '最后一集不该再开流',
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}

/// 播放页测试夹具：注入假播放器、统一窗口尺寸与等待节奏。
class _Harness {
  final List<FakePlatformPlayer> _created = <FakePlatformPlayer>[];
  final FakeClock _clock = FakeClock();
  Uint8List? screenshotBytes;

  FakePlatformPlayer get player => _created.single;

  _ScreenshotFake get shotPlayer => _created.single as _ScreenshotFake;

  DateTime now() => _clock.now();

  void advanceClock(Duration by) => _clock.advance(by);

  void emitPlayerError(String message) =>
      (_created.single as _ErrorCapableFakePlayer).emitStreamError(message);

  void reset() {
    _created.clear();
    screenshotBytes = null;
  }

  PlayerEnvironment _environment() => PlayerEnvironment(
    now: _clock.now,
    platformPlayerFactory: () {
      final FakePlatformPlayer created = screenshotBytes == null
          ? _ErrorCapableFakePlayer()
          : _ScreenshotFake(screenshotBytes!);
      _created.add(created);
      return created;
    },
  );

  /// mock 仓库带人为延迟，开流前还要等一帧再等 350ms：推进足够的时间。
  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();
  }

  /// 桌面尺寸：不走手机竖屏的上滑动画，链路最短。
  Future<void> pump(
    WidgetTester tester, {
    PlaybackRepository? playback,
    int episodeNumber = 1,
    SeriesDetailData? detail,
    Future<DlnaDevice?> Function(BuildContext context)? castDevicePicker,
    CastController Function()? castControllerFactory,
  }) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (detail != null)
            seriesDetailProvider(mockHero.id).overrideWith((ref) async => detail),
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            playback ?? MockPlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(
            drama: mockHero,
            episodeNumber: episodeNumber,
            environment: _environment(),
            castDevicePicker: castDevicePicker,
            castControllerFactory: castControllerFactory,
          ),
        ),
      ),
    );
    await settle(tester);
  }

  /// 控制层实际透明度：控制层隐藏时控件仍在树上，只是 opacity=0。
  double controlsOpacity(WidgetTester tester) {
    return tester
        .widget<AnimatedOpacity>(find.byKey(const Key('player-controls')))
        .opacity;
  }

  /// 推进到 [position] 并等截图 + 图片解码完成。
  ///
  /// 图片编解码走真实事件循环，纯 fake async 推进不了，必须 `runAsync`。
  Future<void> captureLastFrame(
    WidgetTester tester,
    FakePlatformPlayer player,
    Duration position,
  ) async {
    await tester.runAsync(() async {
      player.tickPosition(position);
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    for (int i = 0; i < 12; i++) {
      await tester.pump();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      });
    }
  }
}

/// 支持按需注入 `stream.error` 的假播放器，用于验证开流/投屏接回的错误恢复链。
class _ErrorCapableFakePlayer extends FakePlatformPlayer {
  void emitStreamError(String message) {
    if (!errorController.isClosed) {
      errorController.add(message);
    }
  }
}

/// 支持截图的假播放器：返回一小张 PNG，用来验证遮罩链路。
class _ScreenshotFake extends _ErrorCapableFakePlayer {
  _ScreenshotFake(this.bytes);

  final Uint8List bytes;
  int shots = 0;

  @override
  Future<Uint8List?> screenshot({
    String? format = 'image/jpeg',
    bool includeLibassSubtitles = false,
  }) async {
    shots++;
    return bytes;
  }
}

/// 第二集解析失败：预取与连播启动都会失败，覆盖「过渡态收尾」分支。
class _FailingNextEpisodeRepository extends MockPlaybackRepository {
  @override
  Future<PlaybackBundle> resolve(String episodeId) async {
    if (episodeId.endsWith('-ep2')) {
      throw const ApiException(
        code: 'SERVER',
        message: 'boom',
        retryable: false,
      );
    }
    return super.resolve(episodeId);
  }
}


/// 第二集解析挂起（永不返回）：模拟服务端无响应。
class _HangingNextEpisodeRepository extends MockPlaybackRepository {
  @override
  Future<PlaybackBundle> resolve(String episodeId) {
    if (episodeId.endsWith('-ep2')) {
      return Completer<PlaybackBundle>().future;
    }
    return super.resolve(episodeId);
  }
}

/// 记录解析了哪些分集，用来验证预取结果是否被复用。
class _RecordingRepository extends MockPlaybackRepository {
  final List<String> resolved = <String>[];

  int resolveCount(String episodeId) =>
      resolved.where((String id) => id == episodeId).length;

  @override
  Future<PlaybackBundle> resolve(String episodeId) {
    resolved.add(episodeId);
    return super.resolve(episodeId);
  }
}

/// 模拟带签名过期时间的预取仓库：第二集首次返回 60 秒后过期的地址，
/// 作废重解析后返回 600 秒有效的新地址。
class _ExpiringPrefetchRepository extends _RecordingRepository {
  _ExpiringPrefetchRepository({required this.now});

  final DateTime Function() now;
  final List<String> invalidated = <String>[];

  @override
  void invalidate(String episodeId) {
    invalidated.add(episodeId);
  }

  @override
  Future<PlaybackBundle> resolve(String episodeId) async {
    final PlaybackBundle base = await super.resolve(episodeId);
    if (!episodeId.endsWith('-ep2')) {
      return base;
    }
    final int count = resolveCount(episodeId);
    final int nowSec = now().millisecondsSinceEpoch ~/ 1000;
    final bool first = count == 1;
    final String url = first
        ? 'https://cdn.example.com/ep2-expired.mp4'
        : 'https://cdn.example.com/ep2-fresh.mp4';
    return PlaybackBundle(
      episodeId: base.episodeId,
      expiresAt: nowSec + (first ? 60 : 600),
      streams: <StreamInfo>[
        StreamInfo(
          definition: '720p',
          url: url,
          backupUrl: '',
          codec: 'h264',
          width: 720,
          height: 1280,
        ),
      ],
    );
  }
}

/// 为第一集提供主备双地址，用于验证投屏屏蔽与同集接回后的错误恢复链。
class _BackupStreamRepository extends _RecordingRepository {
  @override
  Future<PlaybackBundle> resolve(String episodeId) async {
    final PlaybackBundle base = await super.resolve(episodeId);
    if (!episodeId.endsWith('-ep1')) {
      return base;
    }
    return PlaybackBundle(
      episodeId: base.episodeId,
      streams: const <StreamInfo>[
        StreamInfo(
          definition: '720p',
          url: 'https://cdn.example.com/ep1-primary.mp4',
          backupUrl: 'https://cdn.example.com/ep1-backup.mp4',
          codec: 'h264',
          width: 720,
          height: 1280,
        ),
      ],
    );
  }
}

class _FakeCastTransport implements CastTransport {
  Duration current = Duration.zero;
  String state = 'PLAYING';

  @override
  Future<void> setAvTransportUri({
    required String uri,
    required String title,
    String mime = 'video/mp4',
  }) async {}

  @override
  Future<void> play() async {
    state = 'PLAYING';
  }

  @override
  Future<void> pause() async {
    state = 'PAUSED_PLAYBACK';
  }

  @override
  Future<void> stop() async {
    state = 'STOPPED';
  }

  @override
  Future<void> seek(Duration position) async {
    current = position;
  }

  @override
  Future<String> transportState() async => state;

  @override
  Future<Duration?> position() async => current;

  @override
  void close() {}
}

class _StubCastProxy extends CastProxyServer {
  @override
  Future<String> start({
    required CastMedia media,
    required String userAgent,
    String? towardHost,
  }) async => 'http://127.0.0.1:9999/cast/t.${media.extension}';

  @override
  Future<void> stop() async {}
}

/// 1x1 透明 PNG：够 [instantiateImageCodec] 解出一帧即可。
final Uint8List _kTinyPng = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);
