import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../app_state/update_channel_prefs.dart';
import '../multi_source/source_browser.dart';
import '../providers/data_providers.dart';
import '../providers/sync_providers.dart';
import '../services/update_mirror_probe.dart';
import '../services/update_prompt.dart';
import '../services/update_service.dart';
import '../source_core/core_prompt.dart';
import '../theme/app_colors.dart';
import '../widgets/ambient_glow.dart';
import '../widgets/app_bottom_nav.dart';
import '../widgets/app_side_nav.dart';
import '../widgets/duo_layout.dart';
import '../widgets/duo_tab_bar.dart';
import '../widgets/update_channel_guide.dart';
import 'category_screen.dart';
import 'drama_detail_screen.dart';
import 'following_screen.dart';
import 'home_screen.dart';
import 'profile_screen.dart';
import 'search_screen.dart';
import 'rank_screen.dart';
import 'recent_updates_screen.dart';
import 'watch_feed_screen.dart';

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  // IndexedStack 页索引（与两套导航条目的 tab 一致）：
  // 0 首页 / 1 分类 / 2 看剧 / 3 榜单 / 4 最近更新 / 5 追剧 / 6 我的。
  // 榜单、最近更新只有桌面侧边栏展示，移动端底部导航不含，但页始终在栈内。
  static const int _rankTab = 3;
  static const int _updatesTab = 4;
  static const int _feedTab = 2;
  static const int _followingTabIndex = 5;

  /// 宽窗断点：达到即用左侧导航栏（桌面），否则底部导航（移动端）。
  /// 手机竖屏宽度（含平板 1/2 分屏）远低于该值，行为不变。
  /// iPhone Duo 竖栏姿态不看宽度，一律用竖排标签栏（见 [DuoTabBar]）。
  static const double _wideLayoutBreakpoint = 720;

  int _index = 0;
  AppLifecycleListener? _updateListener;
  DateTime? _lastCheck;
  FollowingTab _followingTab = FollowingTab.continueWatching;

  /// 桌面侧边栏收起态（只显示图标），由侧边栏底部按钮切换，仅会话内生效。
  bool _sideNavCollapsed = false;

  /// 内容栈的 GlobalKey：三种布局切换时 IndexedStack 在树中换位置
  /// （直接 child ↔ Expanded），没有它七页的 State 会被重建。
  /// 折叠屏每次折叠/展开都跨 720 断点，未修前首页滚动位置会被清掉。
  final GlobalKey _contentKey = GlobalKey();

  /// 导航条目的焦点节点：TV 端「返回」要把焦点逐级收回导航用。
  /// 按页索引（7 页）建节点，两套导航按各自条目的 tab 取用。
  late final List<FocusNode> _navNodes = List<FocusNode>.generate(
    AppSideNav.entries.length,
    (int i) => FocusNode(debugLabel: 'nav$i'),
  );

  /// 焦点是否停在导航上。为 true 时信息流停止播放（返回键回到导航即停播）。
  bool _navHasFocus = false;

  /// 当前是不是遥控器 / 键鼠在操作。
  ///
  /// 「返回逐级收敛」与「焦点停在导航就停播」只对这类输入成立；触屏手机上
  /// 返回应当直接交给系统，否则会把焦点搬到导航、看剧被无声暂停。
  /// 用输入模式判断而不是屏幕尺寸：手机也能接键盘 / 遥控器，电视也有触屏。
  bool get _remoteInput =>
      FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  @override
  void dispose() {
    _updateListener?.dispose();
    FocusManager.instance.removeHighlightModeListener(_onHighlightModeChanged);
    for (final FocusNode node in _navNodes) {
      node.dispose();
    }
    super.dispose();
  }

  void _onHighlightModeChanged(FocusHighlightMode mode) {
    if (mounted) {
      setState(() {});
    }
  }

  void _onNavFocusChange(bool focused) {
    if (focused == _navHasFocus) {
      return;
    }
    setState(() => _navHasFocus = focused);
  }

  /// 「返回」逐级收敛：
  /// 内容区 → 导航 → 首页 → 交给系统退回桌面。
  ///
  /// 只对遥控器 / 键鼠生效；触屏手机返回直接交给系统（false），
  /// 不把焦点搬到导航上。
  bool _handleBack() {
    if (!_remoteInput) {
      return false;
    }
    if (!_navHasFocus) {
      _navNodes[_index].requestFocus();
      return true;
    }
    if (_index != 0) {
      _selectTab(0);
      _navNodes[0].requestFocus();
      return true;
    }
    return false;
  }

  @override
  void initState() {
    super.initState();
    // 触屏与遥控器来回切换时要重建：否则上一次遥控留下的 _navHasFocus
    // 会一直压着信息流的 active，切回触屏后仍然是暂停状态。
    FocusManager.instance.addHighlightModeListener(_onHighlightModeChanged);
    // 从安装授权页返回也会触发 onResume，避免重复检查打断安装。
    if (Platform.isAndroid || Platform.isIOS) {
      _updateListener = AppLifecycleListener(onResume: _startupUpdateCheck);
    }
    // 启动默认检查更新：静默模式（失败/已是最新不提示，仅发现新版弹窗）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && UpdateService.isSupported) {
        unawaited(_startupUpdateCheck());
      }
      if (WebDavSyncController.isSupported) {
        _startupAutoSync();
      }
    });
  }

  /// 启动时按同步方式补一次自动同步（provider 就绪后执行）。
  Future<void> _startupAutoSync() async {
    try {
      final WebDavSyncController controller = ref.read(
        webDavSyncProvider.notifier,
      );
      await ref.read(webDavSyncProvider.future);
      if (mounted) {
        controller.checkAutoSync();
      }
    } catch (_) {
      // 同步初始化失败不影响主流程。
    }
  }

  /// 用户确认后保存通道并清除旧缓存；推迟只对本次安装的版本生效。
  Future<void> _maybeShowChannelGuide(String currentVersion) async {
    if (!shouldShowUpdateChannelGuide(
      channelChosen: updateChannelChosenNotifier.value,
      postponedVersion: guidePostponedVersion,
      currentVersion: currentVersion,
    )) {
      return;
    }
    final UpdateChannel? picked = await showUpdateChannelGuide(context);
    if (!mounted) return;
    if (picked == null) {
      await saveGuidePostponedVersion(currentVersion);
      return;
    }
    await saveUpdateChannel(picked);
    await UpdateService.clearCache();
  }

  // 整包优先，服务不可达或没有弹窗时仍允许 Android 检查核心。
  Future<void> _startupUpdateCheck() async {
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) return;
    final now = DateTime.now();
    final last = _lastCheck;
    if (last != null && now.difference(last) < const Duration(hours: 4)) return;
    _lastCheck = now;
    var prompted = false;
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      // 移动端整包走独立 OTA，Android 通道只管核心。桌面先选通道再查版本，避免叠窗。
      if (!Platform.isAndroid && !Platform.isIOS) {
        await _maybeShowChannelGuide(info.version);
        if (!mounted) return;
        unawaited(UpdateMirrorProbe.warmUp(currentVersion: info.version));
      }
      prompted = await UpdatePrompt.check(
        context,
        currentVersion: info.version,
        silent: true,
      );
    } catch (_) {
      // 版本或偏好插件异常不能阻断独立的核心检查。
    }
    if (mounted && !prompted && coreUpdatesSupported) {
      await checkCoreUpdate(context, silent: true);
    }
  }

  void _selectTab(int index) {
    if (index == _index) {
      return;
    }
    setState(() => _index = index);
  }

  void _openFollowing(FollowingTab tab) {
    setState(() {
      _index = _followingTabIndex;
      _followingTab = tab;
    });
  }

  void _openCategory() {
    setState(() => _index = 1);
  }

  @override
  Widget build(BuildContext context) {
    final AppColors colors = context.colors;
    final bool isDark = context.isDark;
    // 只在 Consumer 构建时订阅片源。首页的导航回调要等布局确定后才能注入。
    final sourceRepo = ref.watch(dataModeProvider) == DataMode.sdk
        ? ref.watch(sourceRepositoryProvider)
        : null;
    Widget withSources(Widget original, {bool home = false}) {
      if (sourceRepo == null) return original;
      return SourceBrowser(
        original: original,
        banners: home ? HomeBanners.new : null,
        repo: sourceRepo,
        onOpen: (drama) => openDramaDetail(context, drama),
        onSearch: (source) => openSearch(context, source: source),
      );
    }

    final category = withSources(const CategoryScreen());
    // 保活 WebDAV 同步控制器：应用启动即挂上变更监听与每日检查，
    // 不需要用户先打开同步设置页。
    if (WebDavSyncController.isSupported) {
      ref.watch(webDavSyncProvider);
    }
    final SystemUiOverlayStyle overlayStyle = SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      statusBarBrightness: isDark ? Brightness.dark : Brightness.light,
      systemNavigationBarColor: colors.navBar,
      systemNavigationBarIconBrightness: isDark
          ? Brightness.light
          : Brightness.dark,
    );

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: overlayStyle,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final DuoPose? pose = DuoPose.of(context);
          final bool wide =
              pose == null && constraints.maxWidth >= _wideLayoutBreakpoint;
          // 榜单 / 最近更新只在桌面侧边栏里是一级页签，首页入口据此切页签；
          // iPhone Duo 与窄窗（底部导航无这两项）都改走 push，避免切进无返回键的隐藏 Tab。
          final bool duo = isIPhoneDuo(context);
          final bool hasSideNavTabs = wide && !duo;
          final home = HomeScreen(
            onOpenRankTab: hasSideNavTabs ? () => _selectTab(_rankTab) : null,
            onOpenUpdatesTab:
                hasSideNavTabs ? () => _selectTab(_updatesTab) : null,
          );
          // 有侧边栏时内容区按扣掉它之后的宽度排版（不扣的话各页按整窗宽度
          // 算列数，海报被压扁）。按收起 / 展开的目标宽度算：动画期间只有
          // 侧边栏自己在变，七页不必逐帧重建。
          final double sideNavWidth = wide
              ? AppSideNav.widthOf(context, collapsed: _sideNavCollapsed)
              : 0;
          Widget page(Widget child) =>
              HorizontalInsetPane(leadingWidth: sideNavWidth, child: child);
          final Widget content = IndexedStack(
            key: _contentKey,
            index: _index,
            children: <Widget>[
              page(withSources(home, home: true)),
              page(category),
              // 焦点停在导航上时停播只对遥控器成立：触屏下 _navHasFocus
              // 可能是上一次遥控留下的，不能继续压着看剧的 active。
              _ImmersivePane(
                leadingWidth: sideNavWidth,
                child: WatchFeedScreen(
                  active: _index == _feedTab && !(_remoteInput && _navHasFocus),
                ),
              ),
              page(const RankScreen(showBack: false)),
              page(const RecentUpdatesScreen(showBack: false)),
              page(
                FollowingScreen(
                  selectedTab: _followingTab,
                  onTabChanged: (FollowingTab tab) =>
                      setState(() => _followingTab = tab),
                ),
              ),
              page(
                ProfileScreen(
                  onOpenFollowing: _openFollowing,
                  onOpenCategory: _openCategory,
                ),
              ),
            ],
          );

          return PopScope(
            // 返回键做成 TV 的逐级收敛，退出桌面交给下面的 SystemNavigator。
            canPop: false,
            onPopInvokedWithResult: (bool didPop, Object? result) {
              if (didPop) {
                return;
              }
              if (!_handleBack()) {
                SystemNavigator.pop();
              }
            },
            child: Scaffold(
              backgroundColor: colors.page,
              body: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // 光晕铺满全窗：玻璃侧边栏背后取色、iPhone Duo 竖栏的底衬
                  // 都是这层。其余布局由页面自己画，不重复。
                  if (wide || pose != null) const AmbientGlowBackdrop(),
                  if (wide)
                    Row(
                      children: <Widget>[
                        AppSideNav(
                          index: _index,
                          onChanged: _selectTab,
                          focusNodes: _navNodes,
                          onNavFocusChange: _onNavFocusChange,
                          collapsed: _sideNavCollapsed,
                          onToggleCollapse: () => setState(
                            () => _sideNavCollapsed = !_sideNavCollapsed,
                          ),
                        ),
                        Expanded(child: content),
                      ],
                    )
                  else
                    content,
                  if (pose != null) ...<Widget>[
                    if (_index == _feedTab) _StripScrim(pose: pose),
                    DuoStrip(
                      pose: pose,
                      alignment: Alignment.bottomCenter,
                      child: DuoTabBar(
                        index: _index,
                        onChanged: _selectTab,
                        focusNodes: _navNodes,
                        onNavFocusChange: _onNavFocusChange,
                        immersive: _index == _feedTab,
                      ),
                    ),
                  ],
                ],
              ),
              bottomNavigationBar: wide || pose != null
                  ? null
                  : AppBottomNav(
                      index: _index,
                      onChanged: _selectTab,
                      focusNodes: _navNodes,
                      onNavFocusChange: _onNavFocusChange,
                    ),
            ),
          );
        },
      ),
    );
  }
}

/// 看剧页专用：画面铺满到刘海底下，只在有侧边栏时去掉已被它占用的左侧。
/// 右侧安全区原样留给页面。
class _ImmersivePane extends StatelessWidget {
  const _ImmersivePane({required this.leadingWidth, required this.child});

  final double leadingWidth;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final MediaQueryData data = MediaQuery.of(context);
    return MediaQuery(
      data: data.copyWith(
        size: Size(math.max(0, data.size.width - leadingWidth), data.size.height),
        padding: leadingWidth > 0 ? data.padding.copyWith(left: 0) : null,
      ),
      child: child,
    );
  }
}

/// 竖栏侧的压暗渐变：身后是亮色海报时，状态栏与标签图标仍看得清。
class _StripScrim extends StatelessWidget {
  const _StripScrim({required this.pose});

  final DuoPose pose;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      bottom: 0,
      left: pose.onLeft ? 0 : null,
      right: pose.onLeft ? null : 0,
      width: pose.stripWidth * 1.6,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: pose.onLeft ? Alignment.centerRight : Alignment.centerLeft,
              end: pose.onLeft ? Alignment.centerLeft : Alignment.centerRight,
              colors: <Color>[
                Colors.black.withValues(alpha: 0),
                Colors.black.withValues(alpha: 0.5),
              ],
              stops: const <double>[0, 0.6],
            ),
          ),
        ),
      ),
    );
  }
}
