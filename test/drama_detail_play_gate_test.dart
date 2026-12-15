import 'dart:async';

import 'package:apexduanju/data/remote/openhongguo_service.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/data/repository/repositories.dart';
import 'package:apexduanju/models/drama.dart';
import 'package:apexduanju/models/playback.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/drama_detail_screen.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 刚进详情页、分集还没回来时点「立即播放」的行为。
///
/// 这种时刻列表卡片上的集数可能还是 0，直接进播放页会被「未开播」兜底
/// 拦住，弹出与事实不符的提示。详情页改为先等分集（播放前的懒加载）：
/// 等待期间按钮禁用，失败或确实为空才给提示。
void main() {
  // 列表卡片还没拿到集数时就是这样：episodes 为 0。
  const Drama pendingDrama = Drama(
    id: 'pending-drama',
    title: '待加载短剧',
    kind: '短剧',
    category: '都市',
    tags: <String>['都市'],
    episodes: 0,
    rating: 0,
    viewers: '',
    description: '详情与分集都还在路上。',
    coverColors: <Color>[
      Color(0xFF2B1E3A),
      Color(0xFF4B3560),
      Color(0xFF7A5C8F),
    ],
    episodeTitles: <String>[],
  );

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> pumpDetail(
    WidgetTester tester, {
    required PlaybackRepository playback,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(playback),
        ],
        child: MaterialApp(
          theme: AppTheme.dark,
          home: const DramaDetailScreen(drama: pendingDrama),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('分集没回来时点播放会先等待，不误报未开播', (WidgetTester tester) async {
    final Completer<List<EpisodeInfo>> pending =
        Completer<List<EpisodeInfo>>();
    await pumpDetail(
      tester,
      playback: _PendingPlaybackRepository(pending.future),
    );
    // 详情聚合（mock 300ms）落地后，分集仍在等。
    await tester.pump(const Duration(milliseconds: 350));

    await tester.tap(find.text('立即播放'));
    await tester.pump();

    expect(find.text('正在准备播放…'), findsOneWidget);
    expect(find.text('该剧暂未开播，敬请期待'), findsNothing);

    // 确实没有分集：提示未开播，且没有进播放页。
    pending.complete(const <EpisodeInfo>[]);
    await tester.pumpAndSettle();
    expect(find.text('该剧暂未开播，敬请期待'), findsOneWidget);
    expect(find.byType(PlayerScreen), findsNothing);
  });

  testWidgets('分集加载失败时给出错误提示并留在详情页', (WidgetTester tester) async {
    await pumpDetail(tester, playback: _FailingPlaybackRepository());
    await tester.pump(const Duration(milliseconds: 350));

    await tester.tap(find.text('立即播放'));
    await tester.pump();
    // 分集 provider 会短暂重试两次，之后才把错误交给播放入口。
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();

    expect(find.text('内容暂时获取失败，请稍后重试'), findsOneWidget);
    expect(find.byType(PlayerScreen), findsNothing);
    // 失败后按钮恢复可点，不卡在「准备中」。
    expect(find.text('立即播放'), findsOneWidget);
  });
}

/// 分集请求一直不返回：模拟刚进详情页时的窗口。
class _PendingPlaybackRepository extends MockPlaybackRepository {
  _PendingPlaybackRepository(this.future);

  final Future<List<EpisodeInfo>> future;

  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) => future;
}

/// 分集请求直接失败：验证错误文案与按钮恢复。
class _FailingPlaybackRepository extends MockPlaybackRepository {
  @override
  Future<List<EpisodeInfo>> episodes(String seriesId) async {
    throw const ApiException(
      code: 'ANONYMOUS_LIMITED',
      message: 'empty result',
      retryable: true,
    );
  }
}
