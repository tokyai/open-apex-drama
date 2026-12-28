import 'package:apexduanju/app_state/playback_prefs.dart';
import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_clock.dart';
import 'support/fake_platform_player.dart';

/// 锁定态被暂停事件唤出控制层回归：
///
/// 切后台回来 / 季末暂停时，播放器发 playing(false)，播放页按「用户暂停」
/// 把控制层唤出且不自动隐藏。锁定时控制层必须保持收起，只留解锁角标；
/// 否则用户点画面没反应（锁定态手势被禁），只能解锁、播放、再锁一遍。
void main() {
  late List<FakePlatformPlayer> created;
  late FakeClock clock;

  setUp(() {
    created = <FakePlatformPlayer>[];
    clock = FakeClock();
    portraitControlsModeNotifier.value = kDefaultPortraitControlsMode;
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  PlayerEnvironment environment() => PlayerEnvironment(
        now: clock.now,
        platformPlayerFactory: () {
          final FakePlatformPlayer player = FakePlatformPlayer();
          created.add(player);
          return player;
        },
      );

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();
  }

  double controlsOpacity(WidgetTester tester) {
    return tester
        .widget<AnimatedOpacity>(find.byKey(const Key('player-controls')))
        .opacity;
  }

  Future<void> pumpPortraitPlayer(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(MockPlaybackRepository()),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          home: PlayerScreen(drama: mockHero, environment: environment()),
        ),
      ),
    );
    await settle(tester);
  }

  testWidgets('锁定时被暂停（后台回来）不唤出控制层', (WidgetTester tester) async {
    await pumpPortraitPlayer(tester);
    final FakePlatformPlayer player = created.single;

    // 唤出控制层（开播后会自动隐藏），点锁定入口上锁。
    // 默认竖屏档单击是显隐切换：开播时显隐不确定，点到可见为止。
    for (int i = 0; i < 3 && controlsOpacity(tester) == 0; i++) {
      await tester.tapAt(const Offset(195, 422));
      await tester.pump(const Duration(milliseconds: 400));
    }
    expect(controlsOpacity(tester), 1);
    await tester.tap(find.byTooltip('锁定控制层'));
    await tester.pump();
    expect(find.byTooltip('解除锁定'), findsOneWidget);
    expect(controlsOpacity(tester), 0, reason: '锁定后控制层应收起');

    // 播放器暂停（切后台回来 / 季末停住同一条 playing(false) 路径）。
    await player.pause();
    await tester.pump(const Duration(milliseconds: 500));

    expect(controlsOpacity(tester), 0, reason: '锁定态暂停不应唤出控制层');
    expect(find.byTooltip('解除锁定'), findsOneWidget, reason: '锁定态应保持');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}
