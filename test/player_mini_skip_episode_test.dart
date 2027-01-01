import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_clock.dart';
import 'support/fake_platform_player.dart';

/// 小窗左右两侧「上一集 / 下一集」按钮回归测试：
/// - 按钮在控制层内显示，且不与返回键、居中播放键、进度条重叠；
/// - 点击切换对应集数，首末集边界不越界；
/// - 小尺寸（208×156）小窗下按钮仍可点，且不挡空白处拖动窗口。
void main() {
  const MethodChannel miniChannel = MethodChannel('apexduanju/mini_player');
  late List<FakePlatformPlayer> created;
  late List<MethodCall> miniCalls;

  setUp(() {
    created = <FakePlatformPlayer>[];
    miniCalls = <MethodCall>[];
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  int openCount() => created.fold<int>(
    0,
    (int sum, FakePlatformPlayer p) =>
        sum + p.calls.where((String c) => c.startsWith('open:')).length,
  );

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();
  }

  Future<void> pumpMiniPlayer(
    WidgetTester tester, {
    int episodeNumber = 5,
    Size miniSize = const Size(384, 216),
  }) async {
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(miniChannel, (MethodCall call) async {
      miniCalls.add(call);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(miniChannel, null));

    tester.view.physicalSize = const Size(800, 600);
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
            episodeNumber: episodeNumber,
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
    created.last.emitVideoSize(1280, 720);
    await tester.pump();

    // 鼠标移入主窗口画面先唤出控制栏，再点小窗入口。
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: const Offset(400, 300));
    await mouse.moveTo(const Offset(404, 304));
    await tester.pump();

    await tester.tap(find.byTooltip('打开小窗'));
    await tester.pump();
    tester.view.physicalSize = miniSize;
    await tester.pump();

    // 鼠标移入小窗内部唤出控制层（停在右侧偏上空白处，避开左右侧与居中按钮）。
    await mouse.moveTo(Offset(miniSize.width - 20, 100));
    await tester.pump();
    expect(find.byTooltip('返回播放窗口').hitTestable(), findsOneWidget);
  }

  Future<void> finishPendingTimers(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
  }

  testWidgets('小窗左右侧按钮切上一集/下一集且不与其他控件重叠', (WidgetTester tester) async {
    await pumpMiniPlayer(tester);

    final Finder prev = find.byTooltip('上一集');
    final Finder next = find.byTooltip('下一集');
    expect(prev.hitTestable(), findsOneWidget);
    expect(next.hitTestable(), findsOneWidget);

    final Rect prevRect = tester.getRect(prev);
    final Rect nextRect = tester.getRect(next);
    final Rect exitRect = tester.getRect(find.byTooltip('返回播放窗口'));
    final Rect sliderRect = tester.getRect(find.byType(Slider));
    final Finder pauseButton = find.byTooltip('暂停').hitTestable();
    final Finder centerPlay = pauseButton.evaluate().isNotEmpty
        ? pauseButton
        : find.byTooltip('播放').hitTestable();
    final Rect centerRect = tester.getRect(centerPlay);
    expect(prevRect.overlaps(exitRect), isFalse);
    expect(nextRect.overlaps(exitRect), isFalse);
    expect(prevRect.overlaps(nextRect), isFalse);
    expect(prevRect.overlaps(centerRect), isFalse);
    expect(nextRect.overlaps(centerRect), isFalse);
    expect(prevRect.overlaps(sliderRect), isFalse);
    expect(nextRect.overlaps(sliderRect), isFalse);

    final int beforeNext = openCount();
    await tester.tap(next);
    await settle(tester);
    expect(openCount(), greaterThan(beforeNext), reason: '点小窗下一集应触发切集开流');
    expect(find.byTooltip('返回播放窗口'), findsOneWidget);
    expect(prev.hitTestable(), findsOneWidget);

    final int beforePrev = openCount();
    await tester.tap(prev.hitTestable());
    await settle(tester);
    expect(openCount(), greaterThan(beforePrev), reason: '点小窗上一集应触发切集开流');

    await finishPendingTimers(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('第 1 集点小窗上一集不越界开流', (WidgetTester tester) async {
    await pumpMiniPlayer(tester, episodeNumber: 1);
    expect(find.byTooltip('上一集').hitTestable(), findsOneWidget);

    final int before = openCount();
    await tester.tap(find.byTooltip('上一集'));
    await settle(tester);
    expect(openCount(), before, reason: '第 1 集点上一集不应切集');
    expect(find.byTooltip('上一集').hitTestable(), findsOneWidget);

    await finishPendingTimers(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('最后一集点小窗下一集不越界开流', (WidgetTester tester) async {
    // 与 MockPlaybackRepository.episodes() 的集数口径一致（拉取分集后 _episodeCount 以它为准）。
    final int lastEpisode = mockHero.episodeTitles.isEmpty
        ? 6
        : mockHero.episodeTitles.length;
    await pumpMiniPlayer(tester, episodeNumber: lastEpisode);
    expect(find.byTooltip('下一集').hitTestable(), findsOneWidget);

    final int before = openCount();
    await tester.tap(find.byTooltip('下一集'));
    await settle(tester);
    expect(openCount(), before, reason: '最后一集点下一集不应切集');

    await finishPendingTimers(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('小尺寸小窗（208x156）切集按钮可点且不挡空白处拖动', (WidgetTester tester) async {
    const Size miniSize = Size(208, 156);
    await pumpMiniPlayer(tester, miniSize: miniSize);

    final Finder prev = find.byTooltip('上一集').hitTestable();
    final Finder next = find.byTooltip('下一集').hitTestable();
    expect(prev, findsOneWidget);
    expect(next, findsOneWidget);
    expect(
      tester.getRect(prev).overlaps(
        tester.getRect(find.byTooltip('返回播放窗口')),
      ),
      isFalse,
    );
    expect(
      tester.getRect(next).overlaps(tester.getRect(find.byType(Slider))),
      isFalse,
    );

    final int before = openCount();
    await tester.tap(next);
    await settle(tester);
    expect(openCount(), greaterThan(before));

    // 顶部左侧空白处拖动仍走原生窗口拖动，不被切集按钮吞掉。
    await tester.dragFrom(const Offset(14, 20), const Offset(30, 10));
    await tester.pump();
    expect(miniCalls.any((MethodCall c) => c.method == 'drag'), isTrue);

    await finishPendingTimers(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  Future<void> expectNarrowMiniLayoutValid(
    WidgetTester tester,
    Size miniSize,
  ) async {
    await pumpMiniPlayer(tester, miniSize: miniSize);

    final Finder prev = find.byTooltip('上一集').hitTestable();
    final Finder next = find.byTooltip('下一集').hitTestable();
    final Finder back10 = find.byTooltip('后退 10 秒').hitTestable();
    final Finder fwd10 = find.byTooltip('前进 10 秒').hitTestable();
    final Finder exit = find.byTooltip('返回播放窗口').hitTestable();
    final Finder pauseButton = find.byTooltip('暂停').hitTestable();
    final Finder playControl = pauseButton.evaluate().isNotEmpty
        ? pauseButton
        : find.byTooltip('播放').hitTestable();
    final Finder slider = find.byType(Slider);

    expect(prev, findsOneWidget);
    expect(next, findsOneWidget);
    expect(back10, findsOneWidget);
    expect(fwd10, findsOneWidget);
    expect(playControl, findsOneWidget);

    final List<(String, Rect)> rects = <(String, Rect)>[
      ('上一集', tester.getRect(prev)),
      ('下一集', tester.getRect(next)),
      ('后退 10 秒', tester.getRect(back10)),
      ('前进 10 秒', tester.getRect(fwd10)),
      ('播放/暂停', tester.getRect(playControl)),
      ('返回播放窗口', tester.getRect(exit)),
      ('进度条', tester.getRect(slider)),
    ];
    for (int i = 0; i < rects.length; i++) {
      for (int j = i + 1; j < rects.length; j++) {
        expect(
          rects[i].$2.overlaps(rects[j].$2),
          isFalse,
          reason:
              '$miniSize 下 ${rects[i].$1}(${rects[i].$2}) 不应与 ${rects[j].$1}(${rects[j].$2}) 重叠',
        );
      }
    }

    final int before = openCount();
    await tester.tap(next);
    await settle(tester);
    expect(openCount(), greaterThan(before));

    await tester.dragFrom(const Offset(14, 20), const Offset(30, 10));
    await tester.pump();
    expect(miniCalls.any((MethodCall c) => c.method == 'drag'), isTrue);

    await finishPendingTimers(tester);
  }

  testWidgets('原生最小宽度竖屏小窗（180x320）切集键不与步进键重叠', (WidgetTester tester) async {
    await expectNarrowMiniLayoutValid(tester, const Size(180, 320));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('原生最小宽度方形小窗（180x180）切集键不与步进键重叠', (WidgetTester tester) async {
    await expectNarrowMiniLayoutValid(tester, const Size(180, 180));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
