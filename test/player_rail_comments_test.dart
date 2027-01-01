import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/multi_source/source.dart';
import 'package:apexduanju/multi_source/source_adapter.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/episode_comments_sheet.dart';
import 'package:apexduanju/widgets/player_action_rail.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_platform_player.dart';

/// 播放页操作栏里的「评论」入口（非 iPhone Duo）：手机竖屏紧跟弹幕开关，
/// 宽屏排在弹幕设置之后；点开是评论面板。Duo 各姿态见
/// duo_player_parity_test / duo_player_sheets_test。
void main() {
  // widget 测试里 defaultTargetPlatform 默认就是 android，无需覆盖。
  Future<void> pumpPlayer(
    WidgetTester tester,
    Size size, {
    _ExternalPlayback? external,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            external ?? MockPlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
          commentRepositoryProvider.overrideWithValue(MockCommentRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          home: PlayerScreen(
            drama: external?.detail.drama ?? mockFeatured.first,
            environment: PlayerEnvironment(
              now: DateTime.now,
              platformPlayerFactory: FakePlatformPlayer.new,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
  }

  /// 卸掉页面，让控制层自动隐藏等计时器走完。
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
  }

  /// 操作栏的条目：「文字 与上一项的间距」。
  List<String> rail(WidgetTester tester) => <String>[
    for (final PlayerRailItem item
        in tester.widget<PlayerActionRail>(find.byType(PlayerActionRail)).items)
      '${item.label} ${item.gapBefore.toInt()}',
  ];

  testWidgets('手机竖屏：弹幕 / 评论 / 设置 / 收藏，保持原薄雾胶囊不叠模糊层', (
    WidgetTester tester,
  ) async {
    await pumpPlayer(tester, const Size(400, 800));
    expect(rail(tester), <String>['弹幕开 0', '评论 10', '设置 10', '收藏 18']);
    expect(find.text('分享'), findsNothing);
    expect(
      find.ancestor(
        of: find.byType(PlayerActionRail),
        matching: find.byType(BackdropFilter),
      ),
      findsNothing,
    );
    await close(tester);
  });

  testWidgets('宽屏非 Duo：弹幕 / 弹幕设置 / 评论 / 收藏 收进柔焦薄雾卡片，去掉分享', (
    WidgetTester tester,
  ) async {
    await pumpPlayer(tester, const Size(1280, 720));
    expect(rail(tester), <String>[
      '弹幕开 0',
      '弹幕设置 15',
      '评论 15',
      '收藏 15',
    ]);
    expect(find.text('分享'), findsNothing);
    expect(
      find.ancestor(
        of: find.byType(PlayerActionRail),
        matching: find.byType(BackdropFilter),
      ),
      findsOneWidget,
    );
    await close(tester);
  });

  testWidgets('手机横屏全屏（宽屏非 Duo）同样去掉分享并套柔焦卡片', (
    WidgetTester tester,
  ) async {
    await pumpPlayer(tester, const Size(800, 400));
    expect(rail(tester), <String>[
      '弹幕开 0',
      '弹幕设置 15',
      '评论 15',
      '收藏 15',
    ]);
    expect(find.text('分享'), findsNothing);
    await close(tester);
  });

  testWidgets('扩展片源在手机竖屏和横屏都不显示红果评论入口', (tester) async {
    await pumpPlayer(
      tester,
      const Size(400, 800),
      external: _ExternalPlayback(),
    );
    expect(find.text('播放失败，请重试'), findsNothing);
    expect(rail(tester), <String>['弹幕开 0', '设置 10', '收藏 18']);
    expect(find.byTooltip('查看评论'), findsNothing);

    // 切到宽屏后会重新排列操作栏，仍需按当前片源过滤评论。
    tester.view.physicalSize = const Size(800, 400);
    await tester.pumpAndSettle();
    expect(rail(tester), <String>['弹幕开 0', '弹幕设置 15', '收藏 15']);
    expect(find.byTooltip('查看评论'), findsNothing);
    await close(tester);
  });

  testWidgets('点「评论」打开评论面板，连点不叠层', (WidgetTester tester) async {
    await pumpPlayer(tester, const Size(400, 800));
    final Finder entry = find.byTooltip('查看评论');
    await tester.tap(entry);
    await tester.tap(entry, warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.byType(EpisodeCommentsSheet), findsOneWidget);
    expect(find.text('本集评论'), findsOneWidget);

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(EpisodeCommentsSheet), findsNothing);
    await close(tester);
  });
}

// 使用扩展源的真实标识格式，避免普通 mock 目录查不到剧而只测到错误页。
class _ExternalPlayback extends MockPlaybackRepository {
  final SourceDetail detail = SourceDetail(
    sourceDrama(const SourceId(DramaSource.heguo, '42'), title: '测试短剧'),
    const <SourceEpisode>[SourceEpisode('first', '第1集')],
  );

  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) async => detail.episodes;
}
