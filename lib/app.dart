import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'app_state/appearance.dart';
import 'app_state/project_info.dart';
import 'app_state/route_observer.dart';
import 'player/screen_rotation.dart';
import 'screens/app_shell.dart';
import 'theme/app_theme.dart';
import 'widgets/focus_ring_overlay.dart';

class ApexApp extends StatelessWidget {
  const ApexApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: appearanceMode,
      builder: (BuildContext context, ThemeMode mode, _) => MaterialApp(
        title: appDisplayName,
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: mode,
        // 桌面默认不允许鼠标拖动列表（横向列表在 Windows 上因此完全
        // 滑不动，如详情页季选择行）；放开鼠标拖拽，移动端无感。
        scrollBehavior: const MaterialScrollBehavior().copyWith(
          dragDevices: <PointerDeviceKind>{
            PointerDeviceKind.touch,
            PointerDeviceKind.mouse,
            PointerDeviceKind.stylus,
            PointerDeviceKind.trackpad,
          },
        ),
        navigatorObservers: <NavigatorObserver>[routeObserver],
        // 统一绘制焦点评标：这套界面按触屏设计，InkWell 的焦点高亮会被
        // 不透明封面图盖住，远程操作时完全看不出当前在哪。
        // 旋转画面包在最外层（含 Navigator）：根导航器的弹层要一起转。
        builder: (BuildContext context, Widget? child) => ScreenRotationScope(
          // 只有安卓需要伪横屏的安全区轮转；桌面/iOS 维持原样（issue #160）。
          rotateInsets:
              !kIsWeb && defaultTargetPlatform == TargetPlatform.android,
          child: FocusRingOverlay(child: child ?? const SizedBox.shrink()),
        ),
        home: const AppShell(),
      ),
    );
  }
}
