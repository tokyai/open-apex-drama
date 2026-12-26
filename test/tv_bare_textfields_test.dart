import 'package:apexduanju/app_state/profile.dart';
import 'package:apexduanju/app_state/tv_prefs.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/profile_screen.dart';
import 'package:apexduanju/services/dlna/dlna_manual.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/cast_manual_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 电视遥控模式下，手动添加电视与编辑昵称两个弹窗的输入框原先是裸
/// TextField：光聚焦不弹键盘、按确定键也没反应（与 issue #166 同根）。
/// 打开弹窗（autofocus 落焦）时就应强制调起系统输入法；非遥控模式不调起。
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

  Future<void> pumpManualDialog(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: ManualDeviceDialog(
          probe: ManualDeviceProbe(fetch: (_) async => null),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> pumpProfileAndOpenNicknameSheet(
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(
            MockCatalogRepository(),
          ),
          playbackRepositoryProvider.overrideWithValue(
            MockPlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          home: Scaffold(
            body: ProfileScreen(
              onOpenFollowing: (_) {},
              onOpenCategory: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    await tester.tap(find.text(profileNotifier.value.nickname));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
  }

  testWidgets('遥控模式：手动添加电视弹窗打开即调起系统键盘', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = true;

    await pumpManualDialog(tester);

    expect(find.byType(TextField), findsOneWidget);
    expect(calls, contains('showKeyboard'));
  });

  testWidgets('遥控模式：编辑昵称弹窗打开即调起系统键盘', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = true;

    await pumpProfileAndOpenNicknameSheet(tester);

    expect(find.byType(TextField), findsOneWidget);
    expect(calls, contains('showKeyboard'));
  });

  testWidgets('遥控模式：已聚焦时按确定键再次调起系统键盘', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = true;
    await pumpManualDialog(tester);
    calls.clear();

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();

    expect(calls, contains('showKeyboard'));
  });

  testWidgets('非遥控模式：弹窗打开不调起系统键盘', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = false;

    await pumpManualDialog(tester);

    expect(calls, isNot(contains('showKeyboard')));
  });
}
