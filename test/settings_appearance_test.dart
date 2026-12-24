import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:apexduanju/app_state/appearance.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/settings_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/pill_segmented_control.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    appearanceMode.value = ThemeMode.system;
  });

  Future<void> pumpSettings(WidgetTester tester) async {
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
  }

  Finder appearanceTile() => find.ancestor(
    of: find.text('外观模式'),
    matching: find.byType(InkWell),
  );

  PillSegmentedControl control(WidgetTester tester) =>
      tester.widget<PillSegmentedControl>(
        find.descendant(
          of: appearanceTile(),
          matching: find.byType(PillSegmentedControl),
        ),
      );

  testWidgets('外观模式是三段胶囊，默认选中跟随系统', (tester) async {
    await pumpSettings(tester);
    expect(find.text('外观模式'), findsOneWidget);
    // 旧说法「夜间模式」不应再出现。
    expect(find.text('夜间模式'), findsNothing);
    expect(control(tester).labels, <String>['跟随系统', '浅色模式', '深色模式']);
    expect(control(tester).selectedIndex, 0);
  });

  testWidgets('点深色模式段切到深色并落盘，再点浅色模式段切回', (tester) async {
    await pumpSettings(tester);
    await tester.tap(
      find.descendant(of: appearanceTile(), matching: find.text('深色模式')),
    );
    await tester.pumpAndSettle();
    expect(appearanceMode.value, ThemeMode.dark);
    expect(control(tester).selectedIndex, 2);
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('appearance.mode'), 'dark');

    await tester.tap(
      find.descendant(of: appearanceTile(), matching: find.text('浅色模式')),
    );
    await tester.pumpAndSettle();
    expect(appearanceMode.value, ThemeMode.light);
    expect(control(tester).selectedIndex, 1);
    expect(prefs.getString('appearance.mode'), 'light');

    await tester.tap(
      find.descendant(of: appearanceTile(), matching: find.text('跟随系统')),
    );
    await tester.pumpAndSettle();
    expect(appearanceMode.value, ThemeMode.system);
    expect(control(tester).selectedIndex, 0);
  });
}
