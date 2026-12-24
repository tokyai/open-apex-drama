import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// 胶囊分段控件：灰底轨道 + 白色拇指滑动，左右两段（可扩展多段）。
///
/// 拇指用 [AppColors.surface]（浅色模式为纯白、深色模式为卡片色）配小阴影，
/// 轨道用 surfaceMuted，与设置页其它行（开关等）同属一族中性面。
class PillSegmentedControl extends StatelessWidget {
  const PillSegmentedControl({
    super.key,
    required this.labels,
    required this.selectedIndex,
    required this.onSelected,
    this.segmentWidth = 64,
  });

  final List<String> labels;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  /// 每段宽度（拇指同宽）。三字选项（如「预发布」）64 足够。
  final double segmentWidth;

  static const double _height = 30;
  static const double _padding = 3;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(_padding),
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(999),
      ),
      child: SizedBox(
        width: segmentWidth * labels.length,
        height: _height,
        child: Stack(
          children: <Widget>[
            AnimatedPositioned(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutCubic,
              left: segmentWidth * selectedIndex,
              top: 0,
              width: segmentWidth,
              height: _height,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: colors.shadow,
                      blurRadius: 6,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
              ),
            ),
            Row(
              children: <Widget>[
                for (int i = 0; i < labels.length; i++)
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => onSelected(i),
                    child: Semantics(
                      button: true,
                      selected: i == selectedIndex,
                      label: labels[i],
                      child: SizedBox(
                        width: segmentWidth,
                        height: _height,
                        child: Center(
                          child: Text(
                            labels[i],
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: i == selectedIndex
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: i == selectedIndex
                                  ? colors.textPrimary
                                  : colors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
