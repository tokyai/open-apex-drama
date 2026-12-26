import 'package:apexduanju/app_state/tv_prefs.dart';
import 'package:apexduanju/screens/webdav_sync_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 安卓电视上聚焦文本框不会自动弹系统键盘（Flutter 隐式调起被压住，
/// issue #135 已在搜索页验证 STRATEGY），WebDAV 页的账号 / 应用密码
/// 等输入框必须在遥控模式下强制调起原生键盘，否则遥控器根本填不了
/// （issue #166）。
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

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: WebDavSyncScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  // 服务器地址是页面上的第一个输入框，账号第二个、应用密码第三个。
  Finder usernameField() => find.byType(TextField).at(1);
  Finder passwordField() => find.byType(TextField).at(2);

  testWidgets('遥控模式：点账号输入框强制调起系统键盘', (WidgetTester tester) async {
    tvControlModeNotifier.value = true;
    await pumpScreen(tester);

    await tester.tap(usernameField());
    await tester.pump();
    await tester.pump();

    expect(calls, contains('showKeyboard'));
  });

  testWidgets('遥控模式：点应用密码输入框强制调起系统键盘', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = true;
    await pumpScreen(tester);

    await tester.tap(passwordField());
    await tester.pump();
    await tester.pump();

    expect(calls, contains('showKeyboard'));
  });

  testWidgets('遥控模式：已聚焦时按确定键再次调起系统键盘', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = true;
    await pumpScreen(tester);

    // 先聚焦账号框（这一步的调起不算数），再按遥控器确定键。
    await tester.tap(usernameField());
    await tester.pumpAndSettle();
    calls.clear();

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();

    expect(calls, contains('showKeyboard'));
  });

  testWidgets('非遥控模式：点输入框不调起系统键盘', (WidgetTester tester) async {
    tvControlModeNotifier.value = false;
    await pumpScreen(tester);

    await tester.tap(usernameField());
    await tester.pumpAndSettle();

    expect(calls, isNot(contains('showKeyboard')));
  });
}
