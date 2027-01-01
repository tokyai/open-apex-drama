import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import 'app_bottom_nav.dart';

/// 桌面宽窗（≥720）左侧导航：液态玻璃面 + 胶囊选中态。
///
/// 条目比移动底部导航多「榜单 / 最近更新」两页；[AppNavEntry.tab]
/// 映射到 AppShell 的 IndexedStack 页索引（0 首页 … 6 我的）。
/// 颜色全部走 [AppColors] 令牌，明暗模式共用同一套取色逻辑：
/// 选中文字用 accentText、选中图标用 brand，与旧侧边栏一致。
class AppSideNav extends StatelessWidget {
  const AppSideNav({
    super.key,
    required this.index,
    required this.onChanged,
    this.focusNodes,
    this.onNavFocusChange,
    this.collapsed = false,
    this.onToggleCollapse,
  });

  final int index;
  final ValueChanged<int> onChanged;
  final List<FocusNode>? focusNodes;
  final ValueChanged<bool>? onNavFocusChange;

  /// 收起态只显示图标（底部按钮切换，状态由 AppShell 持有）。
  final bool collapsed;
  final VoidCallback? onToggleCollapse;

  static const double width = 178;
  static const double collapsedWidth = 76;

  /// 实际占用宽度：左侧有安全区（横屏刘海）时背景延伸进去，条目区不变窄。
  static double widthOf(BuildContext context, {required bool collapsed}) =>
      (collapsed ? collapsedWidth : width) + MediaQuery.paddingOf(context).left;

  static const List<AppNavEntry> entries = <AppNavEntry>[
    AppNavEntry(
      label: '首页',
      icon: Icons.home_outlined,
      selectedIcon: Icons.home_rounded,
      tab: 0,
    ),
    AppNavEntry(
      label: '分类',
      icon: Icons.grid_view_outlined,
      selectedIcon: Icons.grid_view_rounded,
      tab: 1,
    ),
    AppNavEntry(
      label: '看剧',
      icon: Icons.play_circle_outline_rounded,
      selectedIcon: Icons.play_circle_rounded,
      tab: 2,
    ),
    AppNavEntry(
      label: '榜单',
      icon: Icons.emoji_events_outlined,
      selectedIcon: Icons.emoji_events_rounded,
      tab: 3,
    ),
    AppNavEntry(
      label: '最近更新',
      icon: Icons.schedule_outlined,
      selectedIcon: Icons.schedule_rounded,
      tab: 4,
    ),
    AppNavEntry(
      label: '追剧',
      icon: Icons.favorite_border_rounded,
      selectedIcon: Icons.favorite_rounded,
      tab: 5,
    ),
    AppNavEntry(
      label: '我的',
      icon: Icons.person_outline_rounded,
      selectedIcon: Icons.person_rounded,
      tab: 6,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final AppColors colors = context.colors;
    final bool isDark = context.isDark;
    // 假玻璃：半透明暖色渐变盖在外壳的光晕上（AppShell 宽窗铺的
    // AmbientGlowBackdrop）。不用 BackdropFilter 真模糊——身后只有
    // 静态光晕，真模糊在收起动画与快速点选时要逐帧重算，会掉帧。
    return AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          width: widthOf(context, collapsed: collapsed),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: isDark
                  ? <Color>[
                      colors.surfaceMuted.withValues(alpha: 0.58),
                      colors.page.withValues(alpha: 0.42),
                    ]
                  : <Color>[
                      const Color(0xFFFFFCFA).withValues(alpha: 0.62),
                      const Color(0xFFFFF0E6).withValues(alpha: 0.38),
                    ],
            ),
            border: Border(
              right: BorderSide(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.10)
                    : Colors.white.withValues(alpha: 0.65),
              ),
            ),
          ),
          // 右侧安全区在窗口另一头，不归侧边栏让。
          child: SafeArea(
            right: false,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    collapsed ? 0 : 18,
                    16,
                    collapsed ? 0 : 18,
                    20,
                  ),
                  child: Image.asset(
                    'assets/images/logo-transparent.png',
                    width: collapsed ? 36 : 44,
                    height: collapsed ? 36 : 44,
                    alignment:
                        collapsed ? Alignment.center : Alignment.centerLeft,
                  ),
                ),
                // 手机横屏只有四百来点高，放不下七项，超出时滚动。
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        for (final AppNavEntry entry in entries)
                          _SideNavItem(
                            entry: entry,
                            selected: entry.tab == index,
                            collapsed: collapsed,
                            onTap: () => onChanged(entry.tab),
                            focusNode: focusNodes?[entry.tab],
                            onFocusChange: onNavFocusChange,
                          ),
                      ],
                    ),
                  ),
                ),
                if (onToggleCollapse != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                    child: Tooltip(
                      message: collapsed ? '展开侧边栏' : '收起侧边栏',
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                        onTap: onToggleCollapse,
                        customBorder: const StadiumBorder(),
                        child: Padding(
                          padding:
                              const EdgeInsets.symmetric(vertical: 9),
                          child: Row(
                            mainAxisAlignment: collapsed
                                ? MainAxisAlignment.center
                                : MainAxisAlignment.start,
                            children: <Widget>[
                              Icon(
                                collapsed
                                    ? Icons.keyboard_double_arrow_right_rounded
                                    : Icons.keyboard_double_arrow_left_rounded,
                                size: 20,
                                color: colors.textSecondary,
                              ),
                              if (!collapsed) ...<Widget>[
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    '收起',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: colors.textSecondary,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
  }
}

class _SideNavItem extends StatelessWidget {
  const _SideNavItem({
    required this.entry,
    required this.selected,
    required this.onTap,
    this.collapsed = false,
    this.focusNode,
    this.onFocusChange,
  });

  final AppNavEntry entry;
  final bool selected;
  final VoidCallback onTap;

  /// 收起态：只剩图标居中，标签移到 Tooltip 上。
  final bool collapsed;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onFocusChange;

  @override
  Widget build(BuildContext context) {
    final AppColors colors = context.colors;
    final bool isDark = context.isDark;
    final Color iconColor = selected ? colors.brand : colors.textSecondary;
    final Color textColor = selected ? colors.accentText : colors.textSecondary;

    // 胶囊用 DecoratedBox 画而不是 Ink：Ink 的 boxShadow 会被 Material
    // 裁进条目矩形，阴影只出现在矩形卡片内、外面一圈断开。DecoratedBox
    // 不裁剪，阴影才能沿胶囊圆角轮廓向外散开；点击与水波纹由上面叠的
    // 透明 Material + InkWell 负责。
    final Widget capsule = DecoratedBox(
      decoration: BoxDecoration(
        gradient: selected
            ? LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: isDark
                    ? <Color>[
                        Colors.white.withValues(alpha: 0.17),
                        Colors.white.withValues(alpha: 0.07),
                      ]
                    : <Color>[
                        Colors.white.withValues(alpha: 0.88),
                        Colors.white.withValues(alpha: 0.55),
                      ],
              )
            : null,
        borderRadius: BorderRadius.circular(999),
        border: selected
            ? Border.all(
                color: isDark
                    ? Colors.white.withValues(alpha: 0.22)
                    : Colors.white.withValues(alpha: 0.95),
              )
            : null,
        boxShadow: selected
            ? <BoxShadow>[
                // 原型投影：0 10px 26px rgba(brandDeep, .16)
                BoxShadow(
                  color: isDark
                      ? Colors.black.withValues(alpha: 0.45)
                      : colors.brandDeep.withValues(alpha: 0.16),
                  blurRadius: 26,
                  offset: const Offset(0, 10),
                ),
                // 补一圈无偏移的柔光，让胶囊四周都有光晕而不是只看得到下沿。
                BoxShadow(
                  color: isDark
                      ? colors.brand.withValues(alpha: 0.10)
                      : colors.brandDeep.withValues(alpha: 0.08),
                  blurRadius: 12,
                ),
              ]
            : null,
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: collapsed ? 0 : 11,
          vertical: 12,
        ),
        child: Row(
          mainAxisAlignment:
              collapsed ? MainAxisAlignment.center : MainAxisAlignment.start,
          children: <Widget>[
            Icon(
              selected ? entry.selectedIcon : entry.icon,
              size: 19,
              color: iconColor,
            ),
            if (!collapsed) ...<Widget>[
              const SizedBox(width: 11),
              Flexible(
                child: Text(
                  entry.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    color: textColor,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    final Widget tappable = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        focusNode: focusNode,
        onFocusChange: onFocusChange,
        customBorder: const StadiumBorder(),
        hoverColor: isDark
            ? Colors.white.withValues(alpha: 0.08)
            : Colors.white.withValues(alpha: 0.45),
        child: capsule,
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
      child: Semantics(
        button: true,
        selected: selected,
        label: entry.label,
        child: collapsed
            ? Tooltip(message: entry.label, child: tappable)
            : tappable,
      ),
    );
  }
}
