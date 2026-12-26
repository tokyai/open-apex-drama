import 'package:apexduanju/app_state/boss_key_prefs.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  tearDown(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await loadBossKeyPrefs();
  });

  test('无存档时默认开启老板键且隐藏时自动暂停', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    bossKeyEnabledNotifier.value = false;
    bossAutoStopNotifier.value = false;

    await loadBossKeyPrefs();

    expect(bossKeyEnabledNotifier.value, isTrue);
    expect(bossAutoStopNotifier.value, isTrue);
  });

  test('开关保存后重新加载沿用', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});

    await saveBossKeyEnabled(false);
    await saveBossAutoStop(false);
    bossKeyEnabledNotifier.value = true;
    bossAutoStopNotifier.value = true;
    await loadBossKeyPrefs();

    expect(bossKeyEnabledNotifier.value, isFalse);
    expect(bossAutoStopNotifier.value, isFalse);
  });

  test('默认组合为 Ctrl+Alt+B', () {
    expect(BossKeyCombo.defaultCombo.label, 'Ctrl+Alt+B');
    expect(BossKeyCombo.defaultCombo.activator.control, isTrue);
    expect(BossKeyCombo.defaultCombo.activator.alt, isTrue);
  });

  test('自定义组合保存重载后一致（标签与下发参数）', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    const BossKeyCombo combo = BossKeyCombo(
      key: LogicalKeyboardKey.f5,
      control: true,
      shift: true,
    );

    await saveBossKeyCombo(combo);
    bossKeyComboNotifier.value = BossKeyCombo.defaultCombo;
    await loadBossKeyPrefs();

    expect(bossKeyComboNotifier.value, combo);
    expect(bossKeyComboNotifier.value.label, 'Ctrl+Shift+F5');
    expect(bossKeyComboNotifier.value.channelArguments['keyId'], 0x100000805);
  });

  test('范围外的存档组合回落默认', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'bossKey.combo.v1': '${LogicalKeyboardKey.escape.keyId}|1|0|0|0',
    });

    await loadBossKeyPrefs();

    expect(bossKeyComboNotifier.value, BossKeyCombo.defaultCombo);
  });

  test('已有存档时按存档加载', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'bossKey.enabled.v1': false,
      'bossKey.autoStop.v1': true,
    });

    await loadBossKeyPrefs();

    expect(bossKeyEnabledNotifier.value, isFalse);
    expect(bossAutoStopNotifier.value, isTrue);
  });
}
