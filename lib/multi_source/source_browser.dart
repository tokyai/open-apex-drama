// 作者：SHIXIAOYANG，2026/12/12。
import 'package:flutter/material.dart';

import '../models/drama.dart';
import '../theme/app_colors.dart';
import '../widgets/ambient_glow.dart';
import '../widgets/app_icon_button.dart';
import '../widgets/drama_card.dart';
import '../widgets/empty_state.dart';
import '../widgets/page_layout.dart';
import '../widgets/soft_chip.dart';
import 'source.dart';
import 'source_manager.dart';
import 'source_preferences.dart';
import 'source_repository.dart';

/// 一个页面只保留当前关键词的各源分栏。换词或切分类后，旧请求只能写回旧对象。
class SourceShelf {
  final _groups = <DramaSource, _Group>{};
  String _query = '';

  /// 清空搜索时丢弃所有游标和正在等待的分栏。
  void clear() => _groups.clear();

  _Group _group(
    SourceRepository repo,
    DramaSource source,
    String query,
    String? category,
  ) {
    if (_query != query) {
      clear();
      _query = query;
    }
    final saved = _groups[source];
    if (saved != null &&
        saved.category == category &&
        saved.remote == prefersRemote(source) &&
        identical(saved.repo, repo)) {
      return saved;
    }
    final group = _Group(repo, source, query, category);
    _groups[source] = group;
    group.load();
    return group;
  }
}

class _Group {
  _Group(this.repo, this.source, this.query, this.category)
    : remote = prefersRemote(source);
  final bool remote;
  final SourceRepository repo;
  final DramaSource source;
  final String query;
  final String? category;
  final items = <Drama>[];
  final _seen = <String>{};
  int _page = 1;
  bool more = false;
  Future<void>? pending;
  String error = '';

  // 页面切回时继续观察原 Future，避免重复加载同一页。
  void load({bool replace = false}) {
    if (pending != null) return;
    error = '';
    pending = _request(replace);
  }

  Future<void> _request(bool replace) async {
    try {
      final page = await repo.catalog(
        source,
        category: category,
        query: query,
        page: _page,
      );
      // 上游末页可能为空，换一换不能因此清空正在展示的推荐。
      if (replace && page.items.isNotEmpty) {
        items.clear();
        _seen.clear();
      }
      final before = items.length;
      for (final item in page.items) {
        if (_seen.add(item.id)) items.add(item);
      }
      more = page.hasMore && items.length > before;
      _page = more ? _page + 1 : 1;
    } on SourceFailure catch (e) {
      error = e.message;
    } catch (error) {
      debugPrint('${source.label}目录加载失败（${error.runtimeType}）');
      this.error = '片源暂不可用，请稍后重试';
    } finally {
      pending = null;
    }
  }
}

/// 首页与分类只在外层增加片源栏。保留原页面实例及滚动、筛选和轮播状态。
class SourceBrowser extends StatefulWidget {
  const SourceBrowser({
    super.key,
    required this.original,
    required this.repo,
    required this.onOpen,
    required this.onSearch,
    this.banners,
  });
  final Widget original;
  final SourceRepository repo;
  final ValueChanged<Drama> onOpen;
  final ValueChanged<DramaSource> onSearch;
  final Widget Function(List<Drama>)? banners;

  @override
  State<SourceBrowser> createState() => _SourceBrowserState();
}

class _SourceBrowserState extends State<SourceBrowser> {
  DramaSource _selected = DramaSource.hongguo;
  final _categories = <DramaSource, String>{};
  final _shelf = SourceShelf();
  Future<Map<String, String>>? _remoteCategories;

  @override
  void initState() {
    super.initState();
    sourceOptions.addListener(_refreshOptions);
  }

  @override
  void dispose() {
    sourceOptions.removeListener(_refreshOptions);
    super.dispose();
  }

  // 管理页保存后刷新顺序。正在浏览的源如果被停用，回到原页面。
  void _refreshOptions() => _select(activeSource(_selected));
  void _select(DramaSource source) {
    setState(() {
      _selected = source;
      _remoteCategories = null;
    });
  }

  void _filter(String id) => setState(() => _categories[_selected] = id);

  @override
  Widget build(BuildContext context) {
    final original = _selected == DramaSource.hongguo;
    return ColoredBox(
      color: context.colors.page,
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            SourceTabs(
              selected: _selected,
              onChanged: _select,
              repo: widget.repo,
            ),
            Expanded(
              child: IndexedStack(
                index: original ? 0 : 1,
                children: [
                  // 红果页面自己持有频道和分页游标，只有红果切线才重新创建页面。
                  KeyedSubtree(
                    key: ValueKey(prefersRemote(DramaSource.hongguo)),
                    child: widget.original,
                  ),
                  if (!original) _catalog(context),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _catalog(BuildContext context) {
    if (!prefersRemote(_selected)) {
      return _catalogPage(context, _selected.categories);
    }
    // 不让旧片源的迟到结果写入新片源，也不为滚动和分类选择重复加载分类表。
    _remoteCategories ??= widget.repo.categories(_selected);
    return FutureBuilder<Map<String, String>>(
      key: ValueKey(_selected),
      future: _remoteCategories,
      builder: _remotePage,
    );
  }

  Widget _remotePage(
    BuildContext context,
    AsyncSnapshot<Map<String, String>> snapshot,
  ) {
    if (snapshot.connectionState != ConnectionState.done) {
      return const Center(child: CircularProgressIndicator());
    }
    return _catalogPage(context, snapshot.data ?? _selected.categories);
  }

  Widget _catalogPage(BuildContext context, Map<String, String> choices) {
    final horizontal = horizontalPagePadding(context);
    final saved = _categories[_selected];
    final category = saved != null && choices.containsKey(saved)
        ? saved
        : choices.keys.first;
    return AmbientGlow(
      child: CustomScrollView(
        // 题材栏属于片源。切换题材只换下面的网格，保留横向滚动位置。
        key: PageStorageKey((widget.banners != null, _selected)),
        primary: false,
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: horizontal),
              child: Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      key: const PageStorageKey('source-categories'),
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final entry in choices.entries)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: SoftChip(
                                label: entry.value,
                                selected: entry.key == category,
                                onTap: () => _filter(entry.key),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  AppIconButton(
                    icon: Icons.search_rounded,
                    tooltip: '搜索',
                    plain: true,
                    onPressed: () => widget.onSearch(_selected),
                  ),
                ],
              ),
            ),
          ),
          SourceGrid(
            repo: widget.repo,
            shelf: _shelf,
            source: _selected,
            category: category,
            onOpen: widget.onOpen,
            banners: widget.banners,
          ),
        ],
      ),
    );
  }
}

/// 同一个分栏组件用于推荐、分类与已提交的搜索。未选中的片源不会发请求。
class SourceGrid extends StatefulWidget {
  const SourceGrid({
    super.key,
    required this.repo,
    required this.shelf,
    required this.source,
    required this.onOpen,
    this.query = '',
    this.category,
    this.banners,
  });
  final SourceRepository repo;
  final SourceShelf shelf;
  final DramaSource source;
  final ValueChanged<Drama> onOpen;
  final String query;
  final String? category;
  final Widget Function(List<Drama>)? banners;
  bool get home => banners != null;

  @override
  State<SourceGrid> createState() => _SourceGridState();
}

class _SourceGridState extends State<SourceGrid> {
  late _Group _group;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(SourceGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    _bind();
  }

  void _bind() {
    _group = widget.shelf._group(
      widget.repo,
      widget.source,
      widget.query,
      widget.category,
    );
  }

  void _load() => setState(() => _group.load(replace: widget.home));

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<void>(future: _group.pending, builder: _content);
  }

  Widget _content(BuildContext context, AsyncSnapshot<void> snapshot) {
    final horizontal = horizontalPagePadding(context);
    final loading = _group.pending != null;
    final items = _group.items;
    if (!loading && items.isEmpty) {
      final failed = _group.error.isNotEmpty;
      return SliverToBoxAdapter(
        child: EmptyState(
          icon: failed ? Icons.cloud_off_rounded : Icons.search_off_rounded,
          title: failed ? '加载失败' : '暂无结果',
          message: failed ? _group.error : '可以换个片源再试试',
          actionLabel: failed ? '重试' : '刷新',
          onAction: _load,
        ),
      );
    }
    final columns = dramaGridColumns(pageContentWidth(context));
    final width = (pageContentWidth(context) - (columns - 1) * 11) / columns;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(horizontal, 12, horizontal, 26),
      sliver: SliverMainAxisGroup(
        slivers: [
          if (items.isNotEmpty && widget.banners != null)
            SliverToBoxAdapter(
              key: const PageStorageKey('source-banners'),
              child: widget.banners!(items),
            ),
          if (items.isNotEmpty)
            SliverToBoxAdapter(
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: context.colors.textPrimary,
                      ),
                    ),
                  ),
                  if (widget.home)
                    TextButton(
                      onPressed: loading ? null : _load,
                      child: Text(_group.more ? '换一换' : '刷新'),
                    ),
                ],
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 12)),
          SliverGrid.builder(
            itemCount: items.length,
            itemBuilder: _card,
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: 18,
              crossAxisSpacing: 11,
              mainAxisExtent: width * 4 / 3 + 62,
            ),
          ),
          SliverToBoxAdapter(child: Center(child: _footer(loading))),
        ],
      ),
    );
  }

  String get _title {
    if (widget.home) return '为你推荐';
    if (widget.query.isNotEmpty) {
      return '「${widget.query}」的搜索结果 · ${_group.items.length} 部';
    }
    return '已显示 ${_group.items.length} 部';
  }

  Widget _card(BuildContext context, int index) {
    final drama = _group.items[index];
    return DramaCard(drama: drama, onTap: () => widget.onOpen(drama));
  }

  Widget _footer(bool loading) {
    if (loading) {
      return const Padding(
        padding: EdgeInsets.all(30),
        child: CircularProgressIndicator(),
      );
    }
    if (_group.error.isNotEmpty) {
      return TextButton(onPressed: _load, child: Text('${_group.error} · 重试'));
    }
    if (!widget.home && _group.more) {
      return TextButton(onPressed: _load, child: const Text('加载更多'));
    }
    return const SizedBox.shrink();
  }
}
