import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:apexduanju/app_state/category_prefs.dart';
import 'package:apexduanju/data/remote/openhongguo_service.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/data/repository/repositories.dart';
import 'package:apexduanju/models/catalog.dart';
import 'package:apexduanju/models/drama.dart';
import 'package:apexduanju/multi_source/source.dart';
import 'package:apexduanju/multi_source/source_http.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/category_screen.dart';
import 'package:apexduanju/source_core/remote_hongguo.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/soft_chip.dart';

/// 记录面板 scene 与筛选请求的假仓库：漫剧 scene 的主题 id 与 default 不同，
/// 复现 issue #111（用 default 面板的冒险 id 去筛漫剧 → 空结果）。
class _SceneCatalogRepository implements CatalogRepository {
  _SceneCatalogRepository({this.filterError});

  final ApiException? filterError;
  final List<String> panelGenres = <String>[];
  final List<Map<String, List<String>>> filters = <Map<String, List<String>>>[];

  @override
  Future<List<FilterGroupData>> filterPanel({String genre = ''}) async {
    panelGenres.add(genre);
    final bool comic = genre == 'comic_series';
    return <FilterGroupData>[
      const FilterGroupData(
        key: 'genre',
        name: '全部体裁',
        options: <(String, String)>[
          ('真人剧', 'short_play'),
          ('漫剧', 'comic_series'),
        ],
      ),
      FilterGroupData(
        key: 'category_dim_theme',
        name: '全部主题',
        options: comic
            ? const <(String, String)>[
                ('动作', 'cate_9281'),
                ('冒险', 'cate_6003'),
              ]
            : const <(String, String)>[('冒险', 'cate_9163')],
      ),
    ];
  }

  @override
  Future<DramaPage> filter({
    Map<String, List<String>>? selections,
    String cursor = '',
  }) async {
    final ApiException? error = filterError;
    if (error != null) {
      throw error;
    }
    filters.add(selections ?? const <String, List<String>>{});
    return const DramaPage(items: <Drama>[]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

Future<void> _pumpCategory(
  WidgetTester tester,
  CatalogRepository repository, {
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        catalogRepositoryProvider.overrideWithValue(repository),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        home: const Scaffold(body: CategoryScreen()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _chip(String label) => find.descendant(
  of: find.byType(SoftChip),
  matching: find.text(label),
);

void main() {
  setUp(() {
    // 体裁偏好是全局 notifier，用例之间必须复位，避免互相污染。
    SharedPreferences.setMockInitialValues(<String, Object>{});
    categoryGenreNotifier.value = '';
  });

  test('体裁偏好落盘并在启动时恢复', () async {
    await saveCategoryGenre('comic_series');
    expect(categoryGenreNotifier.value, 'comic_series');
    // 模拟重启：内存值清空后从 SharedPreferences 读回。
    categoryGenreNotifier.value = '';
    await loadCategoryPrefs();
    expect(categoryGenreNotifier.value, 'comic_series');
  });

  test('远程红果查询和失败回退均使用当前体裁', () async {
    final local = _SceneCatalogRepository();
    final requests = <Json>[];
    Future<Json> request(DramaSource source, String action, Json params) async {
      requests.add(params);
      if (params.isNotEmpty) throw const SourceFailure('远程不可用');
      return {'rows': []};
    }

    final core = RemoteHongguo(request: request);
    final catalog = RemoteCatalog(core, local, MockRankRepository());
    await catalog.filterPanel();
    final panel = await catalog.filterPanel(genre: 'comic_series');

    expect(requests, [{}, {'genre': 'comic_series'}]);
    expect(local.panelGenres, ['comic_series']);
    expect(panel.last.options, contains(('冒险', 'cate_6003')));
  });

  testWidgets('启动时恢复上次选的体裁（漫剧）', (WidgetTester tester) async {
    categoryGenreNotifier.value = 'comic_series';
    final _SceneCatalogRepository repo = _SceneCatalogRepository();
    await _pumpCategory(tester, repo);

    // 直接按 comic scene 拉面板与筛选结果，不需要用户再点一次。
    expect(repo.panelGenres, contains('comic_series'));
    expect(repo.filters.last, <String, List<String>>{
      'genre': <String>['comic_series'],
    });
  });

  testWidgets('切到漫剧时按 scene 重取面板并丢弃旧主题', (WidgetTester tester) async {
    final _SceneCatalogRepository repo = _SceneCatalogRepository();
    await _pumpCategory(tester, repo);

    // 展开全部筛选行，先选 default 面板里的「冒险」(cate_9163)。
    await tester.tap(find.text('展开全部筛选'));
    await tester.pumpAndSettle();
    await tester.tap(_chip('冒险'));
    await tester.pumpAndSettle();
    expect(repo.filters.last['category_dim_theme'], <String>['cate_9163']);

    // 切到漫剧：面板必须按 comic_series 重新拉，旧 scene 的主题要清掉。
    await tester.tap(_chip('漫剧'));
    await tester.pumpAndSettle();
    expect(repo.panelGenres, contains('comic_series'));
    expect(repo.filters.last, <String, List<String>>{
      'genre': <String>['comic_series'],
    });

    // 新面板的冒险 id 属于漫剧 scene，选中后随请求发出。
    await tester.tap(_chip('冒险'));
    await tester.pumpAndSettle();
    expect(repo.filters.last, <String, List<String>>{
      'genre': <String>['comic_series'],
      'category_dim_theme': <String>['cate_6003'],
    });

    // 组内单选：改选「动作」只替换主题，不会和「冒险」求并集。
    await tester.tap(_chip('动作'));
    await tester.pumpAndSettle();
    expect(repo.filters.last, <String, List<String>>{
      'genre': <String>['comic_series'],
      'category_dim_theme': <String>['cate_9281'],
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面端每组是下拉单选，切体裁后主题也是单选', (WidgetTester tester) async {
    final _SceneCatalogRepository repo = _SceneCatalogRepository();
    await _pumpCategory(tester, repo, size: const Size(1064, 681));

    // 桌面侧栏：每组一个下拉，不再平铺 chips。
    expect(find.byKey(const ValueKey<String>('filter-select-genre')),
        findsOneWidget);
    expect(find.byType(SoftChip), findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('filter-select-genre')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey<String>('filter-option-genre-comic_series')),
    );
    await tester.pumpAndSettle();
    expect(repo.panelGenres, contains('comic_series'));
    expect(repo.filters.last, <String, List<String>>{
      'genre': <String>['comic_series'],
    });
    // 体裁立即写入跨会话偏好。
    expect(categoryGenreNotifier.value, 'comic_series');

    // 主题下拉里选漫剧 scene 的冒险。
    await tester.tap(
      find.byKey(const ValueKey<String>('filter-select-category_dim_theme')),
    );
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey<String>(
            'filter-option-category_dim_theme-cate_6003')));
    await tester.pumpAndSettle();
    expect(repo.filters.last, <String, List<String>>{
      'genre': <String>['comic_series'],
      'category_dim_theme': <String>['cate_6003'],
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('筛选失败按错误码给文案，不一律怪网络', (WidgetTester tester) async {
    await _pumpCategory(
      tester,
      _SceneCatalogRepository(
        filterError: const ApiException(
          code: 'CONTENT_UNAVAILABLE',
          message: 'content unavailable',
          retryable: false,
        ),
      ),
    );
    expect(find.text('内容已下架或暂不可用'), findsOneWidget);
    expect(find.text('网络异常，请检查网络后重试'), findsNothing);
  });

  testWidgets('网络错误仍提示检查网络', (WidgetTester tester) async {
    await _pumpCategory(
      tester,
      _SceneCatalogRepository(
        filterError: const ApiException(
          code: 'TRANSPORT',
          message: 'transport failure',
          retryable: true,
        ),
      ),
    );
    expect(find.text('网络异常，请检查网络后重试'), findsOneWidget);
  });
}
