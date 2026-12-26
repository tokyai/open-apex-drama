import 'package:apexduanju/app_state/boss_key_prefs.dart';
import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/models/drama.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_platform_player.dart';

/// 老板键（issue #159）：Ctrl+Alt+B 第一次按 → 自动暂停（偏好开时）；
/// 第二次按 → 续播。窗口显隐走原生/window_manager 通道，widget 测试
/// 无插件实现只落日志，不影响暂停/续播断言。
void main() {
  final Drama drama = mockFeatured.first;
  late List<FakePlatformPlayer> created;

  setUp(() {
    created = <FakePlatformPlayer>[];
    SharedPreferences.setMockInitialValues(<String, Object>{});
    bossKeyEnabledNotifier.value = true;
    bossAutoStopNotifier.value = true;
    bossKeyComboNotifier.value = BossKeyCombo.defaultCombo;
    // 无 mock 的平台通道在 widget 测试里一直挂起（window_manager 老板键
    // 隐藏/恢复、boss_key 注册/注销都会等它）；给两个通道装空实现，
    // register 回 false 表示原生全局热键不可用、走应用内路径。
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (MethodCall call) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('apexduanju/boss_key'),
      (MethodCall call) async => call.method == 'register' ? false : null,
    );
  });

  tearDown(() {
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('apexduanju/boss_key'),
      null,
    );
  });

  tearDown(() {
    bossKeyEnabledNotifier.value = true;
    bossAutoStopNotifier.value = true;
    bossKeyComboNotifier.value = BossKeyCombo.defaultCombo;
  });

  Future<void> runDesktop(
    WidgetTester tester,
    Future<void> Function() body,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  Future<void> pumpDesktopPlayer(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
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
          home: PlayerScreen(
            drama: drama,
            environment: PlayerEnvironment(
              platformPlayerFactory: () {
                final FakePlatformPlayer player = FakePlatformPlayer();
                created.add(player);
                return player;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
  }

  Future<void> pressBossKey(
    WidgetTester tester, [
    LogicalKeyboardKey key = LogicalKeyboardKey.keyB,
  ]) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyDownEvent(key);
    await tester.sendKeyUpEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump(const Duration(milliseconds: 100));
    // boot 时 _prefetchNext 的 Mock resolve 有 400ms 假定时器，不泵完
    // 测试结束会报 pending timer（与老板键无关）。
    await tester.pump(const Duration(milliseconds: 600));
  }

  testWidgets('老板键闭环：首次按暂停、再次按续播', (WidgetTester tester) async {
    await runDesktop(tester, () async {
      await pumpDesktopPlayer(tester);
      final FakePlatformPlayer player = created.last;
      expect(player.state.playing, isTrue);
      final int before = player.calls.length;

      await pressBossKey(tester);
      expect(player.calls.sublist(before), contains('pause'));
      expect(player.state.playing, isFalse);

      await pressBossKey(tester);
      expect(player.calls.sublist(before), contains('play'));
      expect(player.state.playing, isTrue);
    });
  });

  testWidgets('自定义组合生效且默认组合不再触发（组合键不写死）', (
    WidgetTester tester,
  ) async {
    await runDesktop(tester, () async {
      bossKeyComboNotifier.value = const BossKeyCombo(
        key: LogicalKeyboardKey.keyK,
        control: true,
        alt: true,
      );
      await pumpDesktopPlayer(tester);
      final FakePlatformPlayer player = created.last;
      final int before = player.calls.length;

      // 默认的 Ctrl+Alt+B 已经不是老板键。
      await pressBossKey(tester, LogicalKeyboardKey.keyB);
      expect(player.calls.sublist(before), isNot(contains('pause')));

      await pressBossKey(tester, LogicalKeyboardKey.keyK);
      expect(player.calls.sublist(before), contains('pause'));
      expect(player.state.playing, isFalse);

      await pressBossKey(tester, LogicalKeyboardKey.keyK);
      expect(player.calls.sublist(before), contains('play'));
      expect(player.state.playing, isTrue);
    });
  });

  testWidgets('自动暂停关闭时老板键不碰播放状态', (WidgetTester tester) async {
    await runDesktop(tester, () async {
      bossAutoStopNotifier.value = false;
      await pumpDesktopPlayer(tester);
      final FakePlatformPlayer player = created.last;
      final int before = player.calls.length;

      await pressBossKey(tester);
      await pressBossKey(tester);

      expect(player.calls.sublist(before), isNot(contains('pause')));
      expect(player.calls.sublist(before), isNot(contains('play')));
      expect(player.state.playing, isTrue);
    });
  });

  testWidgets('老板键总开关关闭时组合键无反应', (WidgetTester tester) async {
    await runDesktop(tester, () async {
      bossKeyEnabledNotifier.value = false;
      await pumpDesktopPlayer(tester);
      final FakePlatformPlayer player = created.last;
      final int before = player.calls.length;

      await pressBossKey(tester);

      expect(player.calls.sublist(before), isNot(contains('pause')));
      expect(player.state.playing, isTrue);
    });
  });
}
