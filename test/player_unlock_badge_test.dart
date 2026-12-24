import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_clock.dart';
import 'support/fake_platform_player.dart';

/// 锁定态解锁角标统一按「活动 + 超时」显隐：
/// 桌面端与移动端都在锁定后显示角标、超时自动隐藏，
/// 任意用户活动重新显示并重置计时，悬停停在角标上不冻结计时。
void main() {
  late List<FakePlatformPlayer> created;

  setUp(() {
    created = <FakePlatformPlayer>[];
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();
  }

  Future<void> pumpPlayer(WidgetTester tester, {required Size size}) async {
    tester.view.physicalSize = size;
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
            drama: mockHero,
            environment: PlayerEnvironment(
              now: FakeClock().now,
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
    await settle(tester);
  }

  Finder unlockBadge() => find.byTooltip('解除锁定');

  double controlsOpacity(WidgetTester tester) => tester
      .widget<AnimatedOpacity>(find.byKey(const Key('player-controls')))
      .opacity;

  testWidgets('桌面锁定后解锁角标按活动显示并 5 秒超时隐藏', (tester) async {
    await pumpPlayer(tester, size: const Size(1280, 720));
    await created.single.play();
    await tester.pump();
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(640, 360));
    addTearDown(mouse.removePointer);

    await tester.tap(find.byTooltip('锁定控制层'));
    await tester.pump();
    expect(unlockBadge(), findsOneWidget, reason: '锁定后先显示解锁角标');

    // 指针移到角标上并静止：不再像旧逻辑那样永久冻结隐藏计时。
    final Offset badgeCenter = tester.getCenter(unlockBadge());
    await mouse.moveTo(badgeCenter);
    await tester.pump();
    expect(unlockBadge(), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(unlockBadge(), findsOneWidget, reason: '5 秒超时前保持显示');
    await tester.pump(const Duration(seconds: 2));
    expect(unlockBadge(), findsNothing, reason: '指针停在角标上不动也应 5 秒超时隐藏');

    // 鼠标活动重新唤出并重置计时。
    await mouse.moveTo(const Offset(640, 360));
    await tester.pump();
    expect(unlockBadge(), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(unlockBadge(), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(unlockBadge(), findsNothing);

    // 点击画面活动也能唤出角标。
    await tester.tapAt(const Offset(640, 360));
    await tester.pump();
    expect(unlockBadge(), findsOneWidget);

    await tester.tap(unlockBadge());
    await tester.pump();
    expect(unlockBadge(), findsNothing);
    expect(controlsOpacity(tester), 1, reason: '桌面解锁后恢复控制栏');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('移动端横屏锁定角标按活动显示并 5 秒超时隐藏', (tester) async {
    await pumpPlayer(tester, size: const Size(800, 400));
    await created.single.play();
    await tester.pump();

    await tester.tap(find.byTooltip('锁定控制层'));
    await tester.pump();
    expect(unlockBadge(), findsOneWidget, reason: '锁定后先显示解锁角标');

    await tester.pump(const Duration(seconds: 4));
    expect(unlockBadge(), findsOneWidget, reason: '5 秒超时前保持显示');
    await tester.pump(const Duration(seconds: 2));
    expect(unlockBadge(), findsNothing, reason: '移动端与桌面端统一 5 秒后角标自动隐藏');

    // 点击画面活动重新唤出角标。
    await tester.tapAt(const Offset(400, 200));
    await tester.pump();
    expect(unlockBadge(), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(unlockBadge(), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(unlockBadge(), findsNothing);

    await tester.tapAt(const Offset(400, 200));
    await tester.pump();
    expect(unlockBadge(), findsOneWidget);
    await tester.tap(unlockBadge());
    await tester.pump();
    expect(unlockBadge(), findsNothing);
    expect(controlsOpacity(tester), 1, reason: '移动端解锁后反馈显示控制栏');
    await tester.pump(const Duration(seconds: 3));
    expect(controlsOpacity(tester), 0, reason: '播放中解锁后的控制栏按 2 秒超时自动隐藏');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('暂停锁定后解锁角标常显，恢复播放后恢复超时隐藏', (tester) async {
    await pumpPlayer(tester, size: const Size(1280, 720));
    await created.single.pause();
    await tester.pump();

    await tester.tap(find.byTooltip('锁定控制层'));
    await tester.pump();
    expect(unlockBadge(), findsOneWidget);

    await tester.pump(const Duration(seconds: 8));
    expect(unlockBadge(), findsOneWidget, reason: '暂停态解锁角标不自动隐藏');

    await created.single.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(unlockBadge(), findsOneWidget, reason: '恢复播放后 5 秒内保持显示');
    await tester.pump(const Duration(seconds: 2));
    expect(unlockBadge(), findsNothing, reason: '恢复播放后恢复 5 秒超时隐藏');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
