import 'package:apexduanju/screens/webdav_sync_screen.dart';
import 'package:apexduanju/services/webdav_transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 服务器地址指向局域网之外却用明文 HTTP 时，输入框下方常驻风险提示。
void main() {
  Future<void> pumpScreen(WidgetTester tester, String serverUrl) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'webdav.server.v1': serverUrl,
    });
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: const WebDavSyncScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder hint() => find.text(plaintextHttpWarning('http://dav.example.com')!);

  testWidgets('已保存的公网明文地址：进入页面就能看到提示', (WidgetTester tester) async {
    await pumpScreen(tester, 'http://dav.example.com/dav/');
    expect(hint(), findsOneWidget);
  });

  testWidgets('局域网明文地址不提示', (WidgetTester tester) async {
    await pumpScreen(tester, 'http://192.168.1.10:5005/dav');
    expect(hint(), findsNothing);
  });

  testWidgets('把地址改成公网明文 HTTP 时提示即时出现，改回 https 后消失', (
    WidgetTester tester,
  ) async {
    await pumpScreen(tester, 'https://dav.jianguoyun.com/dav/');
    expect(hint(), findsNothing);

    // 服务器地址是页面上的第一个输入框。
    final Finder serverField = find.byType(TextField).first;
    await tester.enterText(serverField, 'http://nas.example.com/dav');
    await tester.pumpAndSettle();
    expect(hint(), findsOneWidget);

    await tester.enterText(serverField, 'https://nas.example.com/dav');
    await tester.pumpAndSettle();
    expect(hint(), findsNothing);
  });
}
