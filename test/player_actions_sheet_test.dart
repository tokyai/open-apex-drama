import 'package:apexduanju/app_state/playback_prefs.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/player_actions_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    portraitControlsModeNotifier.value = kDefaultPortraitControlsMode;
    landscapeVerticalGestureNotifier.value = kDefaultLandscapeVerticalGesture;
  });

  Future<void> pumpSheet(
    WidgetTester tester, {
    required bool showPortraitControls,
    bool showLandscapeGesture = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: Scaffold(
          body: PlayerActionsSheet(
            autoPlay: true,
            onAutoPlayChanged: (_) {},
            volume: 0.8,
            muted: false,
            onVolumeChanged: (_) {},
            qualityLabel: '',
            onQuality: () {},
            onDanmakuSettings: () {},
            downloadLabel: '下载本集',
            downloadDone: false,
            showPortraitControls: showPortraitControls,
            showLandscapeGesture: showLandscapeGesture,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('播放页设置面板可切换竖屏控制栏三档', (WidgetTester tester) async {
    await pumpSheet(tester, showPortraitControls: true);

    expect(find.text('竖屏控制栏'), findsOneWidget);
    expect(find.text('单击出现，不暂停'), findsOneWidget);

    await tester.tap(find.text('竖屏控制栏'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('常显'));
    await tester.pumpAndSettle();

    expect(
      portraitControlsModeNotifier.value,
      PortraitControlsMode.alwaysVisible,
    );
    // 选择层关闭后回到底层弹层，行值同步为新档位。
    expect(find.text('常显'), findsOneWidget);
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('playback.portraitControls.v1'), 'alwaysVisible');
  });

  testWidgets('非竖屏不展示竖屏控制栏行', (WidgetTester tester) async {
    await pumpSheet(tester, showPortraitControls: false);

    expect(find.text('竖屏控制栏'), findsNothing);
  });

  testWidgets('Android 横屏可滚动到手势设置，画中画仍触发系统回调', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 320);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    bool entered = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: Scaffold(
          body: PlayerActionsSheet(
            autoPlay: true,
            onAutoPlayChanged: (_) {},
            volume: 0.8,
            muted: false,
            onVolumeChanged: (_) {},
            qualityLabel: '',
            onQuality: () {},
            onDanmakuSettings: () {},
            downloadLabel: '下载本集',
            downloadDone: false,
            showPortraitControls: false,
            showPictureInPicture: true,
            showLandscapeGesture: true,
            onPictureInPicture: () => entered = true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('横屏上下滑动'));
    await tester.pumpAndSettle();
    expect(find.text('横屏上下滑动').hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.text('系统悬浮窗播放'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('系统悬浮窗播放'));
    await tester.pumpAndSettle();

    expect(entered, isTrue);
  });

  testWidgets('横屏播放页设置面板可切换横屏上下滑动', (WidgetTester tester) async {
    await pumpSheet(
      tester,
      showPortraitControls: false,
      showLandscapeGesture: true,
    );

    expect(find.text('横屏上下滑动'), findsOneWidget);
    // 默认亮度/音量档（issue #175）。
    expect(find.text('亮度/音量'), findsOneWidget);

    await tester.tap(find.text('横屏上下滑动'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('上下切集'));
    await tester.pumpAndSettle();

    expect(
      landscapeVerticalGestureNotifier.value,
      LandscapeVerticalGesture.swipeEpisode,
    );
    expect(find.text('上下切集'), findsOneWidget);
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(
      prefs.getString('playback.landscapeVerticalGesture.v1'),
      'swipeEpisode',
    );
  });

  testWidgets('非横屏不展示横屏上下滑动行', (WidgetTester tester) async {
    await pumpSheet(tester, showPortraitControls: true);

    expect(find.text('横屏上下滑动'), findsNothing);
  });
}
