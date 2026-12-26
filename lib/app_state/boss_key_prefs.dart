import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show SingleActivator;
import 'package:shared_preferences/shared_preferences.dart';

/// 老板键偏好（issue #159）：仅桌面端播放页生效。
///
/// 组合键可在设置里自定义（默认 Ctrl+Alt+B，不写死）：播放页内由
/// CallbackShortcuts 响应；Windows / macOS 另把组合下发原生注册系统级
/// 全局热键，窗口隐藏后仍可再按一次恢复。
/// 模式与 playback_prefs.dart 一致——全局 ValueNotifier + 启动加载 +
/// 写入即通知。
final ValueNotifier<bool> bossKeyEnabledNotifier = ValueNotifier<bool>(true);

/// 隐藏时自动暂停：默认开；关掉则隐藏期间声音继续（恢复时也不动播放状态）。
final ValueNotifier<bool> bossAutoStopNotifier = ValueNotifier<bool>(true);

/// 当前老板键组合（默认 Ctrl+Alt+B，设置里可改）。
final ValueNotifier<BossKeyCombo> bossKeyComboNotifier =
    ValueNotifier<BossKeyCombo>(BossKeyCombo.defaultCombo);

const String _kBossKeyEnabledKey = 'bossKey.enabled.v1';
const String _kBossAutoStopKey = 'bossKey.autoStop.v1';
const String _kBossKeyComboKey = 'bossKey.combo.v1';

/// 老板键支持的按键范围：字母、数字、F1–F12。
///
/// 原生全局热键要把逻辑键映射成 Win32 VK / macOS 虚拟键码，这三类各有
/// 稠密的映射表；范围外的键（方向键、标点、Esc…）只能走应用内快捷键，
/// 设置页直接拒绝，避免出现「选了但隐藏后按不回来」的组合。
bool isSupportedBossKey(LogicalKeyboardKey key) {
  final int id = key.keyId;
  if (id >= 0x61 && id <= 0x7A) return true; // a–z
  if (id >= 0x30 && id <= 0x39) return true; // 0–9
  if (id >= 0x100000801 && id <= 0x10000080C) return true; // F1–F12
  return false;
}

/// 支持范围内逻辑键的显示名（大写字母 / 数字 / F1–F12）；
/// 范围外返回 null。
String? bossKeyLabel(LogicalKeyboardKey key) {
  final int id = key.keyId;
  if (id >= 0x61 && id <= 0x7A) {
    return String.fromCharCode(id - 0x20); // a → A
  }
  if (id >= 0x30 && id <= 0x39) return String.fromCharCode(id);
  if (id >= 0x100000801 && id <= 0x10000080C) {
    return 'F${id - 0x100000800}';
  }
  return null;
}

/// 一次老板键组合：一个主键 + 修饰键状态。
///
/// 编码进 SharedPreferences 为 `keyId|c|a|s|m`（各 0/1）；原生注册时
/// 把 keyId 与修饰键下发，Win/macOS 各自映射到 VK / 虚拟键码。
@immutable
class BossKeyCombo {
  const BossKeyCombo({
    required this.key,
    this.control = false,
    this.alt = false,
    this.shift = false,
    this.meta = false,
  });

  /// 默认组合 Ctrl+Alt+B（issue #159 的原始约定，仅作默认值）。
  static const BossKeyCombo defaultCombo = BossKeyCombo(
    key: LogicalKeyboardKey.keyB,
    control: true,
    alt: true,
  );

  final LogicalKeyboardKey key;
  final bool control;
  final bool alt;
  final bool shift;
  final bool meta;

  SingleActivator get activator => SingleActivator(
    key,
    control: control,
    alt: alt,
    shift: shift,
    meta: meta,
  );

  /// 设置页与控制栏按钮共用的展示文案，如 `Ctrl+Alt+B`。
  String get label {
    final List<String> parts = <String>[
      if (control) 'Ctrl',
      if (alt) 'Alt',
      if (shift) 'Shift',
      if (meta) 'Win/⌘',
      bossKeyLabel(key) ?? key.keyLabel,
    ];
    return parts.join('+');
  }

  /// 下发给原生注册全局热键的参数。
  Map<String, Object> get channelArguments => <String, Object>{
    'keyId': key.keyId,
    'control': control,
    'alt': alt,
    'shift': shift,
    'meta': meta,
  };

  String encode() =>
      '${key.keyId}|${control ? 1 : 0}|${alt ? 1 : 0}|'
      '${shift ? 1 : 0}|${meta ? 1 : 0}';

  static BossKeyCombo? tryParse(String? raw) {
    if (raw == null) return null;
    final List<String> parts = raw.split('|');
    if (parts.length != 5) return null;
    final int? keyId = int.tryParse(parts[0]);
    if (keyId == null) return null;
    final LogicalKeyboardKey key = LogicalKeyboardKey(keyId);
    if (!isSupportedBossKey(key)) return null;
    bool flag(int i) => parts[i] == '1';
    return BossKeyCombo(
      key: key,
      control: flag(1),
      alt: flag(2),
      shift: flag(3),
      meta: flag(4),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BossKeyCombo &&
      other.key == key &&
      other.control == control &&
      other.alt == alt &&
      other.shift == shift &&
      other.meta == meta;

  @override
  int get hashCode => Object.hash(key, control, alt, shift, meta);
}

/// 启动时恢复老板键偏好（在 runApp 前调用）。
///
/// SharedPreferences 不可用（widget 测试 / 插件未注册）时降级为默认值。
Future<void> loadBossKeyPrefs() async {
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    bossKeyEnabledNotifier.value = prefs.getBool(_kBossKeyEnabledKey) ?? true;
    bossAutoStopNotifier.value = prefs.getBool(_kBossAutoStopKey) ?? true;
    bossKeyComboNotifier.value =
        BossKeyCombo.tryParse(prefs.getString(_kBossKeyComboKey)) ??
        BossKeyCombo.defaultCombo;
  } catch (_) {
    bossKeyEnabledNotifier.value = true;
    bossAutoStopNotifier.value = true;
    bossKeyComboNotifier.value = BossKeyCombo.defaultCombo;
  }
}

/// 记住老板键总开关（播放页在下次进入时读取；设置页不在播放路由上）。
Future<void> saveBossKeyEnabled(bool enabled) async {
  bossKeyEnabledNotifier.value = enabled;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kBossKeyEnabledKey, enabled);
  } catch (_) {
    // 落盘失败时仍沿用本次选择。
  }
}

/// 记住「隐藏时自动暂停」开关。
Future<void> saveBossAutoStop(bool enabled) async {
  bossAutoStopNotifier.value = enabled;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_kBossAutoStopKey, enabled);
  } catch (_) {
    // 落盘失败时仍沿用本次选择。
  }
}

/// 记住老板键组合（下次进入播放页起生效）。
Future<void> saveBossKeyCombo(BossKeyCombo combo) async {
  bossKeyComboNotifier.value = combo;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kBossKeyComboKey, combo.encode());
  } catch (_) {
    // 落盘失败时仍沿用本次选择。
  }
}
