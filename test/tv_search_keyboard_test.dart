import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:apexduanju/app_state/tv_prefs.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/search_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/app_pill_button.dart';

void main() {
  const MethodChannel channel = MethodChannel('apexduanju/device');
  final List<String> calls = <String>[];

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          calls.add(call.method);
          return true;
        });
  });

  tearDown(() {
    tvControlModeNotifier.value = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  Future<void> pumpSearch(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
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
        child: MaterialApp(
          theme: AppTheme.dark,
          home: const SearchScreen(),
        ),
      ),
    );
    // autofocus 落焦与帧后调起各需一帧；同时推进 mock 热搜的延迟定时器。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
  }

  testWidgets('遥控模式进搜索页显示应用内键盘且无文本框', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = true;

    await pumpSearch(tester);

    expect(find.byType(TextField), findsNothing);
    expect(find.text('A'), findsOneWidget);
    expect(find.text('Z'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(find.widgetWithText(AppPillButton, '搜索'), findsOneWidget);
    // 应用内键盘布局不再走系统输入法强行调起。
    expect(calls, isNot(contains('showKeyboard')));
  });

  testWidgets('按字母键拼出拼音并删掉最后一个字符', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = true;
    await pumpSearch(tester);

    await tester.tap(find.text('A'));
    await tester.pump();
    await tester.tap(find.text('B'));
    await tester.pump();
    expect(find.text('ab'), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pump();
    expect(find.text('ab'), findsNothing);
    expect(find.text('a'), findsOneWidget);
  });

  testWidgets('拼拼音后右侧出现中文联想，点候选词提交搜索', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = true;
    await pumpSearch(tester);

    await tester.tap(find.text('A'));
    await tester.pump();
    await tester.tap(find.text('B'));
    await tester.pump();
    // 防抖 350ms 后联想落地（mock 回显前缀）。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(find.text('ab 短剧'), findsOneWidget);

    await tester.tap(find.text('ab 短剧'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(find.textContaining('「ab 短剧」'), findsWidgets);
  });

  testWidgets('键盘搜索键只把焦点移到首条候选词不直接搜索', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = true;
    await pumpSearch(tester);

    await tester.tap(find.text('A'));
    await tester.pump();
    await tester.tap(find.text('B'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(AppPillButton, '搜索'));
    await tester.pump();

    // 焦点落在第一条候选词上，且没有提交搜索（结果态标题不出现）。
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'search.suggest.first',
    );
    expect(find.textContaining('「ab 短剧」'), findsNothing);
  });

  testWidgets('非遥控模式进搜索页不调起系统键盘', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = false;

    await pumpSearch(tester);

    expect(calls, isNot(contains('showKeyboard')));
  });
}
