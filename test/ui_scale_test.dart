import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:apexduanju/app.dart';
import 'package:apexduanju/app_state/ui_scale.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/player/orientation_policy.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/settings_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/ui_scale_scope.dart';
import 'package:apexduanju/widgets/tv_text_field.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    uiScaleOptionNotifier.value = UiScaleOption.system;
  });

  test('界面缩放档位解析、默认值与倍数', () {
    expect(UiScaleOption.parse(null), UiScaleOption.system);
    expect(UiScaleOption.parse('bogus'), UiScaleOption.system);
    expect(UiScaleOption.parse('115'), UiScaleOption.scale115);
    expect(UiScaleOption.parse('150'), UiScaleOption.scale150);
    expect(UiScaleOption.scale100.factor, 1.0);
    expect(UiScaleOption.scale115.factor, 1.15);
    expect(UiScaleOption.scale130.factor, 1.30);
    expect(UiScaleOption.scale150.factor, 1.50);
  });

  test('loadUiScale 恢复落盘档位，saveUiScale 写入并立即生效', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'ui.scale.v1': '115',
    });
    await loadUiScale();
    expect(uiScaleOptionNotifier.value, UiScaleOption.scale115);

    await saveUiScale(UiScaleOption.scale150);
    expect(uiScaleOptionNotifier.value, UiScaleOption.scale150);
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('ui.scale.v1'), '150');
  });

  testWidgets('UiScaleScope 缩小逻辑视口、放大绘制并保持点击命中', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1300, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    Size? seenSize;
    double? seenDpr;
    int taps = 0;
    const Key boxKey = Key('ui-scale-tap-target');
    await tester.pumpWidget(
      MaterialApp(
        builder: (BuildContext context, Widget? child) =>
            UiScaleScope(scale: 1.3, child: child!),
        home: Builder(
          builder: (BuildContext context) {
            seenSize = MediaQuery.sizeOf(context);
            seenDpr = MediaQuery.devicePixelRatioOf(context);
            return Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: GestureDetector(
                  key: boxKey,
                  behavior: HitTestBehavior.opaque,
                  onTap: () => taps += 1,
                  child: const SizedBox(width: 200, height: 100),
                ),
              ),
            );
          },
        ),
      ),
    );
    await tester.pump();

    expect(seenSize!.width, closeTo(1300 / 1.3, 0.01));
    expect(seenSize!.height, closeTo(900 / 1.3, 0.01));
    expect(seenDpr, closeTo(1.3, 0.001));

    // 200×100 的控件经 1.3 倍缩放后，绘制边界应为 260×130。
    final RenderBox control = tester.renderObject<RenderBox>(
      find.byKey(boxKey),
    );
    final Rect drawn = Rect.fromPoints(
      control.localToGlobal(Offset.zero),
      control.localToGlobal(control.size.bottomRight(Offset.zero)),
    );
    expect(drawn.left, closeTo(0, 0.01));
    expect(drawn.top, closeTo(0, 0.01));
    expect(drawn.width, closeTo(260, 0.01));
    expect(drawn.height, closeTo(130, 0.01));

    // 落在放大后的区域（如 240,120）命中；该点在未缩放控件 200×100 之外，
    // 若只改 MediaQuery 而未真正放大绘制，这里不会触发点击。
    await tester.tapAt(const Offset(240, 120));
    expect(taps, 1);
    // 超出放大后的边界（260×130）则不应命中。
    await tester.tapAt(const Offset(280, 150));
    expect(taps, 1);
  });

  testWidgets('设置页可选界面缩放档位并落盘', (WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            MockPlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('界面缩放'), findsOneWidget);
    await tester.tap(find.text('界面缩放'));
    await tester.pumpAndSettle();

    expect(find.text('130%'), findsOneWidget);
    await tester.tap(find.text('130%'));
    await tester.pumpAndSettle();

    expect(uiScaleOptionNotifier.value, UiScaleOption.scale130);
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('ui.scale.v1'), '130');
  }, skip: !uiScaleSupported);

  for (final scenario in <({double scale, bool atEdge})>[
    (scale: 1.0, atEdge: false),
    (scale: 1.15, atEdge: false),
    (scale: 1.3, atEdge: false),
    (scale: 1.5, atEdge: false),
    (scale: 1.5, atEdge: true),
  ]) {
    final double scale = scenario.scale;
    testWidgets('缩放 $scale、窗口边缘 ${scenario.atEdge} 时右键菜单定位并可全选', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1500, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controller = TextEditingController(text: '用于检查右键菜单的文字');
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.windows),
          builder: (context, child) =>
              UiScaleScope(scale: scale, child: child!),
          home: Scaffold(
            body: Stack(
              children: <Widget>[
                Positioned(
                  left: scenario.atEdge ? 1500 / scale - 250 : 100,
                  top: scenario.atEdge ? 1000 / scale - 50 : 100,
                  width: 240,
                  child: TvTextField(controller: controller),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Offset click = scenario.atEdge
          ? Offset(1500 - 20 * scale, 1000 - 30 * scale)
          : Offset(200 * scale, 120 * scale);
      await tester.tapAt(
        click,
        buttons: kSecondaryMouseButton,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();

      final Finder menu = find.descendant(
        of: find.byType(DesktopTextSelectionToolbar),
        matching: find.byType(Material),
      );
      final Rect menuRect = tester.getRect(menu.first);
      final Offset expected = scenario.atEdge
          ? Offset(
              1500 - menuRect.width - 8 * scale,
              1000 - menuRect.height - 8 * scale,
            )
          : click;
      expect(menuRect.left, closeTo(expected.dx, 0.01));
      expect(menuRect.top, closeTo(expected.dy, 0.01));
      expect(menuRect.width, closeTo(222 * scale, 0.01));

      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      expect(
        controller.selection,
        TextSelection(baseOffset: 0, extentOffset: controller.text.length),
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('150% 缩放时选中文字的菜单仍在选区旁', (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final controller = TextEditingController(text: '检查选区');
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.windows),
        builder: (context, child) => UiScaleScope(scale: 1.5, child: child!),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.only(left: 100, top: 100),
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 300,
                child: TvTextField(controller: controller),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(TextField));
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
    await tester.pump();
    final EditableTextState state = tester.state(find.byType(EditableText));
    final editable = state.renderEditable;
    final Rect selection = editable.getRectForComposingRange(
      const TextRange(start: 0, end: 2),
    )!;
    final Offset expected = editable.localToGlobal(selection.topCenter);
    expect(state.showToolbar(), isTrue);
    await tester.pumpAndSettle();
    final Finder menu = find.descendant(
      of: find.byType(DesktopTextSelectionToolbar),
      matching: find.byType(Material),
    );
    final Rect rect = tester.getRect(menu.first);
    expect(rect.left, closeTo(expected.dx, 0.01));
    expect(rect.top, closeTo(expected.dy, 0.01));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('缩放时键盘遮挡和安全边距保持实际显示大小', (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    MediaQueryData? scaledMedia;

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            padding: const EdgeInsets.fromLTRB(30, 60, 15, 0),
            viewPadding: const EdgeInsets.fromLTRB(30, 60, 15, 45),
            viewInsets: const EdgeInsets.only(bottom: 300),
            systemGestureInsets: const EdgeInsets.only(left: 24, right: 18),
          ),
          child: UiScaleScope(scale: 1.5, child: child!),
        ),
        home: Builder(
          builder: (context) {
            scaledMedia = MediaQuery.of(context);
            return const SizedBox.expand();
          },
        ),
      ),
    );

    expect(scaledMedia!.padding, const EdgeInsets.fromLTRB(20, 40, 10, 0));
    expect(scaledMedia!.viewPadding, const EdgeInsets.fromLTRB(20, 40, 10, 30));
    expect(scaledMedia!.viewInsets.bottom * 1.5, 300);
    expect(
      scaledMedia!.systemGestureInsets,
      const EdgeInsets.only(left: 16, right: 12),
    );
  });

  testWidgets('根应用切换缩放保留页面、弹层和上游方向策略', (tester) async {
    tester.view.physicalSize = const Size(1500, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            MockPlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: const ApexApp(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.byType(OrientationPolicyScope), findsOneWidget);
    expect(find.byType(UiScaleScope), findsOneWidget);

    final NavigatorState navigator = tester.state(find.byType(Navigator).first);
    navigator.push<void>(
      MaterialPageRoute<void>(builder: (_) => const _ScaleProbePage()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('计数 0'));
    await tester.pump();
    await tester.tap(find.text('打开弹层'));
    await tester.pumpAndSettle();

    for (final option in [UiScaleOption.scale150, UiScaleOption.scale100]) {
      await saveUiScale(option);
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(Navigator).first), same(navigator));
      expect(find.text('缩放中的弹层'), findsOneWidget);
      expect(find.byType(OrientationPolicyScope), findsOneWidget);
      expect(find.byType(UiScaleScope), findsOneWidget);
    }

    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('计数 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  }, skip: !uiScaleSupported);
}

class _ScaleProbePage extends StatefulWidget {
  const _ScaleProbePage();

  @override
  State<_ScaleProbePage> createState() => _ScaleProbePageState();
}

class _ScaleProbePageState extends State<_ScaleProbePage> {
  int _count = 0;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Column(
      children: [
        TextButton(
          onPressed: () => setState(() => _count++),
          child: Text('计数 $_count'),
        ),
        TextButton(
          onPressed: () => showDialog<void>(
            context: context,
            builder: (_) => const AlertDialog(content: Text('缩放中的弹层')),
          ),
          child: const Text('打开弹层'),
        ),
      ],
    ),
  );
}
