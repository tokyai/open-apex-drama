import 'dart:async';
import 'dart:ui' show Rect;

import 'package:apexduanju/player/seamless_handoff.dart';
import 'package:apexduanju/player/shader_precompile.dart';
import 'package:apexduanju/player/super_resolution.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import 'support/fake_platform_player.dart';

class _TestBridge implements SuperResolutionMpvBridge {
  final List<List<String>> commands = <List<String>>[];
  final Map<String, String> props = <String, String>{
    'vf': '',
    'glsl-shaders': '',
    'dwidth': '1280',
    'dheight': '720',
    'video-params/rotate': '0',
    'gpu-shader-cache': 'no',
    'gpu-shader-cache-dir': '',
  };

  @override
  Future<void> waitReady() async {}

  @override
  Future<void> command(List<String> args) async {
    commands.add(List<String>.of(args));
    if (args.length >= 4 && args[1] == 'vf') {
      if (args[2] == 'remove') {
        props['vf'] = '';
      } else if (args[2] == 'append') {
        props['vf'] = args[3];
      }
    } else if (args.length >= 5 &&
        args[1] == 'change-list' &&
        args[2] == 'glsl-shaders') {
      if (args[3] == 'clr') {
        props['glsl-shaders'] = '';
      } else if (args[3] == 'set') {
        props['glsl-shaders'] = args[4];
      }
    }
  }

  @override
  Future<String> getProperty(String property) async => props[property] ?? '';

  @override
  Future<void> setProperty(String property, String value) async {
    props[property] = value;
  }
}

class _UnusedPrecompileBackend implements ShaderPrecompileBackend {
  int calls = 0;

  @override
  Future<ShaderPrecompileResult> compile(ShaderPrecompileRequest request) async {
    calls++;
    return const ShaderPrecompileResult(
      success: true,
      cacheWarmed: true,
      elapsed: Duration.zero,
    );
  }
}

void main() {
  group('desktopPreloadReady 与 shouldCaptureLastFrame', () {
    test('桌面预加载需摆脱 1x1 占位、解出新流视频宽高且缓冲满 2 秒（超短片缓冲到片尾）', () {
      const Rect valid = Rect.fromLTWH(0, 0, 1280, 720);
      const Rect stub = Rect.fromLTWH(0, 0, 1, 1);

      expect(
        desktopPreloadReady(
          texture: null,
          duration: const Duration(seconds: 60),
          buffer: const Duration(seconds: 5),
          videoWidth: 1280,
          videoHeight: 720,
        ),
        isFalse,
      );
      expect(
        desktopPreloadReady(
          texture: stub,
          duration: const Duration(seconds: 60),
          buffer: const Duration(seconds: 5),
          videoWidth: 1280,
          videoHeight: 720,
        ),
        isFalse,
      );
      expect(
        desktopPreloadReady(
          texture: valid,
          duration: const Duration(seconds: 60),
          buffer: const Duration(seconds: 5),
          videoWidth: null,
          videoHeight: null,
        ),
        isFalse,
        reason: 'Ping-Pong 复用槽保留上一集纹理尺寸时，新流未解出宽高不得提前判就绪',
      );
      expect(
        desktopPreloadReady(
          texture: valid,
          duration: const Duration(seconds: 60),
          buffer: const Duration(seconds: 5),
          videoWidth: 0,
          videoHeight: 720,
        ),
        isFalse,
      );
      expect(
        desktopPreloadReady(
          texture: valid,
          duration: Duration.zero,
          buffer: const Duration(seconds: 5),
          videoWidth: 1280,
          videoHeight: 720,
        ),
        isFalse,
      );
      expect(
        desktopPreloadReady(
          texture: valid,
          duration: const Duration(seconds: 60),
          buffer: const Duration(milliseconds: 1900),
          videoWidth: 1280,
          videoHeight: 720,
        ),
        isFalse,
      );
      expect(
        desktopPreloadReady(
          texture: valid,
          duration: const Duration(seconds: 60),
          buffer: const Duration(seconds: 2),
          videoWidth: 1280,
          videoHeight: 720,
        ),
        isTrue,
      );
      expect(
        desktopPreloadReady(
          texture: valid,
          duration: const Duration(milliseconds: 1200),
          buffer: const Duration(milliseconds: 1200),
          videoWidth: 1280,
          videoHeight: 720,
        ),
        isTrue,
        reason: '不足 2 秒的短片缓冲满整集即视为就绪',
      );
      expect(
        desktopPreloadReady(
          texture: stub,
          duration: const Duration(seconds: 60),
          buffer: const Duration(seconds: 2),
          videoWidth: 1280,
          videoHeight: 720,
          requireTextureSize: false,
        ),
        isTrue,
        reason: 'Linux 在挂载 Texture 前 rect 恒为 1x1，跳过纹理尺寸门槛时按视频宽高/时长/缓冲判就绪',
      );
      expect(
        desktopPreloadReady(
          texture: stub,
          duration: const Duration(seconds: 60),
          buffer: const Duration(seconds: 2),
          videoWidth: null,
          videoHeight: null,
          requireTextureSize: false,
        ),
        isFalse,
        reason: '跳过纹理尺寸门槛时仍必须等新流解出视频宽高',
      );
    });

    test('isPreloadBundleUsable 按 30 秒安全余量校验预加载签名地址有效期', () {
      final DateTime now = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final int nowSec = now.millisecondsSinceEpoch ~/ 1000;

      expect(
        isPreloadBundleUsable(expiresAt: 0, now: now),
        isTrue,
        reason: 'expiresAt <= 0 表示服务端未返回失效时间，按可用放行',
      );
      expect(
        isPreloadBundleUsable(expiresAt: nowSec + 31, now: now),
        isTrue,
      );
      expect(
        isPreloadBundleUsable(expiresAt: nowSec + 30, now: now),
        isFalse,
        reason: '落入 30 秒安全余量内即视为不可复用，避免提升后播到一半 403',
      );
      expect(
        isPreloadBundleUsable(expiresAt: nowSec - 10, now: now),
        isFalse,
      );
    });

    test('shouldArmPreloadAudioSilence 仅在片尾 5 秒正常播放时开启，回拖/暂停/隐藏立即复位', () {
      bool eval({
        bool isDesktop = true,
        bool preloadReady = true,
        bool autoAdvance = true,
        bool loading = false,
        bool switchingQuality = false,
        bool miniPlayer = false,
        bool casting = false,
        bool bossHidden = false,
        bool appHidden = false,
        bool mainPlaying = true,
        bool mainBuffering = false,
        bool mainCompleted = false,
        Duration position = const Duration(seconds: 56),
        Duration duration = const Duration(seconds: 60),
      }) => shouldArmPreloadAudioSilence(
        isDesktop: isDesktop,
        preloadReady: preloadReady,
        autoAdvanceExpected: autoAdvance,
        loading: loading,
        switchingQuality: switchingQuality,
        miniPlayer: miniPlayer,
        casting: casting,
        bossHidden: bossHidden,
        appHidden: appHidden,
        mainPlaying: mainPlaying,
        mainBuffering: mainBuffering,
        mainCompleted: mainCompleted,
        position: position,
        duration: duration,
      );

      expect(eval(), isTrue);
      // 恰好距片尾 5 秒边界：允许开启。
      expect(eval(position: const Duration(seconds: 55)), isTrue);
      // 回拖离开片尾 5 秒窗口：必须返回 false 触发关闭静音流。
      expect(eval(position: const Duration(seconds: 54, milliseconds: 900)), isFalse);
      expect(eval(position: const Duration(seconds: 10)), isFalse);
      // 暂停、缓冲、播完、老板键隐藏、应用退后台、关闭连播、小窗、投屏均不得维持静音流。
      expect(eval(mainPlaying: false), isFalse);
      expect(eval(mainBuffering: true), isFalse);
      expect(eval(mainCompleted: true), isFalse);
      expect(eval(bossHidden: true), isFalse);
      expect(eval(appHidden: true), isFalse);
      expect(eval(autoAdvance: false), isFalse);
      expect(eval(miniPlayer: true), isFalse);
      expect(eval(casting: true), isFalse);
      expect(eval(preloadReady: false), isFalse);
      expect(eval(isDesktop: false), isFalse);
      expect(eval(position: const Duration(seconds: 60)), isFalse);
    });

    test('已有预加载播放器（就绪或加载中）时跳过片尾截图，避免抢锁编码', () {
      expect(
        shouldCaptureLastFrame(
          isDesktop: true,
          hasLastFrame: false,
          capturingFrame: false,
          autoAdvanceExpected: true,
          hasPreloadOrPreloading: true,
          position: const Duration(seconds: 59),
          duration: const Duration(seconds: 60),
        ),
        isFalse,
      );
      expect(
        shouldCaptureLastFrame(
          isDesktop: true,
          hasLastFrame: false,
          capturingFrame: false,
          autoAdvanceExpected: true,
          hasPreloadOrPreloading: false,
          position: const Duration(seconds: 59),
          duration: const Duration(seconds: 60),
        ),
        isTrue,
      );
      expect(
        shouldCaptureLastFrame(
          isDesktop: false,
          hasLastFrame: false,
          capturingFrame: false,
          autoAdvanceExpected: true,
          hasPreloadOrPreloading: false,
          position: const Duration(seconds: 59),
          duration: const Duration(seconds: 60),
        ),
        isFalse,
      );
    });
  });

  group('SeamlessPreRollScheduler', () {
    testWidgets('进入片尾 800ms 墙钟窗口后按 85ms 提前量精准触发且每集只触发一次', (
      WidgetTester tester,
    ) async {
      int fires = 0;
      final SeamlessPreRollScheduler scheduler = SeamlessPreRollScheduler(
        now: tester.binding.clock.now,
      );

      // 剩 900ms：尚未进入 800ms 窗口，不安排定时器。
      scheduler.update(
        eligible: true,
        position: const Duration(seconds: 59, milliseconds: 100),
        duration: const Duration(seconds: 60),
        rate: 1.0,
        onIgnite: () => fires++,
      );
      expect(scheduler.isArmed, isFalse);

      // 剩 400ms：应安排 400 - 85 = 315ms 后的单次定时器。
      scheduler.update(
        eligible: true,
        position: const Duration(seconds: 59, milliseconds: 600),
        duration: const Duration(seconds: 60),
        rate: 1.0,
        onIgnite: () => fires++,
      );
      expect(scheduler.isArmed, isTrue);

      await tester.pump(const Duration(milliseconds: 314));
      expect(fires, 0);

      await tester.pump(const Duration(milliseconds: 1));
      expect(fires, 1);
      expect(scheduler.hasFired, isTrue);

      // 同一集内后续位置推进不重复触发。
      scheduler.update(
        eligible: true,
        position: const Duration(seconds: 59, milliseconds: 980),
        duration: const Duration(seconds: 60),
        rate: 1.0,
        onIgnite: () => fires++,
      );
      expect(fires, 1);

      // reset 后进入下一集允许重新触发。
      scheduler.reset();
      expect(scheduler.hasFired, isFalse);
      scheduler.update(
        eligible: true,
        position: const Duration(seconds: 59, milliseconds: 940),
        duration: const Duration(seconds: 60),
        rate: 1.0,
        onIgnite: () => fires++,
      );
      expect(fires, 2, reason: '已进入 85ms 内应立即触发');
      scheduler.dispose();
    });

    testWidgets('按倍速折算墙钟剩余时间，拖动/暂停取消后不会误触发', (
      WidgetTester tester,
    ) async {
      int fires = 0;
      final SeamlessPreRollScheduler scheduler = SeamlessPreRollScheduler(
        now: tester.binding.clock.now,
      );

      // 2x 倍速下剩 1000ms 媒体时长 = 500ms 墙钟时长 → 415ms 后触发。
      scheduler.update(
        eligible: true,
        position: const Duration(seconds: 59),
        duration: const Duration(seconds: 60),
        rate: 2.0,
        onIgnite: () => fires++,
      );
      expect(scheduler.isArmed, isTrue);

      await tester.pump(const Duration(milliseconds: 200));
      // 中途暂停/拖动取消：后续时间流逝也不得误触发。
      scheduler.cancel();
      expect(scheduler.isArmed, isFalse);
      await tester.pump(const Duration(seconds: 1));
      expect(fires, 0);

      // 恢复播放后重新安排。
      scheduler.update(
        eligible: true,
        position: const Duration(seconds: 59, milliseconds: 600),
        duration: const Duration(seconds: 60),
        rate: 2.0,
        onIgnite: () => fires++,
      );
      // 400ms / 2.0 = 200ms 墙钟 → 200 - 85 = 115ms 后触发。
      await tester.pump(const Duration(milliseconds: 115));
      expect(fires, 1);
      scheduler.dispose();
    });

    testWidgets('超短片（< 5s）或总开关关闭时不触发微抢跑', (WidgetTester tester) async {
      int fires = 0;
      final SeamlessPreRollScheduler normal = SeamlessPreRollScheduler(
        now: tester.binding.clock.now,
      );
      normal.update(
        eligible: true,
        position: const Duration(seconds: 3, milliseconds: 980),
        duration: const Duration(seconds: 4),
        rate: 1.0,
        onIgnite: () => fires++,
      );
      expect(normal.isArmed, isFalse);
      expect(fires, 0);

      final SeamlessPreRollScheduler disabled = SeamlessPreRollScheduler(
        now: tester.binding.clock.now,
        enabled: false,
      );
      disabled.update(
        eligible: true,
        position: const Duration(seconds: 59, milliseconds: 980),
        duration: const Duration(seconds: 60),
        rate: 1.0,
        onIgnite: () => fires++,
      );
      expect(disabled.isArmed, isFalse);
      expect(fires, 0);
    });
  });

  group('HandoffGate', () {
    testWidgets('等到首次进度推进时立即 commit，且超时不会重复触发', (
      WidgetTester tester,
    ) async {
      final FakePlatformPlayer fake = FakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      int commits = 0;

      final HandoffGate gate = HandoffGate(
        timeout: const Duration(milliseconds: 100),
      );
      gate.start(player: player, onCommit: () => commits++);
      expect(commits, 0);
      expect(gate.isPending, isTrue);

      // position 仍为 0 时不放行。
      fake.tickPosition(Duration.zero);
      await tester.pump();
      expect(commits, 0);

      // 首次推进到 16ms 立即放行。
      fake.tickPosition(const Duration(milliseconds: 16));
      await tester.pump();
      expect(commits, 1);
      expect(gate.isCommitted, isTrue);

      // 超时到期也不重复提交。
      await tester.pump(const Duration(milliseconds: 200));
      expect(commits, 1);
      await player.dispose();
    });

    testWidgets('迟迟没有进度推进时按硬超时兜底放行', (WidgetTester tester) async {
      final FakePlatformPlayer fake = FakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      int commits = 0;

      final HandoffGate gate = HandoffGate(
        timeout: const Duration(milliseconds: 100),
      );
      gate.start(player: player, onCommit: () => commits++);
      await tester.pump(const Duration(milliseconds: 99));
      expect(commits, 0);

      await tester.pump(const Duration(milliseconds: 1));
      expect(commits, 1);
      await player.dispose();
    });

    testWidgets('cancel 后无论是进度推进还是超时都不再 commit', (
      WidgetTester tester,
    ) async {
      final FakePlatformPlayer fake = FakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      int commits = 0;

      final HandoffGate gate = HandoffGate(
        timeout: const Duration(milliseconds: 100),
      );
      gate.start(player: player, onCommit: () => commits++);
      gate.cancel();

      fake.tickPosition(const Duration(milliseconds: 30));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(commits, 0);
      await player.dispose();
    });
    testWidgets('requireDelta=true 时非零首帧 PTS 不会误放行，直到产生真实增量推进', (
      WidgetTester tester,
    ) async {
      final FakePlatformPlayer fake = FakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      int commits = 0;

      // 模拟预热回零后首帧 PTS 为 12ms 的常见 MP4 情况。
      fake.tickPosition(const Duration(milliseconds: 12));
      await tester.pump();

      final HandoffGate gate = HandoffGate(
        timeout: const Duration(milliseconds: 100),
      );
      gate.start(
        player: player,
        requireDelta: true,
        onCommit: () => commits++,
      );
      expect(commits, 0, reason: '不得因回零后的非零首帧 PTS 提前放行');

      // 相同位置重复上报仍不放行。
      fake.tickPosition(const Duration(milliseconds: 12));
      await tester.pump();
      expect(commits, 0);

      // 真正推进到第 1 帧（28ms > 12ms）后立即放行。
      fake.tickPosition(const Duration(milliseconds: 28));
      await tester.pump();
      expect(commits, 1);
      await player.dispose();
    });
  });

  group('桌面提前预加载与主动静音预热', () {
    test('shouldStartDesktopPreload 覆盖提前预加载、片尾拖动与开关回退', () {
      bool eval({
        required Duration position,
        Duration duration = const Duration(seconds: 90),
        bool hasPrefetched = true,
        bool eager = true,
      }) => shouldStartDesktopPreload(
        enabled: true,
        alreadyPreloaded: false,
        preloading: false,
        miniPlayer: false,
        switchingQuality: false,
        loading: false,
        failedThisEpisode: false,
        autoAdvanceExpected: true,
        hasPrefetchedNext: hasPrefetched,
        position: position,
        duration: duration,
        lead: const Duration(seconds: 30),
        eagerEnabled: eager,
      );

      // 刚开播 500ms：避开首秒缓冲竞争，暂不提前预加载。
      expect(eval(position: const Duration(milliseconds: 500)), isFalse);
      // 播满 1s 且已有预解析结果：立即提前预加载（即使距片尾还有 89s）。
      expect(eval(position: const Duration(seconds: 1)), isTrue);
      // 没有预解析结果且不在片尾窗口内：不提前消耗解析额度。
      expect(
        eval(position: const Duration(seconds: 10), hasPrefetched: false),
        isFalse,
      );
      // 进入片尾窗口（哪怕距片尾仅 400ms）：仍允许补发预加载。
      expect(
        eval(
          position: const Duration(seconds: 89, milliseconds: 600),
          hasPrefetched: false,
        ),
        isTrue,
      );
      // 距片尾不足 250ms：来不及建流，放弃。
      expect(
        eval(position: const Duration(seconds: 89, milliseconds: 800)),
        isFalse,
      );
      // 关掉提前预加载开关时退回片尾 30s 窗口。
      expect(
        eval(position: const Duration(seconds: 10), eager: false),
        isFalse,
      );
      expect(
        eval(position: const Duration(seconds: 65), eager: false),
        isTrue,
      );
    });

    testWidgets('warmUpDesktopPreloadPlayer 完成静音短跑、精确回零并维持 audio-stream-silence', (
      WidgetTester tester,
    ) async {
      final FakePlatformPlayer fake = FakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      await player.open(Media('https://example.com/ep2.mp4'), play: false);
      final List<(String, String)> props = <(String, String)>[];
      final List<List<String>> cmds = <List<String>>[];

      final Future<bool> warmFuture = warmUpDesktopPreloadPlayer(
        player: player,
        isCancelled: () => false,
        setProperty: (Player _, String key, String value) async {
          props.add((key, value));
        },
        command: (Player _, List<String> args) async {
          cmds.add(List<String>.of(args));
        },
      );

      await tester.pump();
      expect(props, contains(('hr-seek', 'yes')));
      expect(props, contains(('audio-stream-silence', 'yes')));
      expect(cmds, contains(equals(<String>['ao-reload'])));
      expect(fake.calls, contains('play'));

      // 模拟拉热阶段推进 150ms（超过 120ms 目标）。
      fake.tickPosition(const Duration(milliseconds: 150));
      await tester.pump();
      await tester.pump();

      final bool warmed = await warmFuture;
      expect(warmed, isTrue);
      expect(fake.calls, contains('pause'));
      expect(fake.calls, contains('seek:${Duration.zero}'));
      expect(
        props.where(((String, String) p) => p.$1 == 'audio-stream-silence').last,
        ('audio-stream-silence', 'yes'),
        reason: '预热完成后维持 audio-stream-silence=yes 保持 WASAPI 热待机',
      );
      await player.dispose();
    });

    testWidgets('warmUpDesktopPreloadPlayer 在 keepAudioSilence=false 时回零后关闭 audio-stream-silence', (
      WidgetTester tester,
    ) async {
      final FakePlatformPlayer fake = FakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      await player.open(Media('https://example.com/ep2.mp4'), play: false);
      final List<(String, String)> props = <(String, String)>[];
      final List<List<String>> cmds = <List<String>>[];

      final Future<bool> warmFuture = warmUpDesktopPreloadPlayer(
        player: player,
        isCancelled: () => false,
        keepAudioSilence: false,
        setProperty: (Player _, String key, String value) async {
          props.add((key, value));
        },
        command: (Player _, List<String> args) async {
          cmds.add(List<String>.of(args));
        },
      );

      await tester.pump();
      fake.tickPosition(const Duration(milliseconds: 150));
      await tester.pump();
      await tester.pump();

      final bool warmed = await warmFuture;
      expect(warmed, isTrue);
      final List<(String, String)> silenceWrites = props
          .where(((String, String) p) => p.$1 == 'audio-stream-silence')
          .toList();
      expect(
        silenceWrites,
        const <(String, String)>[('audio-stream-silence', 'no')],
        reason: '提前预加载远离片尾时不得开启 audio-stream-silence=yes，避免 AO 锁死在静音保活态',
      );
      expect(cmds, contains(equals(<String>['ao-reload'])));
      await player.dispose();
    });

    testWidgets('warmUpDesktopPreloadPlayer 中途取消立即静音暂停并关闭 audio-stream-silence', (
      WidgetTester tester,
    ) async {
      final FakePlatformPlayer fake = FakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      await player.open(Media('https://example.com/ep2.mp4'), play: false);
      final List<(String, String)> props = <(String, String)>[];
      final List<List<String>> cmds = <List<String>>[];
      bool cancelled = false;

      final Future<bool> warmFuture = warmUpDesktopPreloadPlayer(
        player: player,
        isCancelled: () => cancelled,
        setProperty: (Player _, String key, String value) async {
          props.add((key, value));
        },
        command: (Player _, List<String> args) async {
          cmds.add(List<String>.of(args));
        },
      );

      await tester.pump();
      cancelled = true;
      fake.tickPosition(const Duration(milliseconds: 30));
      await tester.pump();
      await tester.pump();

      final bool warmed = await warmFuture;
      expect(warmed, isFalse);
      expect(fake.calls, contains('pause'));
      expect(
        props.last,
        ('audio-stream-silence', 'no'),
        reason: '取消预热后必须关掉 audio-stream-silence 避免残留音频会话',
      );
      expect(
        cmds.where((List<String> c) => c.length == 1 && c[0] == 'ao-reload').length,
        2,
        reason: '开启与取消复位均须触发 ao-reload 让 libmpv 真正更新 AO_INIT_STREAM_SILENCE',
      );
      await player.dispose();
    });

    testWidgets('warmUpDesktopPreloadPlayer 跑帧超时失败时复位 audio-stream-silence 并保持暂停', (
      WidgetTester tester,
    ) async {
      final FakePlatformPlayer fake = FakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      await player.open(Media('https://example.com/ep2.mp4'), play: false);
      final List<(String, String)> props = <(String, String)>[];

      final Future<bool> warmFuture = warmUpDesktopPreloadPlayer(
        player: player,
        isCancelled: () => false,
        stepTimeout: const Duration(milliseconds: 100),
        setProperty: (Player _, String key, String value) async {
          props.add((key, value));
        },
      );

      await tester.pump();
      // 模拟弱网：不推进 position，触发阶段 1 超时。
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump();

      final bool warmed = await warmFuture;
      expect(warmed, isFalse);
      expect(fake.calls, contains('pause'));
      expect(
        props.where(((String, String) p) => p.$1 == 'audio-stream-silence').last,
        ('audio-stream-silence', 'no'),
        reason: '预热超时返回 false 时必须关闭 audio-stream-silence，避免长期占用音频输出',
      );
      await player.dispose();
    });

    testWidgets('warmUpDesktopPreloadPlayer 在 fastPlay 抛错时立即释放定时器与监听并复位 audio-stream-silence', (
      WidgetTester tester,
    ) async {
      final _ThrowingPlayFakePlatformPlayer fake =
          _ThrowingPlayFakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      await player.open(Media('https://example.com/ep2.mp4'), play: false);
      final List<(String, String)> props = <(String, String)>[];

      final bool warmed = await warmUpDesktopPreloadPlayer(
        player: player,
        isCancelled: () => false,
        stepTimeout: const Duration(seconds: 5),
        setProperty: (Player _, String key, String value) async {
          props.add((key, value));
        },
      );
      await tester.pump();

      expect(warmed, isFalse);
      expect(
        fake.hasPositionListener,
        isFalse,
        reason: 'fastPlay 抛错后必须立刻取消 position 订阅，不得等到超时',
      );
      expect(
        props.where(((String, String) p) => p.$1 == 'audio-stream-silence').last,
        ('audio-stream-silence', 'no'),
        reason: 'fastPlay 抛错后必须复位 audio-stream-silence',
      );
      await player.dispose();
    });

    testWidgets('warmUpDesktopPreloadPlayer 回零后持续缓冲超时时判失败并复位 audio-stream-silence', (
      WidgetTester tester,
    ) async {
      final _BufferingOnSeekFakePlatformPlayer fake =
          _BufferingOnSeekFakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      await player.open(Media('https://example.com/ep2.mp4'), play: false);
      final List<(String, String)> props = <(String, String)>[];

      final Future<bool> warmFuture = warmUpDesktopPreloadPlayer(
        player: player,
        isCancelled: () => false,
        stepTimeout: const Duration(milliseconds: 100),
        keepAudioSilence: true,
        setProperty: (Player _, String key, String value) async {
          props.add((key, value));
        },
      );

      await tester.pump();
      // 阶段 1 推进成功，随后阶段 2 seek(0) 后持续处于 buffering=true 直到超时。
      fake.tickPosition(const Duration(milliseconds: 150));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump();

      final bool warmed = await warmFuture;
      expect(
        warmed,
        isFalse,
        reason: '阶段 2 回零后仍处于 buffering 直到超时不得判为预热就绪',
      );
      expect(
        props.where(((String, String) p) => p.$1 == 'audio-stream-silence').last,
        ('audio-stream-silence', 'no'),
        reason: '阶段 2 缓冲超时失败时必须复位 audio-stream-silence',
      );
      await player.dispose();
    });
  });

  group('fast* 无锁辅助指令', () {
    test('在 FakePlatformPlayer 上正确透传开流、定位、音量、倍速、播停指令', () async {
      final FakePlatformPlayer fake = FakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      await fastOpen(player, Media('https://example.com/a.mp4'), play: false);
      await fastSetVolume(player, 80);
      await fastSetRate(player, 1.5);
      await fastPlay(player);
      await fastSeek(player, const Duration(milliseconds: 500));
      await fastPause(player);
      await fastStop(player);
      expect(fake.calls, <String>[
        'open:https://example.com/a.mp4',
        'volume:80.0',
        'rate:1.5',
        'play',
        'seek:0:00:00.500000',
        'pause',
        'stop',
      ]);
      await player.dispose();
    });
  });

  group('SuperResolutionRuntime 预加载预挂载与热复用', () {
    Future<void> runWindows(Future<void> Function() body) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await body();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }

    test('快着色器 Anime4K：预加载期已挂载，提升后跳过重复着色器下发与 setSize', () async {
      await runWindows(() async {
        final _TestBridge mainBridge = _TestBridge();
        final _TestBridge preloadBridge = _TestBridge();
        final FakePlatformPlayer mainFake = FakePlatformPlayer();
        final FakePlatformPlayer preloadFake = FakePlatformPlayer();
        final Player mainPlayer = Player(platformPlayer: mainFake);
        final Player preloadPlayer = Player(platformPlayer: preloadFake);
        final List<(int?, int?)> sizeCalls = <(int?, int?)>[];
        final _UnusedPrecompileBackend backend = _UnusedPrecompileBackend();

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (Player p) =>
              identical(p, mainPlayer) ? mainBridge : preloadBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => true,
          textureSizeSetter: (VideoController? _, int? w, int? h) async {
            sizeCalls.add((w, h));
          },
          precompileBackend: backend,
        );

        runtime.attachPlayer(
          mainPlayer,
          null,
          mode: SuperResolutionMode.anime4k,
          tier: SuperResolutionTier.performance,
        );
        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: preloadPlayer,
              videoController: null,
              mode: SuperResolutionMode.anime4k,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);
        expect(preapplied!.textureSize, (width: 2560, height: 1440));
        expect(preloadBridge.props['glsl-shaders'], contains('Anime4K'));
        final int preloadCmdsBeforePromote = preloadBridge.commands.length;
        final int sizeCallsBeforePromote = sizeCalls.length;

        // 提升时传入 preapplied：直接热接管，不重复发 glsl-shaders 或 setSize。
        runtime.attachPlayer(
          preloadPlayer,
          null,
          mode: SuperResolutionMode.anime4k,
          tier: SuperResolutionTier.performance,
          expectPlaying: true,
          allowAutoPause: false,
          preapplied: preapplied,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(preloadBridge.commands.length, preloadCmdsBeforePromote);
        expect(sizeCalls.length, sizeCallsBeforePromote);
        expect(backend.calls, 0);

        runtime.dispose();
        await mainPlayer.dispose();
        await preloadPlayer.dispose();
      });
    });

    test('冷缓存 ArtCNN 不在预加载期阻塞下发，直接返回 null 交由提升后后台编译', () async {
      await runWindows(() async {
        final _TestBridge preloadBridge = _TestBridge();
        final FakePlatformPlayer preloadFake = FakePlatformPlayer();
        final Player preloadPlayer = Player(platformPlayer: preloadFake);
        final _UnusedPrecompileBackend backend = _UnusedPrecompileBackend();

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => preloadBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => false,
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: backend,
        );

        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: preloadPlayer,
              videoController: null,
              mode: SuperResolutionMode.artCnn,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNull);
        expect(preloadBridge.commands, isEmpty);
        expect(backend.calls, 0);

        runtime.dispose();
        await preloadPlayer.dispose();
      });
    });

    test('预加载后用户在提升前关闭超分：attachPlayer 清理预挂载的着色器与纹理尺寸', () async {
      await runWindows(() async {
        final _TestBridge preloadBridge = _TestBridge();
        final FakePlatformPlayer preloadFake = FakePlatformPlayer();
        final Player preloadPlayer = Player(platformPlayer: preloadFake);
        final List<(int?, int?)> sizeCalls = <(int?, int?)>[];

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => preloadBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          textureSizeSetter: (_, int? w, int? h) async {
            sizeCalls.add((w, h));
          },
          precompileBackend: _UnusedPrecompileBackend(),
        );

        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: preloadPlayer,
              videoController: null,
              mode: SuperResolutionMode.anime4k,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);
        expect(sizeCalls.last, (2560, 1440));

        // 提升时用户已经把超分关掉了：必须清空预挂载的着色器并还原纹理尺寸。
        runtime.attachPlayer(
          preloadPlayer,
          null,
          mode: SuperResolutionMode.off,
          tier: SuperResolutionTier.performance,
          expectPlaying: true,
          allowAutoPause: false,
          preapplied: preapplied,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(preloadBridge.props['glsl-shaders'], isEmpty);
        expect(sizeCalls.last, (null, null));

        runtime.dispose();
        await preloadPlayer.dispose();
      });
    });

    test('clearPreloadPlayer 清理复用槽位残留超分滤镜、着色器与纹理尺寸', () async {
      await runWindows(() async {
        final _TestBridge slotBridge = _TestBridge();
        final FakePlatformPlayer slotFake = FakePlatformPlayer();
        final Player slotPlayer = Player(platformPlayer: slotFake);
        final List<(int?, int?)> sizeCalls = <(int?, int?)>[];

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => slotBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          textureSizeSetter: (_, int? w, int? h) async {
            sizeCalls.add((w, h));
          },
          precompileBackend: _UnusedPrecompileBackend(),
        );

        await runtime.prewarmPreloadPlayer(
          player: slotPlayer,
          videoController: null,
          mode: SuperResolutionMode.anime4k,
          tier: SuperResolutionTier.performance,
        );
        expect(slotBridge.props['glsl-shaders'], contains('Anime4K'));

        await runtime.clearPreloadPlayer(
          player: slotPlayer,
          videoController: null,
        );
        expect(slotBridge.props['glsl-shaders'], isEmpty);
        expect(sizeCalls.last, (null, null));

        runtime.dispose();
        await slotPlayer.dispose();
      });
    });

    test('预加载已挂 Anime4K，提升前切至冷缓存 ArtCNN 编译失败时按原预挂模式回退且不失控', () async {
      await runWindows(() async {
        final _TestBridge preloadBridge = _TestBridge();
        final FakePlatformPlayer preloadFake = FakePlatformPlayer();
        final Player preloadPlayer = Player(platformPlayer: preloadFake);
        final _FailingPrecompileBackend failingBackend =
            _FailingPrecompileBackend();
        SuperResolutionMode? fallbackMode;
        SuperResolutionTier? fallbackTier;

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => preloadBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => false,
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: failingBackend,
          onBackgroundCompileFailed: (
            String _,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
          ) {
            fallbackMode = mode;
            fallbackTier = tier;
          },
        );

        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: preloadPlayer,
              videoController: null,
              mode: SuperResolutionMode.anime4k,
              tier: SuperResolutionTier.quality,
            );
        expect(preapplied, isNotNull);
        expect(preloadBridge.props['glsl-shaders'], contains('Anime4K'));

        preloadFake.emitVideoSize(1280, 720);
        runtime.setMediaContext(media: 'https://example.com/ep2.mp4');
        runtime.attachPlayer(
          preloadPlayer,
          null,
          mode: SuperResolutionMode.artCnn,
          tier: SuperResolutionTier.performance,
          expectPlaying: true,
          allowAutoPause: false,
          preapplied: preapplied,
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(failingBackend.calls, 1);
        expect(fallbackMode, SuperResolutionMode.anime4k);
        expect(fallbackTier, SuperResolutionTier.quality);
        expect(runtime.mayHaveEffectsOn(preloadPlayer), isTrue);

        runtime.dispose();
        await preloadPlayer.dispose();
      });
    });

    test('mayHaveEffectsOn 在关闭超分尚未落完前保持为 true，清理完成后归 false', () async {
      await runWindows(() async {
        final _TestBridge mainBridge = _TestBridge();
        final FakePlatformPlayer mainFake = FakePlatformPlayer();
        final Player mainPlayer = Player(platformPlayer: mainFake);

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => mainBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: _UnusedPrecompileBackend(),
        );

        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: mainPlayer,
              videoController: null,
              mode: SuperResolutionMode.anime4k,
              tier: SuperResolutionTier.performance,
            );
        runtime.attachPlayer(
          mainPlayer,
          null,
          mode: SuperResolutionMode.anime4k,
          tier: SuperResolutionTier.performance,
          preapplied: preapplied,
        );
        expect(runtime.mayHaveEffectsOn(mainPlayer), isTrue);

        // 发起关闭超分但尚未等待异步队列落盘：旧播放器仍带残留着色器。
        final Future<bool> turnOff = runtime.apply(
          player: mainPlayer,
          mode: SuperResolutionMode.off,
          tier: SuperResolutionTier.performance,
        );
        expect(runtime.mayHaveEffectsOn(mainPlayer), isTrue);

        await turnOff;
        expect(runtime.mayHaveEffectsOn(mainPlayer), isFalse);

        runtime.dispose();
        await mainPlayer.dispose();
      });
    });

    test('预加载预热期间捕获 GLSL 编译错误时，自动清理预加载超分并移除损坏的热缓存标记', () async {
      await runWindows(() async {
        final _TestBridge preloadBridge = _TestBridge();
        final _LogFakePlatformPlayer preloadFake = _LogFakePlatformPlayer();
        final Player preloadPlayer = Player(platformPlayer: preloadFake);
        final List<(int?, int?)> sizeCalls = <(int?, int?)>[];
        int removedMarkers = 0;

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => preloadBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => true,
          shaderCacheWarmMarkerRemover: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async {
            removedMarkers++;
          },
          textureSizeSetter: (_, int? w, int? h) async {
            sizeCalls.add((w, h));
          },
          precompileBackend: _UnusedPrecompileBackend(),
        );

        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: preloadPlayer,
              videoController: null,
              mode: SuperResolutionMode.artCnn,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);
        expect(preloadBridge.props['glsl-shaders'], contains('ArtCNN'));

        // 模拟主动静音预热跑帧期间 mpv 报出 D3DCompile 错误。
        preloadFake.emitLog(
          prefix: 'vo/gpu',
          level: 'error',
          text: 'D3DCompile failed for user_shader ArtCNN_C4F16.glsl',
        );
        await Future<void>.delayed(Duration.zero);

        final bool healthy = await runtime.verifyPreloadSuperResolution(
          player: preloadPlayer,
          videoController: null,
          state: preapplied!,
        );
        expect(healthy, isFalse);
        expect(preapplied.failed, isTrue);
        expect(removedMarkers, 1);
        expect(preloadBridge.props['glsl-shaders'], isEmpty);
        expect(sizeCalls.last, (null, null));

        runtime.dispose();
        await preloadPlayer.dispose();
      });
    });

    test('预加载硬件 VPP 在预热期间被 mpv 禁用时，verifyPreloadSuperResolution 判失败并清理', () async {
      await runWindows(() async {
        final _TestBridge preloadBridge = _TestBridge();
        final FakePlatformPlayer preloadFake = FakePlatformPlayer();
        final Player preloadPlayer = Player(platformPlayer: preloadFake);

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => preloadBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: _UnusedPrecompileBackend(),
        );

        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: preloadPlayer,
              videoController: null,
              mode: SuperResolutionMode.rtxVsr,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);
        expect(preloadBridge.props['vf'], contains('d3d11vpp'));

        // 模拟首帧渲染时 mpv 静默禁用 d3d11vpp。
        preloadBridge.props['vf'] = '';
        final bool healthy = await runtime.verifyPreloadSuperResolution(
          player: preloadPlayer,
          videoController: null,
          state: preapplied!,
        );
        expect(healthy, isFalse);
        expect(preapplied.failed, isTrue);

        runtime.dispose();
        await preloadPlayer.dispose();
      });
    });

    test('驻留期间捕获超分错误的 preapplied 在提升时不会被误复用，而是重新走下发/后台编译流程', () async {
      await runWindows(() async {
        final _TestBridge preloadBridge = _TestBridge();
        final _LogFakePlatformPlayer preloadFake = _LogFakePlatformPlayer();
        final Player preloadPlayer = Player(platformPlayer: preloadFake);
        final _UnusedPrecompileBackend backend = _UnusedPrecompileBackend();
        bool cacheWarm = true;

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => preloadBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => cacheWarm,
          shaderCacheWarmMarkerRemover: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async {
            cacheWarm = false;
          },
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: backend,
        );

        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: preloadPlayer,
              videoController: null,
              mode: SuperResolutionMode.artCnn,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);

        // 驻留期间捕获编译错误：删除损坏热缓存并清理预加载槽。
        preloadFake.emitLog(
          prefix: 'vo/gpu',
          level: 'error',
          text: 'shaderc compile error in user_shader',
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(preapplied!.failed, isTrue);
        expect(cacheWarm, isFalse);

        // 提升时即使仍传入该 preapplied，也应拒绝热复用并重新触发后台编译自愈。
        preloadFake.emitVideoSize(1280, 720);
        runtime.setMediaContext(media: 'https://example.com/ep2.mp4');
        runtime.attachPlayer(
          preloadPlayer,
          null,
          mode: SuperResolutionMode.artCnn,
          tier: SuperResolutionTier.performance,
          expectPlaying: true,
          allowAutoPause: false,
          preapplied: preapplied,
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(backend.calls, 1);

        runtime.dispose();
        await preloadPlayer.dispose();
      });
    });

    test('旧主播放器在途 _scheduleFallback 不会破坏热接管新主播放器的纹理状态与缓存标记', () async {
      await runWindows(() async {
        final _TestBridge oldBridge = _TestBridge();
        final _TestBridge newBridge = _TestBridge();
        final _LogFakePlatformPlayer oldFake = _LogFakePlatformPlayer();
        final _LogFakePlatformPlayer newFake = _LogFakePlatformPlayer();
        final Player oldPlayer = Player(platformPlayer: oldFake);
        final Player newPlayer = Player(platformPlayer: newFake);
        final Completer<void> oldMarkerGate = Completer<void>();
        final List<String> removedFor = <String>[];
        final List<(int?, int?)> sizeCalls = <(int?, int?)>[];
        int fallbackCallbacks = 0;

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (Player p) =>
              identical(p, oldPlayer) ? oldBridge : newBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => true,
          shaderCacheWarmMarkerRemover: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async {
            removedFor.add('${width}x$height');
            if (!oldMarkerGate.isCompleted) {
              await oldMarkerGate.future;
            }
          },
          textureSizeSetter: (_, int? w, int? h) async {
            sizeCalls.add((w, h));
          },
          precompileBackend: _UnusedPrecompileBackend(),
          onFallback: (_) => fallbackCallbacks++,
        );

        // 旧主播放器挂载 1280x720 -> 2560x1440 的 Anime4K。
        oldFake.emitVideoSize(1280, 720);
        runtime.attachPlayer(
          oldPlayer,
          null,
          mode: SuperResolutionMode.anime4k,
          tier: SuperResolutionTier.performance,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // 预加载槽为新集（1080x1920 -> 2160x3840）完成热预挂载。
        newBridge.props['dwidth'] = '1080';
        newBridge.props['dheight'] = '1920';
        newFake.emitVideoSize(1080, 1920);
        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: newPlayer,
              videoController: null,
              mode: SuperResolutionMode.anime4k,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);
        expect(preapplied!.textureSize, (width: 2160, height: 3840));

        // 旧主播放器触发运行期着色器报错，排入 _scheduleFallback 并停在删标记处。
        oldFake.emitLog(
          prefix: 'vo/gpu',
          level: 'error',
          text: 'D3DCompile failed for user_shader',
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // 在旧 fallback 尚未落完时，新主播放器走热接管快路径。
        runtime.attachPlayer(
          newPlayer,
          null,
          mode: SuperResolutionMode.anime4k,
          tier: SuperResolutionTier.performance,
          expectPlaying: true,
          allowAutoPause: false,
          preapplied: preapplied,
        );

        // 放行旧主播放器的 fallback 清理，不应污染新主播放器状态或误回调 onFallback。
        oldMarkerGate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(fallbackCallbacks, 0);
        expect(runtime.mayHaveEffectsOn(newPlayer), isTrue);
        expect(oldBridge.props['glsl-shaders'], isEmpty);
        expect(newBridge.props['glsl-shaders'], contains('Anime4K'));

        // 新主播放器随后关闭超分时，仍必须还原纹理尺寸（证明 _textureOverridden 未被旧任务清零）。
        final int sizeCallsBeforeOff = sizeCalls.length;
        await runtime.apply(
          player: newPlayer,
          videoController: null,
          mode: SuperResolutionMode.off,
          tier: SuperResolutionTier.performance,
        );
        expect(sizeCalls.length, greaterThan(sizeCallsBeforeOff));
        expect(sizeCalls.last, (null, null));

        runtime.dispose();
        await oldPlayer.dispose();
        await newPlayer.dispose();
      });
    });

    test('旧主播放器排队的 _syncTextureSize 不会在热接管后把旧分辨率写到新主播放器', () async {
      await runWindows(() async {
        final _TestBridge oldBridge = _TestBridge();
        final _TestBridge newBridge = _TestBridge();
        final FakePlatformPlayer oldFake = FakePlatformPlayer();
        final FakePlatformPlayer newFake = FakePlatformPlayer();
        final Player oldPlayer = Player(platformPlayer: oldFake);
        final Player newPlayer = Player(platformPlayer: newFake);
        final Completer<void> firstSizeGate = Completer<void>();
        final List<(int?, int?)> sizeCalls = <(int?, int?)>[];
        bool gatedOnce = false;

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (Player p) =>
              identical(p, oldPlayer) ? oldBridge : newBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          textureSizeSetter: (_, int? w, int? h) async {
            sizeCalls.add((w, h));
            if (!gatedOnce && w == 1280 && h == 720) {
              gatedOnce = true;
              await firstSizeGate.future;
            }
          },
          precompileBackend: _UnusedPrecompileBackend(),
        );

        oldFake.emitVideoSize(1280, 720);
        runtime.attachPlayer(
          oldPlayer,
          null,
          mode: SuperResolutionMode.anime4k,
          tier: SuperResolutionTier.performance,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // 预加载新集 1080x1920 -> 2160x3840。
        newBridge.props['dwidth'] = '1080';
        newBridge.props['dheight'] = '1920';
        newFake.emitVideoSize(1080, 1920);
        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: newPlayer,
              videoController: null,
              mode: SuperResolutionMode.anime4k,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);

        // 旧主播放器连续触发两次 videoParams：第 1 次卡住队列，第 2 次（960x540 -> 1920x1080）排队等待。
        oldFake.emitVideoSize(640, 360);
        await Future<void>.delayed(Duration.zero);
        oldFake.emitVideoSize(960, 540);
        await Future<void>.delayed(Duration.zero);

        // 热接管到新主播放器后放行队列，旧的 1920x1080 不得下发到新主播放器。
        runtime.attachPlayer(
          newPlayer,
          null,
          mode: SuperResolutionMode.anime4k,
          tier: SuperResolutionTier.performance,
          expectPlaying: true,
          allowAutoPause: false,
          preapplied: preapplied,
        );
        firstSizeGate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(sizeCalls, isNot(contains((1920, 1080))));

        runtime.dispose();
        await oldPlayer.dispose();
        await newPlayer.dispose();
      });
    });

    test('waitPreloadCleanup 等待预加载失败的异步清理落完后才返回，避免回收槽复用竞态', () async {
      await runWindows(() async {
        final _TestBridge preloadBridge = _TestBridge();
        final _LogFakePlatformPlayer preloadFake = _LogFakePlatformPlayer();
        final Player preloadPlayer = Player(platformPlayer: preloadFake);
        final Completer<void> markerRemovalGate = Completer<void>();

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => preloadBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => true,
          shaderCacheWarmMarkerRemover: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async {
            await markerRemovalGate.future;
          },
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: _UnusedPrecompileBackend(),
        );

        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: preloadPlayer,
              videoController: null,
              mode: SuperResolutionMode.artCnn,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);

        preloadFake.emitLog(
          prefix: 'vo/gpu',
          level: 'error',
          text: 'D3DCompile failed for user_shader',
        );
        await Future<void>.delayed(Duration.zero);
        expect(preapplied!.failed, isTrue);

        runtime.releasePreloadState(preapplied);
        bool waited = false;
        final Future<void> waitFuture = runtime
            .waitPreloadCleanup(preapplied)
            .then((_) => waited = true);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(waited, isFalse, reason: '异步清理未完成前 waitPreloadCleanup 不得提前放行');

        markerRemovalGate.complete();
        await waitFuture;
        expect(waited, isTrue);
        expect(preloadBridge.props['glsl-shaders'], isEmpty);

        runtime.dispose();
        await preloadPlayer.dispose();
      });
    });

    test('prewarmPreloadPlayer 在 GLSL 下发或设纹理期间正常 dispose 不误删健康热缓存标记', () async {
      await runWindows(() async {
        // 场景 A：glsl-shaders set 挂起期间退页 dispose。
        final Completer<void> setGate = Completer<void>();
        final _GatedTestBridge bridgeA = _GatedTestBridge(
          onCommand: (List<String> args) async {
            if (args.length >= 4 &&
                args[2] == 'glsl-shaders' &&
                args[3] == 'set') {
              await setGate.future;
            }
          },
        );
        final FakePlatformPlayer fakeA = FakePlatformPlayer();
        final Player playerA = Player(platformPlayer: fakeA);
        int removedA = 0;

        final SuperResolutionRuntime runtimeA = SuperResolutionRuntime(
          bridgeFactory: (_) => bridgeA,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => true,
          shaderCacheWarmMarkerRemover: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async {
            removedA++;
          },
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: _UnusedPrecompileBackend(),
        );

        final Future<PreloadSuperResolutionState?> prewarmA = runtimeA
            .prewarmPreloadPlayer(
              player: playerA,
              videoController: null,
              mode: SuperResolutionMode.artCnn,
              tier: SuperResolutionTier.performance,
            );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        runtimeA.dispose();
        setGate.complete();
        expect(await prewarmA, isNull);
        expect(removedA, 0, reason: '正常退页中断预挂载不得删除磁盘上健康的热缓存标记');
        await playerA.dispose();

        // 场景 B：dispose 后底层因播放器销毁抛出异常进入 catch，同样不得删健康缓存标记。
        final Completer<void> throwGate = Completer<void>();
        final _GatedTestBridge bridgeB = _GatedTestBridge(
          onCommand: (List<String> args) async {
            if (args.length >= 4 &&
                args[2] == 'glsl-shaders' &&
                args[3] == 'set') {
              await throwGate.future;
              throw StateError('Player disposed');
            }
          },
        );
        final FakePlatformPlayer fakeB = FakePlatformPlayer();
        final Player playerB = Player(platformPlayer: fakeB);
        int removedB = 0;

        final SuperResolutionRuntime runtimeB = SuperResolutionRuntime(
          bridgeFactory: (_) => bridgeB,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => true,
          shaderCacheWarmMarkerRemover: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async {
            removedB++;
          },
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: _UnusedPrecompileBackend(),
        );

        final Future<PreloadSuperResolutionState?> prewarmB = runtimeB
            .prewarmPreloadPlayer(
              player: playerB,
              videoController: null,
              mode: SuperResolutionMode.artCnn,
              tier: SuperResolutionTier.performance,
            );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        runtimeB.dispose();
        throwGate.complete();
        expect(await prewarmB, isNull);
        expect(removedB, 0, reason: '退页销毁引发的命令异常不得误删热缓存标记');
        await playerB.dispose();

        // 场景 C：dispose 前已捕获真实着色器编译错误，仍须删除损坏的热缓存标记。
        final Completer<void> sizeGate = Completer<void>();
        final _TestBridge bridgeC = _TestBridge();
        final _LogFakePlatformPlayer fakeC = _LogFakePlatformPlayer();
        final Player playerC = Player(platformPlayer: fakeC);
        int removedC = 0;

        final SuperResolutionRuntime runtimeC = SuperResolutionRuntime(
          bridgeFactory: (_) => bridgeC,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => true,
          shaderCacheWarmMarkerRemover: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async {
            removedC++;
          },
          textureSizeSetter: (_, int? w, int? h) async {
            if (w != null && h != null && !sizeGate.isCompleted) {
              await sizeGate.future;
            }
          },
          precompileBackend: _UnusedPrecompileBackend(),
        );

        final Future<PreloadSuperResolutionState?> prewarmC = runtimeC
            .prewarmPreloadPlayer(
              player: playerC,
              videoController: null,
              mode: SuperResolutionMode.artCnn,
              tier: SuperResolutionTier.performance,
            );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        fakeC.emitLog(
          prefix: 'vo/gpu',
          level: 'error',
          text: 'D3DCompile failed for user_shader ArtCNN_C4F16.glsl',
        );
        await Future<void>.delayed(Duration.zero);
        runtimeC.dispose();
        sizeGate.complete();
        expect(await prewarmC, isNull);
        expect(removedC, 1, reason: '销毁前已发生真实着色器错误时仍须删除损坏的热缓存标记');
        await playerC.dispose();
      });
    });

    test('cancelPreloadSuperResolution 清理预加载槽效果且保留热缓存标记，切冷缓存 ArtCNN 不复活已关闭模式', () async {
      await runWindows(() async {
        final _TestBridge preloadBridge = _TestBridge();
        final FakePlatformPlayer preloadFake = FakePlatformPlayer();
        final Player preloadPlayer = Player(platformPlayer: preloadFake);
        final _FailingPrecompileBackend failingBackend =
            _FailingPrecompileBackend();
        final List<(int?, int?)> sizeCalls = <(int?, int?)>[];
        int removedMarkers = 0;
        SuperResolutionMode? fallbackMode;
        SuperResolutionTier? fallbackTier;

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => preloadBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => false,
          shaderCacheWarmMarkerRemover: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async {
            removedMarkers++;
          },
          textureSizeSetter: (_, int? w, int? h) async {
            sizeCalls.add((w, h));
          },
          precompileBackend: failingBackend,
          onBackgroundCompileFailed: (
            String _,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
          ) {
            fallbackMode = mode;
            fallbackTier = tier;
          },
        );

        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: preloadPlayer,
              videoController: null,
              mode: SuperResolutionMode.anime4k,
              tier: SuperResolutionTier.quality,
            );
        expect(preapplied, isNotNull);
        expect(preloadBridge.props['glsl-shaders'], contains('Anime4K'));
        expect(sizeCalls.last, (2560, 1440));

        // 模拟用户在当前集关闭超分（或运行期回退至 off）后主动取消预加载槽超分。
        await runtime.cancelPreloadSuperResolution(
          player: preloadPlayer,
          videoController: null,
          state: preapplied!,
        );
        expect(preapplied.failed, isTrue);
        expect(removedMarkers, 0, reason: '主动关闭超分清理预加载槽不得删除健康缓存标记');
        expect(preloadBridge.props['glsl-shaders'], isEmpty);
        expect(sizeCalls.last, (null, null));

        // 随后用户切到冷缓存 ArtCNN 并换集提升：编译失败必须回退到 off，不得复活 Anime4K。
        preloadFake.emitVideoSize(1280, 720);
        runtime.setMediaContext(media: 'https://example.com/ep2.mp4');
        runtime.attachPlayer(
          preloadPlayer,
          null,
          mode: SuperResolutionMode.artCnn,
          tier: SuperResolutionTier.performance,
          expectPlaying: true,
          allowAutoPause: false,
          preapplied: preapplied,
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(failingBackend.calls, 1);
        expect(fallbackMode, SuperResolutionMode.off);
        expect(fallbackTier, SuperResolutionTier.performance);
        expect(runtime.mayHaveEffectsOn(preloadPlayer), isFalse);

        runtime.dispose();
        await preloadPlayer.dispose();
      });
    });

    test('cancelPreloadSuperResolution 清理在途时立即提升或回收，attachPlayer 与 waitPreloadCleanup 串行排空后再执行', () async {
      await runWindows(() async {
        final Completer<void> clearGate = Completer<void>();
        final _GatedTestBridge preloadBridge = _GatedTestBridge(
          onCommand: (List<String> args) async {
            if (args.length >= 4 &&
                args[2] == 'glsl-shaders' &&
                args[3] == 'clr' &&
                !clearGate.isCompleted) {
              await clearGate.future;
            }
          },
        );
        final FakePlatformPlayer preloadFake = FakePlatformPlayer();
        final Player preloadPlayer = Player(platformPlayer: preloadFake);

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => preloadBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: _UnusedPrecompileBackend(),
        );

        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: preloadPlayer,
              videoController: null,
              mode: SuperResolutionMode.anime4k,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);

        // 发起取消清理但卡在 glsl-shaders clr 阶段。
        final Future<void> cancelFuture = runtime.cancelPreloadSuperResolution(
          player: preloadPlayer,
          videoController: null,
          state: preapplied!,
        );
        bool cleanupWaited = false;
        final Future<void> waitFuture = runtime
            .waitPreloadCleanup(preapplied)
            .then((_) => cleanupWaited = true);

        // 紧接着立即切到 FSRCNN 并提升该播放器。
        preloadFake.emitVideoSize(1280, 720);
        runtime.attachPlayer(
          preloadPlayer,
          null,
          mode: SuperResolutionMode.fsrcnn,
          tier: SuperResolutionTier.performance,
          expectPlaying: true,
          allowAutoPause: false,
          preapplied: preapplied,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(cleanupWaited, isFalse);
        expect(
          preloadBridge.props['glsl-shaders'],
          isNot(contains('FSRCNN')),
          reason: '在途清理完成前，新模式的下发必须排队等待',
        );

        // 放行旧清理后，FSRCNN 随后下发且不会被旧 clr 反向抹掉。
        clearGate.complete();
        await cancelFuture;
        await waitFuture;
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(cleanupWaited, isTrue);
        expect(preloadBridge.props['glsl-shaders'], contains('FSRCNN'));

        runtime.dispose();
        await preloadPlayer.dispose();
      });
    });

    test('waitPendingTasks 排空旧主播放器在途 _scheduleFallback 后再复用槽位，避免抹掉新集超分', () async {
      await runWindows(() async {
        final _TestBridge oldBridge = _TestBridge();
        final _TestBridge newBridge = _TestBridge();
        final _LogFakePlatformPlayer oldFake = _LogFakePlatformPlayer();
        final FakePlatformPlayer newFake = FakePlatformPlayer();
        final Player oldPlayer = Player(platformPlayer: oldFake);
        final Player newPlayer = Player(platformPlayer: newFake);
        final Completer<void> markerGate = Completer<void>();

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (Player p) =>
              identical(p, oldPlayer) ? oldBridge : newBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmMarkerRemover: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async {
            if (!markerGate.isCompleted) {
              await markerGate.future;
            }
          },
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: _UnusedPrecompileBackend(),
        );

        oldFake.emitVideoSize(1280, 720);
        runtime.attachPlayer(
          oldPlayer,
          null,
          mode: SuperResolutionMode.anime4k,
          tier: SuperResolutionTier.performance,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: newPlayer,
              videoController: null,
              mode: SuperResolutionMode.anime4k,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);

        // 旧主播放器触发运行期错误，清理卡在删缓存标记阶段。
        oldFake.emitLog(
          prefix: 'vo/gpu',
          level: 'error',
          text: 'D3DCompile failed for user_shader',
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));

        // 切集提升前快照旧主队列，随后热接管新主播放器。
        bool drained = false;
        final Future<void> oldPending = runtime
            .waitPendingTasks()
            .then((_) => drained = true);
        runtime.attachPlayer(
          newPlayer,
          null,
          mode: SuperResolutionMode.anime4k,
          tier: SuperResolutionTier.performance,
          expectPlaying: true,
          allowAutoPause: false,
          preapplied: preapplied,
        );
        await Future<void>.delayed(const Duration(milliseconds: 15));
        expect(drained, isFalse, reason: '旧主清理未完成前待机槽不得提前放行复用');

        // 放行旧清理并排空后再复用 oldPlayer 预挂载下一集，新着色器不会被旧任务清空。
        markerGate.complete();
        await oldPending;
        expect(drained, isTrue);
        expect(oldBridge.props['glsl-shaders'], isEmpty);

        final PreloadSuperResolutionState? reusedSr = await runtime
            .prewarmPreloadPlayer(
              player: oldPlayer,
              videoController: null,
              mode: SuperResolutionMode.anime4k,
              tier: SuperResolutionTier.performance,
            );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(reusedSr, isNotNull);
        expect(oldBridge.props['glsl-shaders'], contains('Anime4K'));

        runtime.dispose();
        await oldPlayer.dispose();
        await newPlayer.dispose();
      });
    });

    test('切至其他非后台编译超分模式时作废旧预挂状态，再切冷缓存 ArtCNN 失败不复活旧模式', () async {
      await runWindows(() async {
        final _TestBridge preloadBridge = _TestBridge();
        final FakePlatformPlayer preloadFake = FakePlatformPlayer();
        final Player preloadPlayer = Player(platformPlayer: preloadFake);
        final _FailingPrecompileBackend failingBackend =
            _FailingPrecompileBackend();
        SuperResolutionMode? fallbackMode;
        SuperResolutionTier? fallbackTier;

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => preloadBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => false,
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: failingBackend,
          onBackgroundCompileFailed: (
            String _,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
          ) {
            fallbackMode = mode;
            fallbackTier = tier;
          },
        );

        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: preloadPlayer,
              videoController: null,
              mode: SuperResolutionMode.anime4k,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);

        // 同模式同档位无需清理；直切后台编译模式 ArtCNN 保留既有基线；
        // 切至其他非后台编译模式（FSRCNN / 硬件 VPP / 不同档位）或 off 均须作废旧预挂。
        expect(
          shouldClearPreloadSuperResolution(
            targetMode: SuperResolutionMode.anime4k,
            targetTier: SuperResolutionTier.performance,
            selectionChanged: false,
            backgroundCompileMode: false,
            preloadState: preapplied,
          ),
          isFalse,
        );
        expect(
          shouldClearPreloadSuperResolution(
            targetMode: SuperResolutionMode.artCnn,
            targetTier: SuperResolutionTier.performance,
            selectionChanged: true,
            backgroundCompileMode: true,
            preloadState: preapplied,
          ),
          isFalse,
        );
        expect(
          shouldClearPreloadSuperResolution(
            targetMode: SuperResolutionMode.fsrcnn,
            targetTier: SuperResolutionTier.performance,
            selectionChanged: true,
            backgroundCompileMode: false,
            preloadState: preapplied,
          ),
          isTrue,
        );
        expect(
          shouldClearPreloadSuperResolution(
            targetMode: SuperResolutionMode.anime4k,
            targetTier: SuperResolutionTier.quality,
            selectionChanged: true,
            backgroundCompileMode: false,
            preloadState: preapplied,
          ),
          isTrue,
        );
        expect(
          shouldClearPreloadSuperResolution(
            targetMode: SuperResolutionMode.off,
            targetTier: SuperResolutionTier.performance,
            selectionChanged: true,
            backgroundCompileMode: false,
            preloadState: preapplied,
          ),
          isTrue,
        );

        // 按判据作废旧预挂 Anime4K 后再切至冷缓存 ArtCNN 并提升：
        // 编译失败不得复活已被切走的 Anime4K。
        await runtime.cancelPreloadSuperResolution(
          player: preloadPlayer,
          videoController: null,
          state: preapplied!,
        );
        preloadFake.emitVideoSize(1280, 720);
        runtime.setMediaContext(media: 'https://example.com/ep2.mp4');
        runtime.attachPlayer(
          preloadPlayer,
          null,
          mode: SuperResolutionMode.artCnn,
          tier: SuperResolutionTier.performance,
          expectPlaying: true,
          allowAutoPause: false,
          preapplied: preapplied,
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));

        expect(failingBackend.calls, 1);
        expect(fallbackMode, SuperResolutionMode.off);
        expect(fallbackTier, SuperResolutionTier.performance);

        runtime.dispose();
        await preloadPlayer.dispose();
      });
    });
  });

  group('无缝交接取消后播停判定', () {
    test('EOF 门控/播完态交接取消后保持暂停不再调用 playOrPause，避免重播上一集', () {
      expect(
        shouldPauseWithoutToggleAfterHandoffCancel(
          wasHandoffActive: true,
          mainPlaying: false,
        ),
        isTrue,
      );
      expect(
        shouldPauseWithoutToggleAfterHandoffCancel(
          wasHandoffActive: true,
          mainPlaying: true,
        ),
        isFalse,
        reason: '微抢跑期间主播放器仍在播放，取消交接后仍需调用 playOrPause 暂停主播放器',
      );
      expect(
        shouldPauseWithoutToggleAfterHandoffCancel(
          wasHandoffActive: false,
          mainPlaying: false,
        ),
        isFalse,
        reason: '非交接态在片尾暂停后按播放键仍应允许重播当前集',
      );
    });
  });

  group('PR #218 审查缺陷回归用例', () {
    Future<void> runWindows(Future<void> Function() body) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await body();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }

    test('shouldWarmUpDesktopPreload 跳过外挂音轨与加密 DASH 分片流，避免预热回零触发 CENC seek 异常', () {
      expect(
        shouldWarmUpDesktopPreload(
          hasAudioTrack: false,
          hasContentKey: false,
          isDash: false,
        ),
        isTrue,
      );
      expect(
        shouldWarmUpDesktopPreload(
          hasAudioTrack: false,
          hasContentKey: true,
          isDash: false,
        ),
        isTrue,
        reason: '单文件加密 MP4 无分片索引错位风险，允许主动预热',
      );
      expect(
        shouldWarmUpDesktopPreload(
          hasAudioTrack: true,
          hasContentKey: false,
          isDash: false,
        ),
        isFalse,
      );
      expect(
        shouldWarmUpDesktopPreload(
          hasAudioTrack: true,
          hasContentKey: true,
          isDash: true,
        ),
        isFalse,
      );
      expect(
        shouldWarmUpDesktopPreload(
          hasAudioTrack: false,
          hasContentKey: true,
          isDash: true,
        ),
        isFalse,
      );
      expect(
        shouldWarmUpDesktopPreload(
          hasAudioTrack: false,
          hasContentKey: false,
          isDash: false,
          enabled: false,
        ),
        isFalse,
      );
    });

    test('fastSetAudioStreamSilence 按 reloadAudio 决定是否补发 ao-reload', () async {
      final FakePlatformPlayer fake = FakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      final List<String> events = <String>[];

      await fastSetAudioStreamSilence(
        player,
        true,
        reloadAudio: true,
        setProperty: (Player _, String key, String value) async {
          events.add('prop:$key=$value');
        },
        command: (Player _, List<String> args) async {
          events.add('cmd:${args.join(' ')}');
        },
      );
      await fastSetAudioStreamSilence(
        player,
        false,
        reloadAudio: false,
        setProperty: (Player _, String key, String value) async {
          events.add('prop:$key=$value');
        },
        command: (Player _, List<String> args) async {
          events.add('cmd:${args.join(' ')}');
        },
      );

      expect(events, const <String>[
        'prop:audio-stream-silence=yes',
        'cmd:ao-reload',
        'prop:audio-stream-silence=no',
      ]);
      await player.dispose();
    });

    test('buildDemuxerLavfOptions 明文复用保留 media_kit 默认参数，加密流附加 decryption_key', () async {
      final FakePlatformPlayer fake = FakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);

      final String clearOpts = buildDemuxerLavfOptions(player);
      expect(clearOpts, contains('seg_max_retry=5'));
      expect(clearOpts, contains('strict=experimental'));
      expect(clearOpts, contains('allowed_extensions=ALL'));
      expect(clearOpts, contains('protocol_whitelist=['));
      expect(clearOpts, isNot(contains('decryption_key=')));

      final String encryptedOpts = buildDemuxerLavfOptions(
        player,
        decryptionKeyHex: '00112233445566778899aabbccddeeff',
      );
      expect(encryptedOpts, contains('seg_max_retry=5'));
      expect(encryptedOpts, contains('allowed_extensions=ALL'));
      expect(
        encryptedOpts,
        endsWith(',decryption_key=00112233445566778899aabbccddeeff'),
      );
      await player.dispose();
    });

    test('verifyPreloadSuperResolution 硬件 VPP 校验期间收到致命日志时先排空在途清理再返回 false', () async {
      await runWindows(() async {
        final Completer<void> getVfEntered = Completer<void>();
        final Completer<void> getVfRelease = Completer<void>();
        final Completer<void> cleanupGate = Completer<void>();
        int removeVfCalls = 0;

        final _VerifyRaceBridge bridge = _VerifyRaceBridge(
          onGetProperty: (String prop) async {
            if (prop == 'vf' && !getVfEntered.isCompleted) {
              getVfEntered.complete();
              await getVfRelease.future;
            }
          },
          onCommand: (List<String> args) async {
            if (args.length >= 4 && args[1] == 'vf' && args[2] == 'remove') {
              removeVfCalls++;
              if (removeVfCalls >= 2 && !cleanupGate.isCompleted) {
                await cleanupGate.future;
              }
            }
          },
        );
        final _LogFakePlatformPlayer fake = _LogFakePlatformPlayer();
        final Player player = Player(platformPlayer: fake);

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => bridge,
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: _UnusedPrecompileBackend(),
        );

        // prewarmPreloadPlayer 内部先清一次 vf（removeVfCalls=1），再追加 d3d11vpp
        // 并校验一次 getProperty('vf')，所以重置门控使测试只拦截 verify 阶段。
        bridge.interceptGetVf = false;
        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: player,
              videoController: null,
              mode: SuperResolutionMode.rtxVsr,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);
        expect(removeVfCalls, 1);

        bridge.interceptGetVf = true;
        bool verifyDone = false;
        final Future<bool> verifyFuture = runtime
            .verifyPreloadSuperResolution(
              player: player,
              videoController: null,
              state: preapplied!,
            )
            .then((bool ok) {
              verifyDone = true;
              return ok;
            });

        await getVfEntered.future;
        // 模拟 getProperty('vf') 挂起期间日志流收到 d3d11vpp 致命报错，启动在途清理。
        fake.emitLog(
          prefix: 'vf',
          level: 'error',
          text: 'Disabling filter apex_sr.00 because it has failed.',
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(preapplied.failed, isTrue);

        // 放行 getProperty('vf')，但清理仍卡在 cleanupGate：verify 不得提前返回。
        getVfRelease.complete();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(
          verifyDone,
          isFalse,
          reason: 'verifyPreloadSuperResolution 必须等待在途 _cleanupInFlight 完成',
        );
        expect(
          removeVfCalls,
          2,
          reason: '存在在途清理时不得重复触发第二路 _cleanPreloadMpv',
        );

        cleanupGate.complete();
        expect(await verifyFuture, isFalse);
        expect(verifyDone, isTrue);
        expect(removeVfCalls, 2);

        runtime.dispose();
        await player.dispose();
      });
    });

    test('shouldInvalidateInFlightPreloadSuperResolution 在后台编译回退或代次变化时作废不匹配预挂', () async {
      await runWindows(() async {
        final _TestBridge bridge = _TestBridge();
        final FakePlatformPlayer fake = FakePlatformPlayer();
        final Player player = Player(platformPlayer: fake);

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (_) => bridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => true,
          textureSizeSetter: (_, _, _) async {},
          precompileBackend: _UnusedPrecompileBackend(),
        );

        final PreloadSuperResolutionState? preappliedArtCnn = await runtime
            .prewarmPreloadPlayer(
              player: player,
              videoController: null,
              mode: SuperResolutionMode.artCnn,
              tier: SuperResolutionTier.quality,
            );
        expect(preappliedArtCnn, isNotNull);

        // 后台编译失败回退至 Anime4K：即便未推进 epoch，也必须作废不匹配的 ArtCNN 预挂。
        expect(
          shouldInvalidateInFlightPreloadSuperResolution(
            currentMode: SuperResolutionMode.anime4k,
            currentTier: SuperResolutionTier.performance,
            backgroundCompileMode: false,
            resetEpochChanged: false,
            preloadState: preappliedArtCnn!,
          ),
          isTrue,
        );
        // 若先失败回退（推进 epoch）再切到另一档 ArtCNN：resetEpochChanged=true 必须作废旧预挂。
        expect(
          shouldInvalidateInFlightPreloadSuperResolution(
            currentMode: SuperResolutionMode.artCnn,
            currentTier: SuperResolutionTier.performance,
            backgroundCompileMode: true,
            resetEpochChanged: true,
            preloadState: preappliedArtCnn,
          ),
          isTrue,
        );
        // 未推进 epoch 且仍在后台编译模式：允许保留已有预挂作为编译期基线。
        expect(
          shouldInvalidateInFlightPreloadSuperResolution(
            currentMode: SuperResolutionMode.artCnn,
            currentTier: SuperResolutionTier.quality,
            backgroundCompileMode: true,
            resetEpochChanged: false,
            preloadState: preappliedArtCnn,
          ),
          isFalse,
        );

        runtime.dispose();
        await player.dispose();
      });
    });

    testWidgets('runDesktopPreloadWarmup 成功预热后保持静音待命并停在零点', (
      WidgetTester tester,
    ) async {
      final FakePlatformPlayer fake = FakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      await player.open(Media('https://example.com/ep2.mp4'), play: false);
      final List<(String, String)> props = <(String, String)>[];
      final List<List<String>> cmds = <List<String>>[];

      final Future<DesktopWarmupOutcome> outcomeFuture =
          runDesktopPreloadWarmup(
            player: player,
            isCancelled: () => false,
            keepAudioSilence: true,
            setProperty: (Player _, String key, String value) async {
              props.add((key, value));
            },
            command: (Player _, List<String> args) async {
              cmds.add(List<String>.of(args));
            },
          );

      await tester.pump();
      fake.tickPosition(const Duration(milliseconds: 150));
      await tester.pump();
      await tester.pump();

      expect(await outcomeFuture, DesktopWarmupOutcome.warmed);
      expect(fake.calls, contains('play'));
      expect(fake.calls, contains('pause'));
      expect(fake.calls, contains('seek:${Duration.zero}'));
      expect(fake.state.position, Duration.zero);
      expect(
        props.where(((String, String) p) => p.$1 == 'audio-stream-silence').last,
        ('audio-stream-silence', 'yes'),
        reason: '片尾二次静音预热结束后继续保持热待命，切集才不会再出现音频空窗',
      );
      expect(cmds, contains(equals(<String>['ao-reload'])));
      await player.dispose();
    });

    testWidgets('runDesktopPreloadWarmup 两次回零仍超容差时返回 needsFreshSlot 且不抛异常', (
      WidgetTester tester,
    ) async {
      final _ControllableSeekFakePlatformPlayer fake =
          _ControllableSeekFakePlatformPlayer(allowSeekResetAfter: 99);
      final Player player = Player(platformPlayer: fake);
      await player.open(Media('https://example.com/ep2.mp4'), play: false);
      final List<(String, String)> props = <(String, String)>[];

      final Future<DesktopWarmupOutcome> outcomeFuture =
          runDesktopPreloadWarmup(
            player: player,
            isCancelled: () => false,
            stepTimeout: const Duration(milliseconds: 80),
            retrySettleDelay: const Duration(milliseconds: 40),
            keepAudioSilence: true,
            setProperty: (Player _, String key, String value) async {
              props.add((key, value));
            },
          );

      await tester.pump();
      // 阶段 1 推进到 150ms，随后阶段 2 与补做回零均卡在 150ms。
      fake.tickPosition(const Duration(milliseconds: 150));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 60));

      final DesktopWarmupOutcome outcome = await outcomeFuture;
      expect(outcome, DesktopWarmupOutcome.needsFreshSlot);
      expect(
        fake.calls.where((String c) => c == 'seek:${Duration.zero}').length,
        2,
        reason: '预热内回零一次、外层补做回零一次后仍超容差才请求重建零 seek 槽',
      );
      expect(
        props.where(((String, String) p) => p.$1 == 'audio-stream-silence').last,
        ('audio-stream-silence', 'no'),
      );
      await player.dispose();
    });

    testWidgets('runDesktopPreloadWarmup 二次回零停稳时返回 settledAtZero，中途取消返回 cancelled', (
      WidgetTester tester,
    ) async {
      // 场景 A：第二次 seek 成功把位置回落到 20ms（<= 45ms 容差）。
      final _ControllableSeekFakePlatformPlayer fakeA =
          _ControllableSeekFakePlatformPlayer(
            allowSeekResetAfter: 2,
            resetPosition: const Duration(milliseconds: 20),
          );
      final Player playerA = Player(platformPlayer: fakeA);
      await playerA.open(Media('https://example.com/ep2.mp4'), play: false);

      final Future<DesktopWarmupOutcome> outcomeAFuture =
          runDesktopPreloadWarmup(
            player: playerA,
            isCancelled: () => false,
            stepTimeout: const Duration(milliseconds: 80),
            retrySettleDelay: const Duration(milliseconds: 40),
          );

      await tester.pump();
      fakeA.tickPosition(const Duration(milliseconds: 150));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 60));

      expect(await outcomeAFuture, DesktopWarmupOutcome.settledAtZero);
      await playerA.dispose();

      // 场景 B：补做回零等待期间被取消。
      final _ControllableSeekFakePlatformPlayer fakeB =
          _ControllableSeekFakePlatformPlayer(allowSeekResetAfter: 99);
      final Player playerB = Player(platformPlayer: fakeB);
      await playerB.open(Media('https://example.com/ep2.mp4'), play: false);
      bool cancelled = false;

      final Future<DesktopWarmupOutcome> outcomeBFuture =
          runDesktopPreloadWarmup(
            player: playerB,
            isCancelled: () => cancelled,
            stepTimeout: const Duration(milliseconds: 80),
            retrySettleDelay: const Duration(milliseconds: 60),
          );

      await tester.pump();
      fakeB.tickPosition(const Duration(milliseconds: 150));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      cancelled = true;
      await tester.pump(const Duration(milliseconds: 80));

      expect(await outcomeBFuture, DesktopWarmupOutcome.cancelled);
      await playerB.dispose();
    });

    testWidgets('runDesktopPreloadWarmup 在 seek(0) 后持续缓冲时返回 needsFreshSlot 而非 settledAtZero', (
      WidgetTester tester,
    ) async {
      final _BufferingOnSeekFakePlatformPlayer fake =
          _BufferingOnSeekFakePlatformPlayer();
      final Player player = Player(platformPlayer: fake);
      await player.open(Media('https://example.com/ep2.mp4'), play: false);
      final List<(String, String)> props = <(String, String)>[];

      final Future<DesktopWarmupOutcome> outcomeFuture =
          runDesktopPreloadWarmup(
            player: player,
            isCancelled: () => false,
            stepTimeout: const Duration(milliseconds: 80),
            retrySettleDelay: const Duration(milliseconds: 40),
            keepAudioSilence: true,
            setProperty: (Player _, String key, String value) async {
              props.add((key, value));
            },
          );

      await tester.pump();
      // 阶段 1 推进至 150ms，随后阶段 2 与补做回零均把 position 置 0 但持续 buffering=true。
      fake.tickPosition(const Duration(milliseconds: 150));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 60));

      final DesktopWarmupOutcome outcome = await outcomeFuture;
      expect(
        outcome,
        DesktopWarmupOutcome.needsFreshSlot,
        reason: '回零后位置虽为 0 但持续 buffering 不得判为 settledAtZero',
      );
      expect(
        fake.calls.where((String c) => c == 'seek:${Duration.zero}').length,
        2,
      );
      expect(
        props.where(((String, String) p) => p.$1 == 'audio-stream-silence').last,
        ('audio-stream-silence', 'no'),
      );
      await player.dispose();
    });

    test('旧集超分 _scheduleFallback 排队期间被同模式同分辨率新集热接管，不误删共用暖缓存标记', () async {
      await runWindows(() async {
        final _TestBridge oldBridge = _TestBridge();
        final _TestBridge newBridge = _TestBridge();
        final _LogFakePlatformPlayer oldFake = _LogFakePlatformPlayer();
        final _LogFakePlatformPlayer newFake = _LogFakePlatformPlayer();
        final Player oldPlayer = Player(platformPlayer: oldFake);
        final Player newPlayer = Player(platformPlayer: newFake);
        final Completer<void> queueBlocker = Completer<void>();
        bool blockedOnce = false;
        int removedMarkers = 0;
        int fallbackCallbacks = 0;

        final SuperResolutionRuntime runtime = SuperResolutionRuntime(
          bridgeFactory: (Player p) =>
              identical(p, oldPlayer) ? oldBridge : newBridge,
          shaderPreparer: (_) async => r'C:\shaders',
          shaderCacheDirProvider: () async => 'C:/cache',
          shaderCacheWarmChecker: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async => true,
          shaderCacheWarmMarkerRemover: (
            String cacheDir,
            SuperResolutionMode mode,
            SuperResolutionTier tier,
            List<String> names,
            String dir, {
            int? width,
            int? height,
            String? hwdec,
          }) async {
            removedMarkers++;
          },
          textureSizeSetter: (_, int? w, int? h) async {
            if (!blockedOnce && w == 1280 && h == 720) {
              blockedOnce = true;
              await queueBlocker.future;
            }
          },
          precompileBackend: _UnusedPrecompileBackend(),
          onFallback: (_) => fallbackCallbacks++,
        );

        // 旧集与新集同为 1280x720 + Anime4K 性能档，共用同一份磁盘暖缓存标记。
        oldFake.emitVideoSize(1280, 720);
        runtime.attachPlayer(
          oldPlayer,
          null,
          mode: SuperResolutionMode.anime4k,
          tier: SuperResolutionTier.performance,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        newFake.emitVideoSize(1280, 720);
        final PreloadSuperResolutionState? preapplied = await runtime
            .prewarmPreloadPlayer(
              player: newPlayer,
              videoController: null,
              mode: SuperResolutionMode.anime4k,
              tier: SuperResolutionTier.performance,
            );
        expect(preapplied, isNotNull);

        // 用一次 _syncTextureSize(640x360 -> 1280x720) 占住主串行队列，
        // 使随后排入的旧集 _scheduleFallback 在真正开始执行前处于排队态。
        oldFake.emitVideoSize(640, 360);
        await Future<void>.delayed(Duration.zero);

        oldFake.emitLog(
          prefix: 'vo/gpu',
          level: 'error',
          text: 'D3DCompile failed for user_shader',
        );
        await Future<void>.delayed(Duration.zero);

        // 在旧回退任务真正执行前，新集完成热接管。
        runtime.attachPlayer(
          newPlayer,
          null,
          mode: SuperResolutionMode.anime4k,
          tier: SuperResolutionTier.performance,
          expectPlaying: true,
          allowAutoPause: false,
          preapplied: preapplied,
        );

        // 放行队列让旧回退任务执行完毕。
        queueBlocker.complete();
        await runtime.waitPendingTasks();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(
          removedMarkers,
          0,
          reason: '已失去当前归属的旧集回退任务不得删除与新集共用的磁盘暖缓存标记',
        );
        expect(fallbackCallbacks, 0);
        expect(
          oldBridge.props['glsl-shaders'],
          isEmpty,
          reason: '旧播放器自身仍需完成着色器清理',
        );
        expect(newBridge.props['glsl-shaders'], contains('Anime4K'));
        expect(runtime.mayHaveEffectsOn(newPlayer), isTrue);

        runtime.dispose();
        await oldPlayer.dispose();
        await newPlayer.dispose();
      });
    });

    test('shouldWarmUpPreloadAudioSilence 屏蔽外挂音轨与加密 DASH，缺流信息时回退静态待命', () {
      expect(
        shouldWarmUpPreloadAudioSilence(
          hasBundle: true,
          hasStream: true,
          hasAudioTrack: false,
          hasContentKey: false,
          isDash: false,
        ),
        isTrue,
      );
      expect(
        shouldWarmUpPreloadAudioSilence(
          hasBundle: true,
          hasStream: true,
          hasAudioTrack: false,
          hasContentKey: true,
          isDash: false,
        ),
        isTrue,
        reason: '单文件加密 MP4 允许片尾二次静音预热',
      );
      expect(
        shouldWarmUpPreloadAudioSilence(
          hasBundle: true,
          hasStream: true,
          hasAudioTrack: true,
          hasContentKey: false,
          isDash: false,
        ),
        isFalse,
        reason: '外挂音轨禁止片尾主动预热与 fastSeek(0)',
      );
      expect(
        shouldWarmUpPreloadAudioSilence(
          hasBundle: true,
          hasStream: true,
          hasAudioTrack: false,
          hasContentKey: true,
          isDash: true,
        ),
        isFalse,
        reason: '加密 DASH 禁止片尾主动预热与 fastSeek(0)',
      );
      expect(
        shouldWarmUpPreloadAudioSilence(
          hasBundle: false,
          hasStream: true,
          hasAudioTrack: false,
          hasContentKey: false,
          isDash: false,
        ),
        isFalse,
      );
      expect(
        shouldWarmUpPreloadAudioSilence(
          hasBundle: true,
          hasStream: false,
          hasAudioTrack: false,
          hasContentKey: false,
          isDash: false,
        ),
        isFalse,
      );
    });

    test('isSeamlessHandoffPending 识别等待预热完成的待提升交接，暂停取消后不误重播已结束旧集', () {
      final bool pending = isSeamlessHandoffPending(
        preRollIgnited: false,
        handoffCommitting: false,
        promoteAfterAudioWarmup: true,
      );
      expect(pending, isTrue);
      expect(
        shouldPauseWithoutToggleAfterHandoffCancel(
          wasHandoffActive: pending,
          mainPlaying: false,
        ),
        isTrue,
        reason: '旧集播完等待预热期间按暂停应取消交接并保持暂停，不得调用 playOrPause 重播旧集',
      );
      expect(
        isSeamlessHandoffPending(
          preRollIgnited: false,
          handoffCommitting: false,
          promoteAfterAudioWarmup: false,
        ),
        isFalse,
      );
    });

    testWidgets('PreloadAudioWarmupCoordinator 暂停后立即切集再释放旧预热，新集持续播放且音量正常', (
      WidgetTester tester,
    ) async {
      final PreloadAudioWarmupCoordinator coordinator =
          PreloadAudioWarmupCoordinator();
      final Completer<void> abortPauseEntered = Completer<void>();
      final Completer<void> abortPauseRelease = Completer<void>();
      final _GatedPauseFakePlatformPlayer fake = _GatedPauseFakePlatformPlayer(
        onPause: () async {
          if (!abortPauseEntered.isCompleted) {
            abortPauseEntered.complete();
            await abortPauseRelease.future;
          }
        },
      );
      final Player preload = Player(platformPlayer: fake);
      await preload.open(Media('https://example.com/ep2.mp4'), play: false);
      int armToken = 1;
      bool silenceActive = true;

      // 1) 片尾启动静音预热。
      final int runToken = armToken;
      final Future<void> warmupTask = coordinator.run<void>(preload, () async {
        await runDesktopPreloadWarmup(
          player: preload,
          isCancelled: () => runToken != armToken || !silenceActive,
          keepAudioSilence: true,
        );
      });

      await tester.pump();
      expect(coordinator.isBusy(preload), isTrue);

      // 2) 预热短跑中用户按暂停：token 失效触发取消，但旧预热仍在 abortSilently 的 pause 处挂起。
      armToken++;
      silenceActive = false;
      fake.tickPosition(const Duration(milliseconds: 90));
      await tester.pump();
      await abortPauseEntered.future;
      expect(
        coordinator.isBusy(preload),
        isTrue,
        reason: '即使预热已被暂停取消，其清理任务落完前仍必须保持 busy',
      );

      // 3) 暂停后立即切到下一集：提升前必须等待同一实例的旧预热清理完全结束。
      bool promotePending = true;
      int promoteWaitToken = 1;
      bool promoted = false;
      final Future<void> promoteFuture = () async {
        final int myToken = promoteWaitToken;
        await coordinator.waitForIdle(preload);
        if (!promotePending || myToken != promoteWaitToken) {
          return;
        }
        if (preload.state.position > kDesktopWarmupZeroTolerance) {
          await fastPause(preload);
          await fastSeek(preload, Duration.zero);
        }
        promotePending = false;
        await fastSetVolume(preload, 85);
        await fastPlay(preload);
        promoted = true;
      }();

      await tester.pump();
      expect(
        promoted,
        isFalse,
        reason: '旧预热尚未退出前不得提前移交播放器',
      );
      expect(fake.calls, isNot(contains('volume:85.0')));

      // 4) 释放旧预热清理：旧预热先完成静音与暂停，随后新集从零点以正常音量起播。
      abortPauseRelease.complete();
      await warmupTask;
      await promoteFuture;
      await tester.pump();

      expect(promoted, isTrue);
      expect(coordinator.isBusy(preload), isFalse);
      expect(fake.state.playing, isTrue, reason: '新集应持续播放，不被旧预热迟到暂停');
      expect(fake.state.volume, 85.0, reason: '新集音量应保持 85，不被旧预热迟到清零');
      expect(fake.state.position, Duration.zero, reason: '被取消预热停在非零位时交接前应回零');
      final int lastZeroVol = fake.calls.lastIndexOf('volume:0.0');
      final int newVol = fake.calls.indexOf('volume:85.0');
      final int finalPlay = fake.calls.lastIndexOf('play');
      final int lastPause = fake.calls.lastIndexOf('pause');
      expect(lastZeroVol, lessThan(newVol));
      expect(lastPause, lessThan(finalPlay));

      // 5) 验证待提升被暂停取消后，预热结束不再提交切集，且回收前等待旧预热落完再 stop。
      final Completer<void> recycleGate = Completer<void>();
      final _GatedPauseFakePlatformPlayer fake2 = _GatedPauseFakePlatformPlayer(
        onPause: () async {
          if (!recycleGate.isCompleted) {
            await recycleGate.future;
          }
        },
      );
      final Player preload2 = Player(platformPlayer: fake2);
      await preload2.open(Media('https://example.com/ep3.mp4'), play: false);
      int armToken2 = 1;
      bool promoted2 = false;
      bool pending2 = true;
      int waitToken2 = 1;

      final Future<void> warmup2 = coordinator.run<void>(preload2, () async {
        await runDesktopPreloadWarmup(
          player: preload2,
          isCancelled: () => armToken2 != 1,
          keepAudioSilence: true,
        );
      });
      await tester.pump();

      final Future<void> cancelledPromote = () async {
        final int t = waitToken2;
        await coordinator.waitForIdle(preload2);
        if (!pending2 || t != waitToken2) {
          return;
        }
        promoted2 = true;
      }();

      // 暂停取消待提升请求并触发回收：必须等旧预热退出后才执行 stop，且不提交切集。
      pending2 = false;
      waitToken2++;
      armToken2++;
      fake2.tickPosition(const Duration(milliseconds: 60));
      await tester.pump();
      bool stoppedAfterIdle = false;
      final Future<void> recycleStop = () async {
        await coordinator.waitForIdle(preload2);
        await fastStop(preload2);
        stoppedAfterIdle = true;
      }();
      await tester.pump();
      expect(stoppedAfterIdle, isFalse, reason: '旧预热未落完前回收槽不得提前执行 fastStop');

      recycleGate.complete();
      await warmup2;
      await cancelledPromote;
      await recycleStop;
      expect(promoted2, isFalse, reason: '暂停取消待提升后，预热结束不得再提交切集');
      expect(stoppedAfterIdle, isTrue);
      expect(fake2.calls.last, 'stop');

      await preload.dispose();
      await preload2.dispose();
    });

    testWidgets('补做回零暂停在途时再次切集：旧请求复核 token 退出不发过期 seek(0)，新请求串行回零后正常起播', (
      WidgetTester tester,
    ) async {
      final PreloadAudioWarmupCoordinator coordinator =
          PreloadAudioWarmupCoordinator();
      final Completer<void> firstPauseEntered = Completer<void>();
      final Completer<void> firstPauseRelease = Completer<void>();
      int pauseCalls = 0;
      final _GatedPauseFakePlatformPlayer fake = _GatedPauseFakePlatformPlayer(
        onPause: () async {
          pauseCalls++;
          if (pauseCalls == 1 && !firstPauseEntered.isCompleted) {
            firstPauseEntered.complete();
            await firstPauseRelease.future;
          }
        },
      );
      final Player preload = Player(platformPlayer: fake);
      await preload.open(Media('https://example.com/ep2.mp4'), play: false);
      fake.tickPosition(const Duration(milliseconds: 150));
      await tester.pump();

      Player? preloadSlot = preload;
      int promoteWaitToken = 1;
      bool promotePending = true;
      int firstSeekObserved = 0;
      bool secondPromoted = false;

      // 第一次切集（自动连播）：进入串行补做回零并卡在 fastPause。
      final int firstToken = promoteWaitToken;
      final Future<void> firstPromote = () async {
        final bool settled = await coordinator.run<bool>(
          preload,
          () => settlePreloadPlayerAtZero(
            player: preload,
            isCancelled: () =>
                !promotePending ||
                firstToken != promoteWaitToken ||
                !identical(preloadSlot, preload),
          ),
        );
        if (!settled || !promotePending || firstToken != promoteWaitToken) {
          return;
        }
        firstSeekObserved++;
      }();

      await firstPauseEntered.future;
      expect(
        coordinator.isBusy(preload),
        isTrue,
        reason: '补做 fastPause 在途时实例必须保持 busy，防止二次切集直接提升',
      );

      // 在第一次补做 pause 尚未返回时，用户再次手动点「下一集」：
      // 递增 waitToken 并经 coordinator.waitForIdle 等待第一次退出后再串行回零提升。
      final int secondToken = ++promoteWaitToken;
      final Future<void> secondPromote = () async {
        await coordinator.waitForIdle(preload);
        if (!promotePending ||
            secondToken != promoteWaitToken ||
            !identical(preloadSlot, preload)) {
          return;
        }
        final bool settled = await coordinator.run<bool>(
          preload,
          () => settlePreloadPlayerAtZero(
            player: preload,
            isCancelled: () =>
                !promotePending ||
                secondToken != promoteWaitToken ||
                !identical(preloadSlot, preload),
          ),
        );
        if (!settled ||
            !promotePending ||
            secondToken != promoteWaitToken ||
            !identical(preloadSlot, preload)) {
          return;
        }
        promotePending = false;
        preloadSlot = null;
        await fastSetVolume(preload, 85);
        await fastPlay(preload);
        secondPromoted = true;
      }();

      await tester.pump();
      expect(secondPromoted, isFalse, reason: '第一次补做暂停未退出前不得提前提升');
      expect(
        fake.calls.where((String c) => c == 'seek:${Duration.zero}'),
        isEmpty,
      );

      // 放行第一次 fastPause：第一次复核 token 发现已过期，不发 seek(0) 直接退出；
      // 第二次随后串行回零并提升起播。
      firstPauseRelease.complete();
      await firstPromote;
      await secondPromote;
      await tester.pump();

      expect(firstSeekObserved, 0);
      expect(secondPromoted, isTrue);
      expect(
        fake.calls.where((String c) => c == 'seek:${Duration.zero}').length,
        1,
        reason: '只有有效的第二次请求发出一次 seek(0)，过期第一次请求在 pause 返回后立即放弃',
      );
      final int seekIdx = fake.calls.indexOf('seek:${Duration.zero}');
      final int volIdx = fake.calls.indexOf('volume:85.0');
      final int playIdx = fake.calls.lastIndexOf('play');
      expect(seekIdx, lessThan(volIdx));
      expect(volIdx, lessThan(playIdx));
      expect(fake.state.playing, isTrue);
      expect(fake.state.volume, 85.0);
      expect(fake.state.position, Duration.zero);

      await preload.dispose();
    });

    testWidgets('settlePreloadPlayerAtZero 在 seek 返回成功但位置不变或持续缓冲时判失败并回退普通开流', (
      WidgetTester tester,
    ) async {
      // 场景 A：seek(0) 返回成功但位置始终停在 150ms -> 超时返回 false，丢弃脏槽并回退冷开流。
      final _ControllableSeekFakePlatformPlayer stuckFake =
          _ControllableSeekFakePlatformPlayer(allowSeekResetAfter: 99);
      final Player stuckPlayer = Player(platformPlayer: stuckFake);
      await stuckPlayer.open(Media('https://example.com/ep2.mp4'), play: false);
      stuckFake.tickPosition(const Duration(milliseconds: 150));
      await tester.pump();

      final Future<bool> stuckFuture = settlePreloadPlayerAtZero(
        player: stuckPlayer,
        isCancelled: () => false,
        timeout: const Duration(milliseconds: 80),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        await stuckFuture,
        isFalse,
        reason: 'seek(0) 返回但位置仍停在 150ms 不得判为停稳零点',
      );
      expect(stuckFake.calls, contains('seek:${Duration.zero}'));
      expect(stuckFake.state.position, const Duration(milliseconds: 150));
      await stuckPlayer.dispose();

      // 场景 B：seek(0) 位置归零但持续 buffering=true -> 超时返回 false。
      final _BufferingOnSeekFakePlatformPlayer bufferingFake =
          _BufferingOnSeekFakePlatformPlayer();
      final Player bufferingPlayer = Player(platformPlayer: bufferingFake);
      await bufferingPlayer.open(
        Media('https://example.com/ep2.mp4'),
        play: false,
      );
      bufferingFake.tickPosition(const Duration(milliseconds: 150));
      await tester.pump();

      final Future<bool> bufferingFuture = settlePreloadPlayerAtZero(
        player: bufferingPlayer,
        isCancelled: () => false,
        timeout: const Duration(milliseconds: 80),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        await bufferingFuture,
        isFalse,
        reason: 'seek(0) 后持续 buffering=true 不得判为可提升',
      );
      await bufferingPlayer.dispose();

      // 场景 C：seek(0) 后位置异步回到容差内（20ms）且未缓冲 -> 立即返回 true。
      final _ControllableSeekFakePlatformPlayer asyncFake =
          _ControllableSeekFakePlatformPlayer(allowSeekResetAfter: 99);
      final Player asyncPlayer = Player(platformPlayer: asyncFake);
      await asyncPlayer.open(Media('https://example.com/ep2.mp4'), play: false);
      asyncFake.tickPosition(const Duration(milliseconds: 150));
      await tester.pump();

      final Future<bool> asyncFuture = settlePreloadPlayerAtZero(
        player: asyncPlayer,
        isCancelled: () => false,
        timeout: const Duration(seconds: 2),
      );
      await tester.pump();
      asyncFake.tickPosition(const Duration(milliseconds: 20));
      await tester.pump();

      expect(await asyncFuture, isTrue);
      await asyncPlayer.dispose();
    });

    testWidgets('已有首帧门控且缓冲中手动切集：直接确保 fastPlay 并提交，不再误入暂停回零把新集留在暂停态', (
      WidgetTester tester,
    ) async {
      // 1) 路由判据：门控/微抢跑在途时即便处于缓冲或位置超容差，手动切集也走 commitActiveHandoff。
      expect(
        resolvePreloadPromoteAction(
          handoffCommitting: true,
          preRollIgnited: false,
          gateFirstMotion: false,
          audioWarmupBusy: false,
          isDesktop: true,
          position: Duration.zero,
          buffering: true,
        ),
        PreloadPromoteAction.commitActiveHandoff,
      );
      expect(
        resolvePreloadPromoteAction(
          handoffCommitting: false,
          preRollIgnited: true,
          gateFirstMotion: false,
          audioWarmupBusy: false,
          isDesktop: true,
          position: const Duration(milliseconds: 60),
          buffering: true,
        ),
        PreloadPromoteAction.commitActiveHandoff,
      );
      expect(
        resolvePreloadPromoteAction(
          handoffCommitting: true,
          preRollIgnited: false,
          gateFirstMotion: true,
          audioWarmupBusy: false,
          isDesktop: true,
          position: Duration.zero,
          buffering: true,
        ),
        PreloadPromoteAction.ignoreDuplicateHandoff,
      );
      expect(
        resolvePreloadPromoteAction(
          handoffCommitting: false,
          preRollIgnited: false,
          gateFirstMotion: false,
          audioWarmupBusy: false,
          isDesktop: true,
          position: const Duration(milliseconds: 120),
          buffering: false,
        ),
        PreloadPromoteAction.waitAndSettleAudio,
      );

      // 2) 真实状态机顺序：EOF 自动提升起播并挂 HandoffGate -> 进入 buffering -> 手动切集立即提交。
      final _BufferingOnSeekFakePlatformPlayer fake =
          _BufferingOnSeekFakePlatformPlayer();
      final Player nextPlayer = Player(platformPlayer: fake);
      await nextPlayer.open(Media('https://example.com/ep2.mp4'), play: false);
      bool handoffCommitting = false;
      bool preRollIgnited = false;
      HandoffGate? activeGate;
      int commits = 0;

      void promote({required bool gateFirstMotion}) {
        final PreloadPromoteAction action = resolvePreloadPromoteAction(
          handoffCommitting: handoffCommitting,
          preRollIgnited: preRollIgnited,
          gateFirstMotion: gateFirstMotion,
          audioWarmupBusy: false,
          isDesktop: true,
          position: nextPlayer.state.position,
          buffering: nextPlayer.state.buffering,
        );
        switch (action) {
          case PreloadPromoteAction.ignoreDuplicateHandoff:
            return;
          case PreloadPromoteAction.commitActiveHandoff:
            activeGate?.cancel();
            activeGate = null;
            unawaited(fastPlay(nextPlayer));
            handoffCommitting = false;
            preRollIgnited = false;
            commits++;
            return;
          case PreloadPromoteAction.waitAndSettleAudio:
            fail('已有首帧门控在途时手动切集不得回退进入暂停回零路径');
          case PreloadPromoteAction.startPromote:
            unawaited(fastSetVolume(nextPlayer, 80));
            unawaited(fastPlay(nextPlayer));
            if (!gateFirstMotion) {
              commits++;
              return;
            }
            handoffCommitting = true;
            final HandoffGate gate = HandoffGate(timeout: kHandoffGateTimeout);
            activeGate = gate;
            gate.start(
              player: nextPlayer,
              onCommit: () {
                if (!identical(activeGate, gate)) return;
                activeGate = null;
                handoffCommitting = false;
                commits++;
              },
            );
        }
      }

      // EOF 自动提升：起播并进入首帧门控。
      promote(gateFirstMotion: true);
      await tester.pump();
      expect(handoffCommitting, isTrue);
      expect(commits, 0);

      // 尚未推进首帧即进入缓冲（模拟弱网缓冲抖动），此时用户点击手动下一集。
      fake.state = fake.state.copyWith(buffering: true);
      promote(gateFirstMotion: false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));

      expect(commits, 1, reason: '手动切集应立即提交且门控超时不得重复提交');
      expect(fake.state.playing, isTrue, reason: '提交后新集必须处于播放态而非暂停态');
      expect(fake.state.volume, 80.0);
      expect(
        fake.calls,
        isNot(contains('pause')),
        reason: '已有门控在途的播放器不应被误暂停回零',
      );
      await nextPlayer.dispose();
    });
  });
}

class _GatedPauseFakePlatformPlayer extends FakePlatformPlayer {
  _GatedPauseFakePlatformPlayer({Future<void> Function()? onPause}) {
    this.onPause = onPause;
  }
}

class _ControllableSeekFakePlatformPlayer extends FakePlatformPlayer {
  _ControllableSeekFakePlatformPlayer({
    required this.allowSeekResetAfter,
    this.resetPosition = Duration.zero,
  });

  final int allowSeekResetAfter;
  final Duration resetPosition;
  int _seekCalls = 0;

  @override
  Future<void> seek(Duration duration) async {
    _seekCalls++;
    calls.add('seek:$duration');
    if (_seekCalls >= allowSeekResetAfter) {
      state = state.copyWith(position: resetPosition, completed: false);
      if (!positionController.isClosed) {
        positionController.add(resetPosition);
      }
    }
  }
}

class _VerifyRaceBridge extends _TestBridge {
  _VerifyRaceBridge({this.onGetProperty, this.onCommand});

  final Future<void> Function(String property)? onGetProperty;
  final Future<void> Function(List<String> args)? onCommand;
  bool interceptGetVf = false;

  @override
  Future<String> getProperty(String property) async {
    if (interceptGetVf && onGetProperty != null) {
      await onGetProperty!(property);
    }
    return super.getProperty(property);
  }

  @override
  Future<void> command(List<String> args) async {
    if (onCommand != null) {
      await onCommand!(args);
    }
    await super.command(args);
  }
}

class _GatedTestBridge extends _TestBridge {
  _GatedTestBridge({this.onCommand});

  final Future<void> Function(List<String> args)? onCommand;

  @override
  Future<void> command(List<String> args) async {
    final Future<void> Function(List<String> args)? hook = onCommand;
    if (hook != null) {
      await hook(args);
    }
    await super.command(args);
  }
}

class _FailingPrecompileBackend implements ShaderPrecompileBackend {
  int calls = 0;

  @override
  Future<ShaderPrecompileResult> compile(ShaderPrecompileRequest request) async {
    calls++;
    return const ShaderPrecompileResult(
      success: false,
      cacheWarmed: false,
      elapsed: Duration.zero,
    );
  }
}

class _LogFakePlatformPlayer extends FakePlatformPlayer {
  void emitLog({
    String prefix = 'test',
    required String level,
    required String text,
  }) {
    if (!logController.isClosed) {
      logController.add(PlayerLog(prefix: prefix, level: level, text: text));
    }
  }
}

class _ThrowingPlayFakePlatformPlayer extends FakePlatformPlayer {
  bool get hasPositionListener => positionController.hasListener;

  @override
  Future<void> play() async {
    throw StateError('play failed');
  }
}

class _BufferingOnSeekFakePlatformPlayer extends FakePlatformPlayer {
  @override
  Future<void> seek(Duration duration) async {
    await super.seek(duration);
    state = state.copyWith(buffering: true);
    if (!bufferingController.isClosed) {
      bufferingController.add(true);
    }
  }
}
