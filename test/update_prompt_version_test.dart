// 作者 SHIXIAOYANG，2026/12/21。
import 'package:apexduanju/app_state/update_channel_prefs.dart';
import 'package:apexduanju/services/update_prompt.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 模拟升级前缓存的可用版本，以及之后刷新得到的下一版，避免测试依赖网络。
void _cacheRelease(UpdateChannel channel, String version) {
  final prerelease = channel == UpdateChannel.prerelease;
  final suffix = prerelease ? '.prerelease' : '';
  SharedPreferences.setMockInitialValues(<String, Object>{
    'update.checkedAt$suffix': DateTime.now().millisecondsSinceEpoch,
    'update.version$suffix': version,
    'update.downloadUrl$suffix':
        'https://github.com/Sxuan-Coder/open-apex-drama/releases/tag/v$version',
    'update.isPrerelease$suffix': prerelease,
  });
}

void main() {
  for (final channel in UpdateChannel.values) {
    testWidgets('${channel.label}：启动时已安装的版本不再提示，下一版仍会弹窗', (tester) async {
      const current = '1.10.3';
      const next = '1.10.4';
      updateChannelNotifier.value = channel;
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final context = tester.element(find.byType(Scaffold));

      _cacheRelease(channel, current);
      final same = UpdatePrompt.check(
        context,
        currentVersion: current,
        silent: true,
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(await same, isFalse);

      _cacheRelease(channel, next);
      final newer = UpdatePrompt.check(
        context,
        currentVersion: current,
        silent: true,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('发现新版本 v$next'), findsOneWidget);
      await tester.tap(find.text('稍后'));
      await tester.pumpAndSettle();
      expect(await newer, isTrue);
    });
  }
}
