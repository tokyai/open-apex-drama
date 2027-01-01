import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:apexduanju/screens/privacy_policy_screen.dart';
import 'package:apexduanju/screens/privacy_settings_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/duo_layout.dart';

/// 隐私设置页「隐私政策」入口与应用内阅读页测试。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> pumpSettings(
    WidgetTester tester, {
    Size size = const Size(390, 844),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: const PrivacySettingsScreen(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('隐私设置页展示隐私政策入口并可进入阅读页', (WidgetTester tester) async {
    await pumpSettings(tester);

    expect(find.text('隐私政策'), findsOneWidget);
    expect(find.text('查看全文'), findsOneWidget);

    await tester.ensureVisible(find.text('隐私政策'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隐私政策'));
    await tester.pumpAndSettle();

    expect(find.byType(PrivacyPolicyScreen), findsOneWidget);
    expect(find.text('生效日期：2026年12月31日'), findsOneWidget);
    expect(find.textContaining('1. 匿名使用统计'), findsOneWidget);
    expect(find.textContaining('2. 本地数据与 WebDAV 同步'), findsOneWidget);
  });

  testWidgets('阅读页各小节与在线入口完整展示', (WidgetTester tester) async {
    await pumpSettings(tester);
    await tester.ensureVisible(find.text('隐私政策'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('隐私政策'));
    await tester.pumpAndSettle();

    for (final String heading in <String>[
      '1. 匿名使用统计（遥测）',
      '2. 本地数据与 WebDAV 同步',
      '3. 第三方服务',
      '4. 数据保留与删除',
      '5. 联系我们与政策更新',
    ]) {
      final Finder item = find.text(heading);
      await tester.scrollUntilVisible(
        item,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(item, findsOneWidget);
    }

    final Finder onlineButton = find.text('在 GitHub 查看在线版本');
    await tester.ensureVisible(onlineButton);
    await tester.pumpAndSettle();
    expect(onlineButton, findsOneWidget);
    // 不实际点击外链按钮：url_launcher 原生通道在测试里未 mock，点击会假死。
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏与宽窗下设置页和阅读页均无溢出异常', (WidgetTester tester) async {
    for (final Size size in <Size>[
      const Size(320, 640),
      const Size(1440, 900),
    ]) {
      await pumpSettings(tester, size: size);
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('隐私政策'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('隐私政策'));
      await tester.pumpAndSettle();
      expect(find.byType(PrivacyPolicyScreen), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('iPhone Duo 竖栏姿态下阅读页避开侧边竖栏且返回键进入竖栏', (
    WidgetTester tester,
  ) async {
    addTearDown(tester.view.reset);
    const double stripWidth = 84;
    for (final Size size in <Size>[
      const Size(466, 678),
      const Size(678, 466),
    ]) {
      const FakeViewPadding insets = FakeViewPadding(
        right: stripWidth,
        bottom: 34,
      );
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = size
        ..padding = insets
        ..viewPadding = insets;

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light,
          home: PrivacyPolicyScreen(key: ValueKey<Size>(size)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AdaptivePage), findsOneWidget);
      expect(find.byType(DuoStrip), findsOneWidget);

      final Finder back = find.byTooltip('返回');
      expect(back, findsOneWidget);
      expect(
        tester.getRect(back).left,
        greaterThanOrEqualTo(size.width - stripWidth),
        reason: 'Duo 竖栏姿态下返回键应放入右侧竖栏且不重复绘制',
      );

      final Rect sectionRect = tester.getRect(
        find.text('1. 匿名使用统计（遥测）'),
      );
      expect(
        sectionRect.right,
        lessThanOrEqualTo(size.width - stripWidth),
        reason: '正文卡片不得伸入侧边竖栏',
      );

      final Finder onlineButton = find.text('在 GitHub 查看在线版本');
      await tester.scrollUntilVisible(
        onlineButton,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(
        tester.getRect(onlineButton).right,
        lessThanOrEqualTo(size.width - stripWidth),
        reason: '在线版本按钮不得伸入侧边竖栏',
      );
      expect(tester.takeException(), isNull);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}
