// 作者：SHIXIAOYANG，2026/12/12。
import 'package:flutter/material.dart';

import '../source_core/core_update.dart';
import '../source_core/core_prompt.dart';
import '../theme/app_colors.dart';
import '../widgets/app_icon_button.dart';
import '../widgets/page_header.dart';
import '../widgets/page_layout.dart';
import 'source.dart';
import 'source_preferences.dart';
import 'source_repository.dart';

/// 首页、分类和搜索使用同一份顺序和名称，选中项由各自页面持有。
class SourceTabs extends StatelessWidget {
  const SourceTabs({
    super.key,
    required this.selected,
    required this.onChanged,
    required this.repo,
  });
  final DramaSource selected;
  final ValueChanged<DramaSource> onChanged;
  final SourceRepository repo;

  @override
  Widget build(BuildContext context) {
    final options = sourceOptions.value.where((item) => item.enabled).toList();
    final index = options.indexWhere((item) => item.source == selected);
    final colors = context.colors;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: horizontalPagePadding(context)),
      child: Row(
        children: [
          // 搜索可从最后一个片源打开。TabBar 会把初始选项滚进视口，排序后重新定位。
          Expanded(
            child: DefaultTabController(
              key: ObjectKey(sourceOptions.value),
              length: options.length,
              initialIndex: index < 0 ? 0 : index,
              child: TabBar(
                isScrollable: true,
                tabAlignment: TabAlignment.start,
                labelPadding: const EdgeInsets.symmetric(horizontal: 9),
                labelColor: colors.textPrimary,
                unselectedLabelColor: colors.textSecondary,
                labelStyle: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
                unselectedLabelStyle: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                ),
                indicatorColor: colors.brand,
                dividerHeight: 0,
                onTap: (index) => onChanged(options[index].source),
                tabs: [
                  for (final option in options)
                    Tab(text: option.label, height: 38),
                ],
              ),
            ),
          ),
          AppIconButton(
            icon: Icons.tune_rounded,
            tooltip: '片源管理',
            plain: true,
            onPressed: () => openSourceManager(context, repo),
          ),
        ],
      ),
    );
  }
}

/// 修改仅保存在本机，返回而未点保存时不改变任何页面。
Future<void> openSourceManager(BuildContext context, SourceRepository repo) =>
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => _SourceManager(repo)));

class _SourceManager extends StatefulWidget {
  const _SourceManager(this.repo);
  final SourceRepository repo;
  @override
  State<_SourceManager> createState() => _SourceManagerState();
}

class _SourceManagerState extends State<_SourceManager> {
  List<SourceOption> _draft = List.of(sourceOptions.value);
  bool _saving = false;
  final _testing = <DramaSource>{};
  final _results = <DramaSource, String>{};

  // 仅主动测试单个扩展源的第一页，不联动搜索、播放或后台探测。
  Future<void> _test(SourceOption item) async {
    final source = item.source;
    if (_testing.contains(source)) return;
    setState(() => _testing.add(source));
    final watch = Stopwatch()..start();
    String result;
    try {
      // 测试草稿的指定线路，远程测试失败必须如实显示，不能把本地结果算作成功。
      final page = await widget.repo.testCatalog(item);
      result =
          '${item.remote ? '远程' : '本地'} · 目录 ${page.items.length} 部 · ${watch.elapsedMilliseconds} ms';
    } on SourceFailure catch (error) {
      result = error.message;
    } catch (error) {
      debugPrint('测试${source.label}目录失败（${error.runtimeType}）');
      result = '目录请求失败';
    }
    if (!mounted) return;
    setState(() {
      _testing.remove(source);
      // 恢复默认或移除后，忽略旧草稿的迟到测试结果。
      if (_draft.contains(item)) _results[source] = result;
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await saveSourceOptions(_draft);
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('保存片源设置失败，请重试')));
    }
  }

  void _move(int index, int offset) {
    final item = _draft.removeAt(index);
    setState(() => _draft.insert(index + offset, item));
  }

  void _toggle(int index, bool enabled) {
    final item = _draft[index];
    final next = SourceOption(
      item.source,
      name: item.name,
      remark: item.remark,
      enabled: enabled,
      remote: item.remote,
    );
    setState(() => _draft[index] = next);
  }

  Future<void> _edit(int index) async {
    final item = _draft[index];
    final next = await showDialog<SourceOption>(
      context: context,
      builder: (_) => _EditSource(item),
    );
    if (!mounted || next == null) return;
    setState(() {
      _draft[index] = next;
      _results.remove(item.source);
    });
  }

  Future<void> _remove(int index) async {
    final item = _draft[index];
    final confirmed = await showDialog<bool>(
      context: context,
      builder: _removeDialog,
    );
    if (mounted && confirmed == true) setState(() => _draft.remove(item));
  }

  Widget _removeDialog(BuildContext context) => AlertDialog(
    title: const Text('移除此片源？'),
    content: const Text('只移除浏览和搜索入口，收藏与观看记录会保留。可通过恢复默认源重新加入。'),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, true),
        child: const Text('移除'),
      ),
    ],
  );

  void _switchRoute(int index, bool remote) {
    final item = _draft[index];
    setState(() {
      _results.remove(item.source);
      _draft[index] = SourceOption(
        item.source,
        enabled: item.enabled,
        name: item.name,
        remark: item.remark,
        remote: remote,
      );
    });
  }

  void _action(int index, String action) {
    switch (action) {
      case 'up':
        _move(index, -1);
      case 'down':
        _move(index, 1);
      case 'edit':
        _edit(index);
      case 'test':
        _test(_draft[index]);
      case 'remove':
        _remove(index);
    }
  }

  Widget _row(BuildContext context, int index) {
    final item = _draft[index];
    final fixed = item.source == DramaSource.hongguo;
    final hint = fixed ? '默认片源 · 榜单和看剧使用此源' : '浏览 · 搜索';
    final info = item.remark.isEmpty ? hint : item.remark;
    final result = _testing.contains(item.source)
        ? '正在测试目录…'
        : _results[item.source];
    return ListTile(
      key: ValueKey(item.source),
      contentPadding: EdgeInsets.zero,
      title: Text(item.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        result == null ? info : '$info\n$result',
        maxLines: 3,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: () => _edit(index),
      leading: Switch(
        value: item.enabled,
        onChanged: fixed ? null : (value) => _toggle(index, value),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (coreUpdatesSupported)
            DropdownButtonHideUnderline(
              child: DropdownButton<bool>(
                key: ValueKey('route-${item.source.name}'),
                value: item.remote,
                isDense: true,
                style: TextStyle(
                  fontSize: 13,
                  color: context.colors.textPrimary,
                ),
                items: const [
                  DropdownMenuItem(value: false, child: Text('本地源')),
                  DropdownMenuItem(value: true, child: Text('远程源')),
                ],
                onChanged: _testing.contains(item.source)
                    ? null
                    : (value) {
                        if (value != null) _switchRoute(index, value);
                      },
              ),
            ),
          PopupMenuButton<String>(
            tooltip: '管理${item.label}',
            onSelected: (action) => _action(index, action),
            itemBuilder: (_) => [
              if (index > 0)
                const PopupMenuItem(value: 'up', child: Text('上移')),
              if (index + 1 < _draft.length)
                const PopupMenuItem(value: 'down', child: Text('下移')),
              const PopupMenuItem(value: 'edit', child: Text('编辑')),
              if (!fixed || item.remote)
                const PopupMenuItem(value: 'test', child: Text('测试目录请求')),
              if (!fixed)
                const PopupMenuItem(value: 'remove', child: Text('移除')),
            ],
          ),
        ],
      ),
    );
  }

  Widget _coreStatus(BuildContext context, Widget? child) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: const Text('远程核心'),
    subtitle: Text(sourceCore.status),
    trailing: TextButton(
      onPressed: sourceCore.busy ? null : _check,
      child: const Text('检查更新'),
    ),
  );

  void _check() => checkCoreUpdate(context);

  void _restore() => setState(() {
    _draft = defaultSources();
    _results.clear();
  });

  @override
  Widget build(BuildContext context) {
    final horizontal = horizontalFormPadding(context);
    return Scaffold(
      backgroundColor: context.colors.page,
      body: Column(
        children: [
          PageHeader(
            title: '片源管理',
            trailing: TextButton(
              onPressed: _saving ? null : _save,
              child: const Text('保存'),
            ),
          ),
          Expanded(
            child: AbsorbPointer(
              absorbing: _saving,
              child: ListView(
                padding: EdgeInsets.fromLTRB(horizontal, 8, horizontal, 30),
                children: [
                  Text(
                    coreUpdatesSupported
                        ? '每个片源可单独切换，保存后生效。远程核心不可用时自动使用本地源。停用或移除不影响收藏和历史。'
                        : '停用或移除不影响收藏和历史。',
                    style: TextStyle(
                      color: context.colors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                  if (coreUpdatesSupported)
                    ListenableBuilder(
                      listenable: sourceCore,
                      builder: _coreStatus,
                    ),
                  for (int i = 0; i < _draft.length; i++) _row(context, i),
                  TextButton(onPressed: _restore, child: const Text('恢复默认源')),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EditSource extends StatefulWidget {
  const _EditSource(this.item);
  final SourceOption item;
  @override
  State<_EditSource> createState() => _EditSourceState();
}

class _EditSourceState extends State<_EditSource> {
  late String _name = widget.item.label;
  late String _remark = widget.item.remark;

  void _save() {
    final item = widget.item;
    Navigator.pop(
      context,
      SourceOption(
        item.source,
        enabled: item.enabled,
        remote: item.remote,
        name: _name.trim(),
        remark: _remark.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text('编辑${widget.item.source.label}'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextFormField(
            initialValue: _name,
            maxLength: 14,
            onChanged: (value) => _name = value,
            decoration: const InputDecoration(labelText: '显示名称'),
          ),
          TextFormField(
            initialValue: _remark,
            maxLength: 60,
            onChanged: (value) => _remark = value,
            decoration: const InputDecoration(labelText: '备注'),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _save, child: const Text('确定')),
    ],
  );
}
