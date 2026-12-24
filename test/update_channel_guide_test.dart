import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:apexduanju/app_state/update_channel_prefs.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/app_shell.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/update_channel_guide.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    updateChannelNotifier.value = UpdateChannel.prerelease;
    updateChannelChosenNotifier.value = false;
    PackageInfo.setMockInitialValues(
      appName: 'ApexDrama',
      packageName: 'com.example.apexdrama',
      version: '1.10.0',
      buildNumber: '1100',
      buildSignature: '',
    );
  });

  Future<void> pumpGuide(
    WidgetTester tester, {
    required ValueChanged<UpdateChannel> onConfirm,
    required VoidCallback onPostpone,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Scaffold(
          body: UpdateChannelGuide(
            onConfirm: onConfirm,
            onPostpone: onPostpone,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('默认选中预发布，主按钮文案与确认结果正确', (tester) async {
    UpdateChannel? confirmed;
    var postponed = false;
    await pumpGuide(
      tester,
      onConfirm: (UpdateChannel c) => confirmed = c,
      onPostpone: () => postponed = true,
    );
    expect(find.text('保持预发布通道'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('channel-guide-confirm')));
    await tester.pumpAndSettle();
    expect(confirmed, UpdateChannel.prerelease);
    expect(postponed, isFalse);
  });

  testWidgets('点稳定卡后主按钮文案切换为改用稳定通道', (tester) async {
    UpdateChannel? confirmed;
    await pumpGuide(
      tester,
      onConfirm: (UpdateChannel c) => confirmed = c,
      onPostpone: () {},
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('channel-card-stable')),
    );
    await tester.pumpAndSettle();
    expect(find.text('改用稳定通道'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('channel-guide-confirm')));
    await tester.pumpAndSettle();
    expect(confirmed, UpdateChannel.stable);
  });

  testWidgets('点稍后再说走推迟回调', (tester) async {
    var postponed = false;
    await pumpGuide(
      tester,
      onConfirm: (_) {},
      onPostpone: () => postponed = true,
    );
    await tester.tap(
      find.byKey(const ValueKey<String>('channel-guide-postpone')),
    );
    await tester.pumpAndSettle();
    expect(postponed, isTrue);
  });

  Future<void> pumpShell(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dataModeProvider.overrideWith(
            () => DataModeNotifier(initialMode: DataMode.mock),
          ),
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(MockPlaybackRepository()),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          home: const AppShell(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('壳层：从未选过通道且未推迟时首帧后弹引导', (tester) async {
    await loadUpdateChannel();
    await pumpShell(tester);
    expect(find.textContaining('更快一步'), findsOneWidget);
  });

  /// 壳层启动的更新检查有退避重试定时器，测试末尾推进假时钟让其落地，
  /// 避免「Timer is still pending」不变式失败。
  Future<void> flushTimers(WidgetTester tester) async {
    for (int i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 10));
    }
    await tester.pumpAndSettle();
  }

  testWidgets('壳层：1.10.3 不弹通道引导，未选通道也能收到下一版提示', (tester) async {
    PackageInfo.setMockInitialValues(
      appName: 'ApexDrama',
      packageName: 'com.apex.apexduanju',
      version: '1.10.3',
      buildNumber: '203',
      buildSignature: '',
    );
    SharedPreferences.setMockInitialValues(<String, Object>{
      'update.checkedAt.prerelease': DateTime.now().millisecondsSinceEpoch,
      'update.version.prerelease': '1.10.4',
      'update.downloadUrl.prerelease':
          'https://github.com/Sxuan-Coder/open-apex-drama/releases/tag/v1.10.4',
      'update.isPrerelease.prerelease': true,
    });
    await loadUpdateChannel();
    await pumpShell(tester);

    expect(find.byType(UpdateChannelGuide), findsNothing);
    expect(updateChannelChosenNotifier.value, isFalse);
    expect(guidePostponedVersion, isNull);
    expect(find.textContaining('发现新版本 v1.10.4'), findsOneWidget);
    await tester.tap(find.text('稍后'));
    await flushTimers(tester);
  });

  testWidgets('壳层：点稍后再说后同版本不再弹', (tester) async {
    await loadUpdateChannel();
    await pumpShell(tester);
    expect(find.textContaining('更快一步'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey<String>('channel-guide-postpone')),
    );
    await tester.pumpAndSettle();
    expect(guidePostponedVersion, '1.10.0');
    // 同一会话内重建壳层模拟重启：同版本不应再弹。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await pumpShell(tester);
    expect(find.textContaining('更快一步'), findsNothing);
    await flushTimers(tester);
  });

  testWidgets('壳层：已选过通道时不弹引导', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'update.channel.v1': 'stable',
    });
    await loadUpdateChannel();
    await pumpShell(tester);
    expect(find.textContaining('更快一步'), findsNothing);
    await flushTimers(tester);
  });
}
