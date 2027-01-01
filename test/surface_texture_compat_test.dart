import 'package:apexduanju/app_state/playback_prefs.dart';
import 'package:apexduanju/screens/playback_settings_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    surfaceTextureCompatNotifier.value = false;
  });

  Future<bool> alwaysKnownDevice() async => true;
  Future<bool> neverKnownDevice() async => false;

  test('从未选过且命中问题设备时自动开启并落盘', () async {
    await loadPlaybackPrefs();
    expect(surfaceTextureCompatNotifier.value, isFalse);

    await autoEnableSurfaceTextureCompatIfNeeded(
      knownDeviceDetector: alwaysKnownDevice,
    );

    expect(surfaceTextureCompatNotifier.value, isTrue);
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('playback.surfaceTextureCompat.v1'), isTrue);
  });

  test('未命中问题设备时不自动开启', () async {
    await loadPlaybackPrefs();

    await autoEnableSurfaceTextureCompatIfNeeded(
      knownDeviceDetector: neverKnownDevice,
    );

    expect(surfaceTextureCompatNotifier.value, isFalse);
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('playback.surfaceTextureCompat.v1'), isNull);
  });

  test('用户手动关过后自动探测不再覆盖', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'playback.surfaceTextureCompat.v1': false,
    });
    await loadPlaybackPrefs();

    await autoEnableSurfaceTextureCompatIfNeeded(
      knownDeviceDetector: alwaysKnownDevice,
    );

    expect(surfaceTextureCompatNotifier.value, isFalse);
  });

  test('脏值回落默认且不算已选过，仍可被探测自动开启', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'playback.surfaceTextureCompat.v1': 'yes',
    });
    await loadPlaybackPrefs();
    expect(surfaceTextureCompatNotifier.value, isFalse);

    await autoEnableSurfaceTextureCompatIfNeeded(
      knownDeviceDetector: alwaysKnownDevice,
    );

    expect(surfaceTextureCompatNotifier.value, isTrue);
  });

  testWidgets('播放设置里可手动开启兼容输出并落盘', (
    WidgetTester tester,
  ) async {
    await loadPlaybackPrefs();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: const PlaybackSettingsScreen(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('视频兼容输出'), findsOneWidget);
    final Finder tileSwitch = find.descendant(
      of: find.ancestor(
        of: find.text('视频兼容输出'),
        matching: find.byType(Row),
      ),
      matching: find.byType(Switch),
    );
    // 播放习惯选项增多后，开关可能已构建但仍在首屏下方。
    await tester.ensureVisible(tileSwitch);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(tileSwitch).value, isFalse);
    await tester.tap(tileSwitch);
    await tester.pumpAndSettle();

    expect(tester.widget<Switch>(tileSwitch).value, isTrue);
    expect(surfaceTextureCompatNotifier.value, isTrue);
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('playback.surfaceTextureCompat.v1'), isTrue);
  });
}
