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

  Future<void> pumpTvScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: WebDavSyncScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  String? focusedLabel() => FocusManager.instance.primaryFocus?.debugLabel;

  // issue #173：遥控模式下焦点进了输入框后，上下方向键被 EditableText
  // 当成光标移动吃掉，焦点困在框内走不到下一行——只有首尾两行够得着，
  // 中间的账号 / 应用密码永远选不中。必须全程用方向键验证框间移动，
  // 只用 tap 点字段测不出来（#167 的测试正是这么漏的）。
  testWidgets('遥控模式：纯方向键从下方逆行走完四个输入框', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = true;
    await pumpTvScreen(tester);

    // 先往下走到页面下方的单选行区（真实用户从页面顶部下来时先落到这里）。
    for (int i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }
    // 再逐个按上方向键：单选行 → 保存按钮 → 文件夹 → 密码 → 账号 → 服务器。
    final List<String?> visited = <String?>[];
    for (int i = 0; i < 24; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      final String? label = focusedLabel();
      if (visited.isEmpty || visited.last != label) {
        visited.add(label);
      }
      if (label == 'webdav.server') {
        break;
      }
    }
    expect(visited, containsAllInOrder(<String?>[
      'webdav.dir',
      'webdav.password',
      'webdav.username',
      'webdav.server',
    ]));
  });

  testWidgets('遥控模式：已聚焦时按向下方向键逐个移到下一个输入框', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = true;
    await pumpTvScreen(tester);

    // 点一下服务器框定位起点，之后全程只用方向键。
    await tester.tap(find.byType(TextField).at(0));
    await tester.pumpAndSettle();
    expect(focusedLabel(), 'webdav.server');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focusedLabel(), 'webdav.username');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focusedLabel(), 'webdav.password');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(focusedLabel(), 'webdav.dir');
  });

  testWidgets('非遥控模式：输入框内方向键仍是光标移动，不跳焦点', (
    WidgetTester tester,
  ) async {
    tvControlModeNotifier.value = false;
    await pumpTvScreen(tester);

    await tester.tap(find.byType(TextField).at(1));
    await tester.pumpAndSettle();
    expect(focusedLabel(), 'webdav.username');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();

    expect(focusedLabel(), 'webdav.username');
  });
}
