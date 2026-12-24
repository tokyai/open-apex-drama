import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:apexduanju/app_state/update_channel_prefs.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/settings_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/pill_segmented_control.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    updateChannelNotifier.value = UpdateChannel.prerelease;
    updateChannelChosenNotifier.value = false;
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
          home: const SettingsScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder channelTile() => find.ancestor(
    of: find.text('更新通道'),
    matching: find.byType(InkWell),
  );

  Future<void> scrollToChannelTile(WidgetTester tester) async {
    await tester.scrollUntilVisible(
      find.text('更新通道'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  testWidgets('更新通道是胶囊分段，两项都在行内，默认选中预发布', (
    WidgetTester tester,
  ) async {
    await pumpSettings(tester);
    await scrollToChannelTile(tester);
    expect(find.text('更新通道'), findsOneWidget);
    final Finder control = find.descendant(
      of: channelTile(),
      matching: find.byType(PillSegmentedControl),
    );
    expect(control, findsOneWidget);
    final PillSegmentedControl widget =
        tester.widget<PillSegmentedControl>(control);
    expect(widget.labels, <String>['稳定', '预发布']);
    expect(widget.selectedIndex, 1);
    expect(
      find.descendant(
        of: channelTile(),
        matching: find.byIcon(Icons.chevron_right_rounded),
      ),
      findsNothing,
    );
  });

  testWidgets('点稳定段后 notifier 更新且落盘为已选', (
    WidgetTester tester,
  ) async {
    await pumpSettings(tester);
    await scrollToChannelTile(tester);
    await tester.tap(
      find.descendant(of: channelTile(), matching: find.text('稳定')),
    );
    await tester.pumpAndSettle();
    expect(updateChannelNotifier.value, UpdateChannel.stable);
    expect(updateChannelChosenNotifier.value, isTrue);
    final PillSegmentedControl widget = tester.widget<PillSegmentedControl>(
      find.descendant(
        of: channelTile(),
        matching: find.byType(PillSegmentedControl),
      ),
    );
    expect(widget.selectedIndex, 0);

    await tester.tap(
      find.descendant(of: channelTile(), matching: find.text('预发布')),
    );
    await tester.pumpAndSettle();
    expect(updateChannelNotifier.value, UpdateChannel.prerelease);
  });
}
