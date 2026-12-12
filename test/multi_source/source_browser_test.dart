// 作者：SHIXIAOYANG，2026/12/12。用手动完成的请求复现切源、换词和翻页时序。
import 'dart:async';

import 'package:apexduanju/models/catalog.dart';
import 'package:apexduanju/models/drama.dart';
import 'package:apexduanju/multi_source/source.dart';
import 'package:apexduanju/multi_source/source_adapter.dart';
import 'package:apexduanju/multi_source/source_browser.dart';
import 'package:apexduanju/multi_source/source_manager.dart';
import 'package:apexduanju/multi_source/source_preferences.dart';
import 'package:apexduanju/multi_source/source_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _original = SourceOption(DramaSource.hongguo);
const _fan = SourceOption(DramaSource.fanguo);
const _he = SourceOption(DramaSource.heguo);

class _BrowserRepo extends SourceRepository {
  final calls = <String>[];
  final replies = <Completer<DramaPage>>[];
  Drama? opened;
  DramaSource? search;

  @override
  Future<DramaPage> catalog(
    DramaSource source, {
    String? category,
    String query = '',
    int page = 1,
  }) {
    calls.add('${source.name}/${category ?? ''}/$query/$page');
    final reply = Completer<DramaPage>();
    replies.add(reply);
    return reply.future;
  }

  void _open(Drama item) => opened = item;
  void _search(DramaSource source) => search = source;

  Widget _browser({bool home = false}) => MaterialApp(
    home: Scaffold(
      body: SourceBrowser(
        repo: this,
        banners: home ? _banner : null,
        original: const TextField(),
        onOpen: _open,
        onSearch: _search,
      ),
    ),
  );

  Widget _results(SourceShelf shelf, DramaSource source, String query) =>
      MaterialApp(
        home: Scaffold(
          body: CustomScrollView(
            slivers: [
              SourceGrid(
                repo: this,
                shelf: shelf,
                source: source,
                query: query,
                onOpen: _open,
              ),
            ],
          ),
        ),
      );
}

DramaPage _page(DramaSource source, List<String> names, {bool more = false}) =>
    DramaPage(
      items: [
        for (final name in names)
          sourceDrama(SourceId(source, name), title: name),
      ],
      hasMore: more,
    );

Future<void> _tap(WidgetTester tester, String text) async {
  await tester.tap(find.text(text));
  await tester.pump();
}

Future<void> _restoreSize() =>
    TestWidgetsFlutterBinding.instance.setSurfaceSize(null);
void _ignore(DramaSource source) {}
Widget _banner(List<Drama> items) => Text('轮播 · ${items.first.title}');

void main() {
  late _BrowserRepo repo;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    sourceOptions.value = [_original, _fan, _he];
    repo = _BrowserRepo();
  });
  tearDown(() {
    repo.close();
    sourceOptions.value = defaultSources();
  });

  testWidgets('只加载选中源，迟到响应不覆盖其他片源，返回原页保留输入', (tester) async {
    await tester.pumpWidget(repo._browser());
    await tester.enterText(find.byType(TextField), '红果原页面');
    expect(repo.calls, isEmpty);
    await _tap(tester, '饭果短剧');
    await _tap(tester, '河果短剧');
    repo.replies[1].complete(_page(DramaSource.heguo, ['河果作品']));
    await tester.pumpAndSettle();
    repo.replies[0].complete(_page(DramaSource.fanguo, ['饭果作品']));
    await tester.pumpAndSettle();
    expect(find.text('饭果作品'), findsNothing);
    await _tap(tester, '河果作品');
    expect(repo.opened?.title, '河果作品');
    await tester.tap(find.byTooltip('搜索'));
    expect(repo.search, DramaSource.heguo);
    await _tap(tester, '饭果短剧');
    expect(find.text('饭果作品'), findsOneWidget);
    await _tap(tester, '红果短剧');
    expect(find.text('红果原页面'), findsOneWidget);
    expect(repo.calls, ['fanguo/都市//1', 'heguo///1']);
  });

  testWidgets('同源切分类后慢请求隔离，下一页失败可按原页重试，重复作品不追加', (tester) async {
    await tester.pumpWidget(repo._browser());
    await _tap(tester, '河果短剧');
    await _tap(tester, '甜宠');
    repo.replies[1].complete(_page(DramaSource.heguo, ['新分类'], more: true));
    repo.replies[0].complete(_page(DramaSource.heguo, ['旧分类']));
    await tester.pumpAndSettle();
    expect(find.text('旧分类'), findsNothing);
    await _tap(tester, '加载更多');
    repo.replies[2].completeError(const SourceFailure('连接失败'));
    await tester.pumpAndSettle();
    expect(find.text('新分类'), findsOneWidget);
    await _tap(tester, '连接失败 · 重试');
    repo.replies[3].complete(_page(DramaSource.heguo, ['新分类', '第二页']));
    await tester.pumpAndSettle();
    expect(find.text('新分类'), findsOneWidget);
    expect(find.text('第二页'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    expect(repo.calls, [
      'heguo///1',
      'heguo/462//1',
      'heguo/462//2',
      'heguo/462//2',
    ]);
  });

  testWidgets('推荐换一换遇到空末页保留当前卡片，再刷新回第一页', (tester) async {
    await tester.pumpWidget(repo._browser(home: true));
    await _tap(tester, '河果短剧');
    repo.replies[0].complete(_page(DramaSource.heguo, ['已加载'], more: true));
    await tester.pumpAndSettle();
    await _tap(tester, '换一换');
    repo.replies[1].complete(_page(DramaSource.heguo, []));
    await tester.pumpAndSettle();
    expect(find.text('已加载'), findsOneWidget);
    await _tap(tester, '刷新');
    repo.replies[2].complete(_page(DramaSource.heguo, ['新一批']));
    await tester.pumpAndSettle();
    expect(find.text('新一批'), findsOneWidget);
    expect(find.text('轮播 · 新一批'), findsOneWidget);
    expect(find.text('已加载'), findsNothing);
    expect(repo.calls, ['heguo///1', 'heguo///2', 'heguo///1']);
  });

  testWidgets('提交新词丢弃旧结果，切回同词分栏不重复请求', (tester) async {
    final shelf = SourceShelf();
    await tester.pumpWidget(repo._results(shelf, DramaSource.heguo, '旧词'));
    await tester.pumpWidget(repo._results(shelf, DramaSource.heguo, '新词'));
    repo.replies[1].complete(_page(DramaSource.heguo, ['新结果']));
    repo.replies[0].complete(_page(DramaSource.heguo, ['迟到的旧结果']));
    await tester.pumpAndSettle();
    expect(find.text('迟到的旧结果'), findsNothing);
    await tester.pumpWidget(repo._results(shelf, DramaSource.fanguo, '新词'));
    repo.replies[2].complete(_page(DramaSource.fanguo, []));
    await tester.pumpAndSettle();
    expect(find.text('暂无结果'), findsOneWidget);
    await tester.pumpWidget(repo._results(shelf, DramaSource.heguo, '新词'));
    expect(find.text('新结果'), findsOneWidget);
    expect(repo.calls, ['heguo//旧词/1', 'heguo//新词/1', 'fanguo//新词/1']);
  });

  testWidgets('片源管理保存后停用当前源，原页恢复，配置可重新读取', (tester) async {
    await tester.pumpWidget(repo._browser());
    await _tap(tester, '饭果短剧');
    repo.replies.single.complete(_page(DramaSource.fanguo, ['作品']));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('片源管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch).at(1));
    await _tap(tester, '保存');
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('饭果短剧'), findsNothing);
    sourceOptions.value = defaultSources();
    await loadSourceOptions();
    await tester.pumpAndSettle();
    expect(sourceOptions.value, hasLength(3));
    expect(activeSource(DramaSource.fanguo), DramaSource.hongguo);
    expect(activeSource(DramaSource.heguo), DramaSource.heguo);
  });

  testWidgets('打开管理页不批量请求，手动测试只读取所选片源的第一页', (tester) async {
    await tester.pumpWidget(repo._browser());
    await tester.tap(find.byTooltip('片源管理'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('管理河果短剧'));
    await tester.pumpAndSettle();
    expect(repo.calls, isEmpty);
    await _tap(tester, '测试目录请求');
    await tester.pumpAndSettle();
    expect(repo.calls, ['heguo///1']);
    repo.replies.single.complete(_page(DramaSource.heguo, ['样本']));
    await tester.pumpAndSettle();
    expect(find.textContaining('目录 1 部'), findsOneWidget);
  });

  testWidgets('黄果默认打开全库，切换题材后从首页开始并按题材追加下一页', (tester) async {
    const source = DramaSource.huangguoai;
    sourceOptions.value = [_original, const SourceOption(source)];
    await tester.pumpWidget(repo._browser());
    await _tap(tester, '黄果AI');
    repo.replies.first.complete(_page(source, ['热门作品']));
    await tester.pumpAndSettle();
    expect(find.text('全库热门').hitTestable(), findsOneWidget);

    await tester.ensureVisible(find.text('武侠'));
    await _tap(tester, '武侠');
    repo.replies[1].complete(_page(source, ['第一部'], more: true));
    await tester.pumpAndSettle();
    await _tap(tester, '加载更多');
    repo.replies[2].complete(_page(source, ['第二部']));
    await tester.pumpAndSettle();

    expect(find.text('热门作品'), findsNothing);
    expect(find.text('第一部'), findsOneWidget);
    expect(find.text('第二部'), findsOneWidget);
    expect(find.text('加载更多'), findsNothing);
    expect(repo.calls, [
      'huangguoai///1',
      'huangguoai/武侠//1',
      'huangguoai/武侠//2',
    ]);
  });

  testWidgets('窄屏选择末尾题材后当前题材仍在视口内', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 720));
    addTearDown(_restoreSize);
    await tester.pumpWidget(repo._browser());
    await _tap(tester, '河果短剧');
    repo.replies.first.complete(_page(DramaSource.heguo, ['首屏']));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('职场商战'));
    await _tap(tester, '职场商战');
    repo.replies.last.complete(_page(DramaSource.heguo, ['新分类']));
    await tester.pumpAndSettle();
    expect(find.text('职场商战').hitTestable(), findsOneWidget);
    expect(repo.calls.last, 'heguo/943//1');
  });

  testWidgets('窄屏搜索直接打开末项时可见当前片源', (tester) async {
    sourceOptions.value = defaultSources();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: SourceTabs(
              repo: repo,
              selected: DramaSource.bili,
              onChanged: _ignore,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('B站短剧').hitTestable(), findsOneWidget);
  });

  test('保存顺序、别名、备注和移除结果，不改变剧集身份', () async {
    final id = const SourceId(DramaSource.heguo, '42').seriesId;
    await saveSourceOptions([
      const SourceOption(DramaSource.heguo, name: '我的片源', remark: '说明'),
      _original,
    ]);
    sourceOptions.value = defaultSources();
    await loadSourceOptions();
    expect(sourceOptions.value.first.label, '我的片源');
    expect(sourceOptions.value.first.remark, '说明');
    expect(sourceOptions.value, hasLength(2));
    expect(SourceId.parse(id).source, DramaSource.heguo);
    expect(activeSource(DramaSource.fanguo), DramaSource.hongguo);
  });
}
