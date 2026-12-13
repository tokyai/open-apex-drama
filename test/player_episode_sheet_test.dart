import 'package:apexduanju/app_state/playback_prefs.dart';
import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/models/drama.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/models/series_detail.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 播放页选集面板的打开时序：刚进播放页连点选集只能开出一层。
///
/// 面板要的季列表在缓存未命中时要等一次详情请求，播放页刚启动时分集也还没
/// 回来；这两段等待里用户会连点，回归点就是「不能叠出多层弹窗」。
///
/// 这里不注入播放器（测试环境没有 media_kit 原生库，播放页降级为纯 UI），
/// 横屏布局下选集按钮照常可用，正好覆盖「进了播放页分集还没到」的场景。
void main() {
  final Drama drama = mockHero;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    episodesPerPageNotifier.value = kDefaultEpisodesPerPage;
  });

  /// 横屏：非 compact 布局，纯 UI 环境下仍有 tooltip 为「选集」的入口按钮。
  Future<void> pumpPlayer(
    WidgetTester tester, {
    int episodeNumber = 1,
    MockPlaybackRepository? repository,
    SeriesDetailData? detail,
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          if (detail != null)
            seriesDetailProvider(drama.id).overrideWith((ref) async => detail),
          playbackRepositoryProvider.overrideWithValue(
            repository ?? MockPlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          home: PlayerScreen(drama: drama, episodeNumber: episodeNumber),
        ),
      ),
    );
    // 只出一帧：首集分集与详情都还在路上，正是报障现场。
    await tester.pump();
  }

  testWidgets('打开选集定位到第 62 集，换栏不播放，点击可播集才关面板', (WidgetTester tester) async {
    await pumpPlayer(tester, episodeNumber: 62, repository: _LongDramaPlayback());
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    expect(find.text('61-65'), findsOneWidget);
    expect(find.text('62'), findsOneWidget);
    expect(find.text('60'), findsNothing);

    await tester.tap(find.text('31-60'));
    await tester.pumpAndSettle();
    expect(find.text('31'), findsOneWidget);
    expect(find.text('60'), findsOneWidget);
    expect(find.text('61'), findsNothing);
    await tester.tap(find.text('31'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    await tester.tap(find.text('32'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    expect(find.text('32'), findsOneWidget);
    expect(find.text('62'), findsNothing);
  });

  testWidgets('播放器按自定义栏宽显示，最后一栏只有一集也能定位', (WidgetTester tester) async {
    episodesPerPageNotifier.value = 8;
    await pumpPlayer(tester, episodeNumber: 65, repository: _LongDramaPlayback());
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    expect(find.text('第 65 集').hitTestable(), findsOneWidget);
    expect(find.text('65'), findsOneWidget);
    expect(find.text('64'), findsNothing);
    await tester.tap(find.text('57-64'));
    await tester.pumpAndSettle();
    expect(find.text('57'), findsOneWidget);
    expect(find.text('64'), findsOneWidget);
    expect(find.text('65'), findsNothing);
  });

  testWidgets('切换季时重置手选区间，回到播放季时定位当前集', (WidgetTester tester) async {
    final SeriesDetailData detail = SeriesDetailData(
      drama: drama,
      isMultiSeason: true,
      seasons: <SeasonInfo>[
        SeasonInfo(seriesId: drama.id, title: '第一季', index: 1, episodeCount: 65),
        const SeasonInfo(seriesId: 'second', title: '第二季', index: 2, episodeCount: 65),
        const SeasonInfo(seriesId: 'empty', title: '第三季', index: 3, episodeCount: 0),
      ],
    );
    await pumpPlayer(
      tester,
      episodeNumber: 62,
      repository: _LongDramaPlayback(),
      detail: detail,
    );
    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(800, 360);
    await tester.pumpAndSettle();
    expect(find.text('62').hitTestable(), findsOneWidget);
    await tester.tap(find.text('31-60'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第2季'));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(find.text('1').hitTestable(), findsOneWidget);
    expect(find.text('31'), findsNothing);

    // 第一季加载途中再切到未开播季，旧请求不能把空季覆盖。
    await tester.tap(find.text('第1季'));
    await tester.pump();
    await tester.tap(find.text('第3季'));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(find.text('该季暂未开播，敬请期待'), findsOneWidget);
    expect(find.text('61-65'), findsNothing);
    await tester.tap(find.text('第1季'));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(find.text('62').hitTestable(), findsOneWidget);
  });

  testWidgets('面板打开后重复点入口不会叠出第二层', (WidgetTester tester) async {
    await pumpPlayer(tester);

    await tester.tap(find.byTooltip('选集'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);

    // 连点不会把面板叠起来：第二次点击落在遮罩上（关闭），入口也不会被穿透。
    await tester.tap(find.byTooltip('选集'), warnIfMissed: false);
    await tester.pump();
    expect(find.byType(BottomSheet), findsOneWidget);
  });

  testWidgets('点击后面板立即打开，分集到了再补上', (WidgetTester tester) async {
    await pumpPlayer(tester);

    await tester.tap(find.byTooltip('选集'));
    await tester.pump();

    // 不等任何请求：面板已经可见，先给出加载提示。
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('正在加载分集…'), findsOneWidget);

    // 分集回来后同一个面板里补上，不需要关掉重开。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('正在加载分集…'), findsNothing);
    expect(find.byType(GridView), findsOneWidget);
  });
}

/// 让分集晚于面板到达，并在第二栏首集模拟不可播放的状态。
class _LongDramaPlayback extends MockPlaybackRepository {
  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return <EpisodeInfo>[
      for (int number = 1; number <= 65; number++)
        EpisodeInfo(
          id: '$seriesId-$number',
          seriesId: seriesId,
          number: number,
          title: '第$number集',
          playable: number != 31,
        ),
    ];
  }
}
