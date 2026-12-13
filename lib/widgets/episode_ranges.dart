// 作者：SHIXIAOYANG，2026/12/13。详情页与播放器共用的选集分栏。
import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// 详情页和播放器共用的分栏规则。下标从 0 开始，只有显示集号时才加 1。
class EpisodeRange {
  const EpisodeRange({
    required this.total,
    required this.pageSize,
    required this.anchor,
  }) : assert(pageSize > 0);

  final int total;
  final int pageSize;

  /// 首次展示用续播集的下标，点击区间后用该栏首集的下标。
  final int anchor;

  // 异步分集到达后总数可能缩小，选中栏始终限制在有效范围内。
  int get count => total <= 0 ? 0 : (total + pageSize - 1) ~/ pageSize;
  int get index => count == 0 ? 0 : (anchor ~/ pageSize).clamp(0, count - 1);
  int get start => index * pageSize;
  int get end => total <= 0 ? 0 : (start + pageSize).clamp(0, total);

  /// 返回指定栏的集号区间，末栏按实际总集数截断。
  String labelFor(int tab) {
    final int first = tab * pageSize + 1;
    final int last = ((tab + 1) * pageSize).clamp(0, total);
    return first == last ? '第 $first 集' : '$first-$last';
  }
}

/// 横向按需渲染区间。切栏只返回首集下标，不主动播放或改变下载勾选。
class EpisodeRangeTabs extends StatefulWidget {
  const EpisodeRangeTabs({
    super.key,
    required this.range,
    required this.onSelectStart,
    this.activeFocusNode,
  });

  final EpisodeRange range;
  final ValueChanged<int> onSelectStart;
  final FocusNode? activeFocusNode;

  @override
  State<EpisodeRangeTabs> createState() => _EpisodeRangeTabsState();
}

class _EpisodeRangeTabsState extends State<EpisodeRangeTabs> {
  static const double _tabWidth = 86;
  final ScrollController _controller = ScrollController(
    keepScrollOffset: false,
  );

  @override
  void initState() {
    super.initState();
    _centerSelection();
  }

  @override
  void didUpdateWidget(covariant EpisodeRangeTabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.range.index != oldWidget.range.index ||
        widget.range.count != oldWidget.range.count) {
      _centerSelection();
    }
  }

  // 布局完成才知道可见宽度。只滚动区间栏，避免把外层详情页一起滚走。
  void _centerSelection() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients) {
        return;
      }
      final ScrollPosition position = _controller.position;
      final double center = (widget.range.index + 0.5) * _tabWidth;
      final double target = center - position.viewportDimension / 2;
      _controller.jumpTo(target.clamp(0.0, position.maxScrollExtent));
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 34,
      child: ListView.builder(
        controller: _controller,
        scrollDirection: Axis.horizontal,
        itemExtent: _tabWidth,
        itemCount: widget.range.count,
        itemBuilder: _buildTab,
      ),
    );
  }

  Widget _buildTab(BuildContext context, int index) {
    final EpisodeRange range = widget.range;
    final bool selected = index == range.index;
    return Semantics(
      button: true,
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.only(right: 8),
        child: Material(
          color: selected
              ? AppTokens.immersiveAccentDeep
              : AppTokens.immersiveSurfaceRaised,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            focusNode: selected ? widget.activeFocusNode : null,
            onTap: () => widget.onSelectStart(index * range.pageSize),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  range.labelFor(index),
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
