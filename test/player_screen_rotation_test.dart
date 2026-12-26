import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/models/drama.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/player/screen_rotation.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_platform_player.dart';

/// 播放页桌面「旋转画面」：状态机循环、App 根部 RotatedBox 与
/// MediaQuery 转置、平台收口与退页还原。
///
/// 旋转包在 MaterialApp.builder（镜像 ApexApp 的结构），因为选集 /
/// 倍速等弹层走根导航器，只在播放页内部转会漏掉弹层。
void main() {
  final Drama drama = mockFeatured.first;
  late List<FakePlatformPlayer> created;
  // SystemChannels.platform 的调用记录：守「安卓全屏只下发 portraitUp」
  // 这条核心行为，回归成 landscape 测试也会红。
  final List<MethodCall> platformCalls = <MethodCall>[];
  // 每个测试最多 addPointer 一次的鼠标指针，revealControls 反复复用。
  TestGesture? mousePointer;
  bool pointerAdded = false;

  setUp(() {
    created = <FakePlatformPlayer>[];
    platformCalls.clear();
    mousePointer = null;
    pointerAdded = false;
    SharedPreferences.setMockInitialValues(<String, Object>{});
    screenRotationTurns.value = 0;
  });

  tearDown(() {
    screenRotationTurns.value = 0;
  });

  /// 桌面 / 平台覆盖的用例执行器：widget 测试默认 Android，显式覆盖
  /// 并保证用例结束前复位（foundation 的 invariant 检查先于 tearDown）。
  Future<void> runOnPlatform(
    WidgetTester tester,
    TargetPlatform platform,
    Future<void> Function() body,
  ) async {
    debugDefaultTargetPlatformOverride = platform;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  Future<void> pumpPlayer(
    WidgetTester tester, {
    Size physicalSize = const Size(1280, 720),
    double devicePixelRatio = 1,
  }) async {
    // 窗口全屏链路要能走完：没有 mock 时 setTitleBarStyle 的 Future
    // 永不完成，_windowBusy 卡死，旋转与全屏全部失效。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('window_manager'),
          (MethodCall call) async => true,
        );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
    });
    // _restorePortraitBeforePop 会 await setEnabledSystemUIMode；
    // 测试环境没人应答该通道时 Future 永不完成，退页回调卡死。
    // 必须用 SystemChannels.platform（JSON 编解码），自建同名通道编解码不符。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (
          MethodCall call,
        ) async {
          platformCalls.add(call);
          return null;
        });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });
    tester.view.physicalSize = physicalSize;
    tester.view.devicePixelRatio = devicePixelRatio;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            MockPlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          // 镜像 ApexApp.builder：旋转 scope 包住整个导航器，rotateInsets
          // 与生产装配一致（仅安卓真），桌面用例在平台覆盖下自然为假。
          builder: (BuildContext context, Widget? child) => ScreenRotationScope(
            rotateInsets:
                !kIsWeb && defaultTargetPlatform == TargetPlatform.android,
            child: child ?? const SizedBox.shrink(),
          ),
          // 播放页要从壳页 push 进来：maybePop 对首条路由不生效，
          // home 直放 PlayerScreen 会让「返回」按钮点不动。
          home: Scaffold(
            body: Center(
              child: Builder(
                builder: (BuildContext context) => TextButton(
                  key: const Key('open-player'),
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (BuildContext context) => PlayerScreen(
                          drama: drama,
                          environment: PlayerEnvironment(
                            platformPlayerFactory: () {
                              final FakePlatformPlayer player =
                                  FakePlatformPlayer();
                              created.add(player);
                              return player;
                            },
                          ),
                        ),
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-player')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
  }

  /// 用鼠标悬停唤出控制层（桌面控制层由鼠标移动唤出）。
  ///
  /// 必须用 createGesture + addPointer：startGesture 会发 down 事件，
  /// 按住状态的 move 不产生 hover 事件，MouseRegion.onHover 不触发。
  /// 只 pump 一帧让 setState 生效就返回：pumpAndSettle 会把假时钟推进
  /// 过桌面 3 秒的自动隐藏计时器，控制层又被收回去，点按就落空了。
  Future<void> revealControls(WidgetTester tester) async {
    final Offset center = tester.getCenter(find.byType(PlayerScreen));
    final TestGesture gesture = mousePointer ??=
        await tester.createGesture(kind: PointerDeviceKind.mouse);
    if (!pointerAdded) {
      await gesture.addPointer(location: center);
      pointerAdded = true;
    }
    await gesture.moveTo(center + const Offset(2, 2));
    await tester.pump();
    addTearDown(gesture.removePointer);
  }

  /// 旋转按钮按图标定位：IconButton 的 Tooltip 会生成独立的 RawTooltip
  /// 节点，find.byTooltip 命中的盒子不是按钮本体，tap 会落空。
  Finder rotateButtonFinder() => find.byIcon(Icons.screen_rotation_alt_rounded);

  /// mark 之后下发的方向请求参数串（DeviceOrientation 索引：
  /// 按枚举名断言，如 [DeviceOrientation.portraitUp]）。
  List<String> orientationArgsSince(int mark) => platformCalls
      .skip(mark)
      .where((MethodCall c) => c.method == 'SystemChrome.setPreferredOrientations')
      .map((MethodCall c) => '${c.arguments}')
      .toList();

  /// 收尾：分轮推进假时钟，让播放页遗留的自动隐藏 / 预取计时器走完，
  /// 避免 "Timer is still pending" 的 invariant 失败。
  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('桌面循环：0 → 顺时针 → 逆时针 → 还原，MediaQuery 转置', (
    WidgetTester tester,
  ) {
    return runOnPlatform(tester, TargetPlatform.windows, () async {
      await pumpPlayer(tester);
      await revealControls(tester);

      expect(find.byType(RotatedBox), findsNothing);

      await tester.tap(rotateButtonFinder());
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 1);
      final RotatedBox cw = tester.widget(find.byType(RotatedBox));
      expect(cw.quarterTurns, 1);
      // 虚拟屏幕按转置取值：1280×720 的窗口在旋转子树里是 720×1280。
      expect(
        tester
            .widgetList<MediaQuery>(find.byType(MediaQuery))
            .any((MediaQuery m) => m.data.size == const Size(720, 1280)),
        isTrue,
      );

      await revealControls(tester);
      await tester.tap(rotateButtonFinder());
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 3);
      expect(
        tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns,
        3,
      );

      await revealControls(tester);
      await tester.tap(rotateButtonFinder());
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 0);
      expect(find.byType(RotatedBox), findsNothing);
      await settle(tester);
    });
  });

  testWidgets('移动端不出现旋转入口', (WidgetTester tester) {
    return runOnPlatform(tester, TargetPlatform.android, () async {
      await pumpPlayer(tester);
      expect(screenRotationTurns.value, 0);
      expect(rotateButtonFinder(), findsNothing);
      // 停播后不再续排 stall / 自动隐藏计时器，settle 才能把遗留计时器
      // 全部走完（否则 invariant 报 Timer is still pending）。预加载会
      // 建第二个播放器，用 last 不用 single。
      await settle(tester);
      await created.last.pause();
      await tester.pump();
      await settle(tester);
    });
  });

  testWidgets('退页还原：旋转态 pop 后全局状态归零', (WidgetTester tester) {
    return runOnPlatform(tester, TargetPlatform.windows, () async {
      await pumpPlayer(tester);
      await revealControls(tester);

      await tester.tap(rotateButtonFinder());
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 1);

      await revealControls(tester);
      await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 0);
      expect(find.byType(RotatedBox), findsNothing);
      await settle(tester);
    });
  });

  /// 安卓手机伪全屏（issue #160）：点全屏不再请求系统横屏，
  /// 改整树旋转 90°；再点退出全屏时旋转复位。
  testWidgets('安卓手机点全屏：整树旋转进场，再点退出全屏复位', (WidgetTester tester) {
    return runOnPlatform(tester, TargetPlatform.android, () async {
      await pumpPlayer(
        tester,
        physicalSize: const Size(390, 844),
        devicePixelRatio: 1,
      );
      created.last.emitVideoSize(1280, 720);
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 0);

      final int enterMark = platformCalls.length;
      await tester.tap(find.byKey(const Key('portrait-fullscreen-hint')));
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 1, reason: '应改走整树旋转而非系统横屏');
      expect(find.byType(RotatedBox), findsWidgets);
      // 核心守门：进入只下发 portraitUp，绝不下发 landscape，
      // 否则窗口 resize 冻帧（#160）会从这条通道回归。
      expect(orientationArgsSince(enterMark), ['[DeviceOrientation.portraitUp]']);

      final int exitMark = platformCalls.length;
      await tester.tap(find.byIcon(Icons.fullscreen_exit_rounded).first);
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 0, reason: '退出全屏必须复位旋转');
      expect(find.byType(RotatedBox), findsNothing);
      expect(orientationArgsSince(exitMark), ['[DeviceOrientation.portraitUp]']);

      await created.last.pause();
      await tester.pump();
      await settle(tester);
    });
  });

  /// 安卓手机伪全屏下按返回：先复位旋转再退页（退页转场不经历旋转帧）。
  testWidgets('安卓手机伪全屏返回：旋转复位后退页', (WidgetTester tester) {
    return runOnPlatform(tester, TargetPlatform.android, () async {
      await pumpPlayer(
        tester,
        physicalSize: const Size(390, 844),
        devicePixelRatio: 1,
      );
      created.last.emitVideoSize(1280, 720);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('portrait-fullscreen-hint')));
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 1);

      // 控制层可能已自动隐藏（回箭头在隐藏时不可点）：点画面唤出，
      // 只推进短时不让它再次收起。
      await tester.tap(find.byType(PlayerScreen));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byIcon(Icons.arrow_back_ios_new_rounded));
      // _restorePortraitBeforePop 的轮询/延时靠假时钟推进：
      // pumpAndSettle 在无待绘帧时会提前停住，走显式 pump 循环。
      for (int i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 0);
      expect(find.byType(PlayerScreen), findsNothing);
      expect(tester.takeException(), isNull);
      await settle(tester);
    });
  });

  /// 安卓手机物理横屏先行：窗口已是横屏时点全屏图标只认领全屏态，
  /// 不下发竖屏锁（会触发窗口转回竖屏的 resize，即 #160 的冻帧路径），
  /// 也不设整树旋转；再点一次才按原行为下发 portraitUp 回竖屏。
  testWidgets('安卓手机物理横屏先行：点全屏不下发竖屏锁、不设旋转', (WidgetTester tester) {
    return runOnPlatform(tester, TargetPlatform.android, () async {
      await pumpPlayer(
        tester,
        physicalSize: const Size(390, 844),
        devicePixelRatio: 1,
      );
      created.last.emitVideoSize(1280, 720);
      await tester.pumpAndSettle();

      // 物理转横：窗口尺寸变横屏，走宽布局，全屏图标呈退出态。
      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 0);

      final int enterMark = platformCalls.length;
      await tester.tap(find.byIcon(Icons.fullscreen_exit_rounded).first);
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 0, reason: '物理横屏已是横屏，不应再设整树旋转');
      expect(
        orientationArgsSince(enterMark),
        isEmpty,
        reason: '不应下发 portraitUp 让窗口转回竖屏（resize 冻帧）',
      );

      final int exitMark = platformCalls.length;
      await tester.tap(find.byIcon(Icons.fullscreen_exit_rounded).first);
      await tester.pumpAndSettle();
      expect(screenRotationTurns.value, 0);
      expect(
        orientationArgsSince(exitMark),
        ['[DeviceOrientation.portraitUp]'],
        reason: '退出全屏才下发 portraitUp 回竖屏',
      );

      await created.last.pause();
      await tester.pump();
      await settle(tester);
    });
  });
}
