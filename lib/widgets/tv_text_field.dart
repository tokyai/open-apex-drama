import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_state/tv_prefs.dart';
import '../services/device_profile.dart';
import 'ui_scale_scope.dart';

/// 电视遥控模式下可正常填写的文本框（issue #166 同根修复）。
///
/// 电视上光聚焦不会弹系统键盘，Flutter 的隐式调起也经常被压住，
/// 必须在焦点变化 / 点击 / 已聚焦按确定键时走原生 SHOW_FORCED
/// （见 [showTvSystemKeyboard] 的说明）。非遥控模式下与普通
/// [TextField] 完全一致。参数只透传本项目实际用到的子集。
class TvTextField extends StatefulWidget {
  const TvTextField({
    super.key,
    required this.controller,
    this.autofocus = false,
    this.enabled = true,
    this.obscureText = false,
    this.keyboardType,
    this.maxLength,
    this.style,
    this.cursorColor,
    this.decoration,
    this.onTap,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final bool autofocus;
  final bool enabled;
  final bool obscureText;
  final TextInputType? keyboardType;
  final int? maxLength;
  final TextStyle? style;
  final Color? cursorColor;
  final InputDecoration? decoration;
  final VoidCallback? onTap;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  State<TvTextField> createState() => _TvTextFieldState();
}

class _TvTextFieldState extends State<TvTextField>
    with WidgetsBindingObserver {
  final FocusNode _focusNode = FocusNode(debugLabel: 'tvTextField');

  /// 系统输入法当前是否弹着：弹着时确定键归输入法、焦点变化也不再重复调起。
  bool _imeVisible = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusNode.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    if (!tvControlModeNotifier.value || !_focusNode.hasFocus || _imeVisible) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _focusNode.hasFocus) {
        unawaited(showTvSystemKeyboard());
      }
    });
  }

  /// 输入框已聚焦时按遥控器「确定」键再调起：此时焦点没变、Tap 不会
  /// 重发，确定键事件冒泡到外层这里接住。输入法已弹着时放行。
  ///
  /// 上 / 下方向键改成移动焦点（issue #173）：不拦的话会被输入框当成
  /// 光标移动消费掉，焦点走不到相邻控件。方向键不受输入法弹着状态
  /// 影响——单行框里上下本来就没有光标用途。
  KeyEventResult _handleConfirmKey(FocusNode node, KeyEvent event) {
    if (!tvControlModeNotifier.value) {
      return KeyEventResult.ignored;
    }
    if (moveFocusOnTvArrowKey(node, event)) {
      return KeyEventResult.handled;
    }
    if (_imeVisible) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final LogicalKeyboardKey key = event.logicalKey;
    if (key != LogicalKeyboardKey.select &&
        key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    unawaited(showTvSystemKeyboard());
    return KeyEventResult.handled;
  }

  void _onTap() {
    widget.onTap?.call();
    if (tvControlModeNotifier.value) {
      unawaited(showTvSystemKeyboard());
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) {
      return;
    }
    final double keyboard = MediaQueryData.fromView(
      WidgetsBinding.instance.platformDispatcher.views.first,
    ).viewInsets.bottom / MediaQuery.of(context).devicePixelRatio;
    _imeVisible = keyboard > 0;
  }

  @override
  Widget build(BuildContext context) {
    // 外层 Focus 只接确定键冒泡（电视调起输入法），自己不请求焦点。
    return Focus(
      canRequestFocus: false,
      onKeyEvent: _handleConfirmKey,
      child: TextField(
        contextMenuBuilder: UiScaleScope.buildTextContextMenu,
        controller: widget.controller,
        focusNode: _focusNode,
        autofocus: widget.autofocus,
        enabled: widget.enabled,
        obscureText: widget.obscureText,
        keyboardType: widget.keyboardType,
        maxLength: widget.maxLength,
        style: widget.style,
        cursorColor: widget.cursorColor,
        decoration: widget.decoration,
        onTap: _onTap,
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
      ),
    );
  }
}
