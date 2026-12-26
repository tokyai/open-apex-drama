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
  });

  Future<void> pumpSheet(
    WidgetTester tester, {
    required bool showPortraitControls,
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

  testWidgets('Android 画中画入口触发系统回调', (WidgetTester tester) async {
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
            onPictureInPicture: () => entered = true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('系统悬浮窗播放'), findsOneWidget);
    await tester.tap(find.text('系统悬浮窗播放'));
    await tester.pumpAndSettle();

    expect(entered, isTrue);
  });
}
