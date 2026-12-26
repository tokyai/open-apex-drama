import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state/boss_key_prefs.dart';

/// 打开老板键组合捕获弹窗；返回用户选定的组合，取消返回 null。
///
/// 弹窗内任意按键都会被拦截采集：修饰键先在预览里拼出来，主键落在
/// 支持范围（字母 / 数字 / F1–F12）内才可确认；Esc 取消。
Future<BossKeyCombo?> showBossKeyCaptureDialog(BuildContext context) {
  return showDialog<BossKeyCombo>(
    context: context,
    builder: (BuildContext context) => const _BossKeyCaptureDialog(),
  );
}

class _BossKeyCaptureDialog extends StatefulWidget {
  const _BossKeyCaptureDialog();

  @override
  State<_BossKeyCaptureDialog> createState() => _BossKeyCaptureDialogState();
}

class _BossKeyCaptureDialogState extends State<_BossKeyCaptureDialog> {
  BossKeyCombo? _captured;
  bool _unsupported = false;

  static final Set<LogicalKeyboardKey> _modifierKeys = <LogicalKeyboardKey>{
    LogicalKeyboardKey.control,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.alt,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.shift,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.meta,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
  };

  BossKeyCombo _fromKeyboard(LogicalKeyboardKey key) {
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    return BossKeyCombo(
      key: key,
      control: keyboard.isControlPressed,
      alt: keyboard.isAltPressed,
      shift: keyboard.isShiftPressed,
      meta: keyboard.isMetaPressed,
    );
  }

  String get _previewLabel {
    final BossKeyCombo? captured = _captured;
    if (captured != null) return captured.label;
    final HardwareKeyboard keyboard = HardwareKeyboard.instance;
    final List<String> parts = <String>[
      if (keyboard.isControlPressed) 'Ctrl',
      if (keyboard.isAltPressed) 'Alt',
      if (keyboard.isShiftPressed) 'Shift',
      if (keyboard.isMetaPressed) 'Win/⌘',
    ];
    return parts.isEmpty ? '按下任意组合键…' : '${parts.join('+')}+…';
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        event is KeyDownEvent) {
      Navigator.of(context).pop();
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent) {
      if (_modifierKeys.contains(event.logicalKey)) {
        setState(() {});
        return KeyEventResult.handled;
      }
      if (isSupportedBossKey(event.logicalKey)) {
        setState(() {
          _captured = _fromKeyboard(event.logicalKey);
          _unsupported = false;
        });
      } else {
        setState(() => _unsupported = true);
      }
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent && _modifierKeys.contains(event.logicalKey)) {
      setState(() {});
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final BossKeyCombo current = bossKeyComboNotifier.value;
    return AlertDialog(
      title: const Text('设置老板键组合'),
      content: Focus(
        autofocus: true,
        onKeyEvent: _handleKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              _previewLabel,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            const Text('按下你想用的组合键：支持字母、数字与 F1–F12，修饰键可按住 Ctrl / Alt / Shift / Win（macOS 为 ⌘）。'),
            if (_unsupported) ...<Widget>[
              const SizedBox(height: 8),
              const Text('这个键不能用作老板键，请换字母、数字或 F1–F12。'),
            ],
            const SizedBox(height: 8),
            Text('当前组合：${current.label}'),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () =>
              Navigator.of(context).pop(BossKeyCombo.defaultCombo),
          child: const Text('恢复默认'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _captured == null
              ? null
              : () => Navigator.of(context).pop(_captured),
          child: const Text('使用此组合'),
        ),
      ],
    );
  }
}
