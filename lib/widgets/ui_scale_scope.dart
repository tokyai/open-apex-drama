import 'package:flutter/material.dart';

/// 桌面端应用内界面缩放：把整个 App 子树按 [scale] 等比放大。
///
/// 位置在 `MaterialApp.builder` 里、`FocusRingOverlay` 内侧（Navigator 之上）：
/// 所有路由、对话框、底部弹层都跟着一起缩放；焦点描边层仍在缩放外侧，
/// 它用全局坐标绘制，跟随缩放后的控件位置。
///
/// 做法是把可用窗口尺寸除以缩放比得到逻辑视口，用 [MediaQuery] 发布缩小后的
/// 逻辑尺寸，再用 [FittedBox] 放大回物理窗口。布局断点、点击命中与文字都会
/// 一致放大，而不是只放大字号。
///
/// 即使 [scale] 为 1.0 也保持同一棵包装树，切换档位时 Navigator 的 Element
/// 不会被换掉，当前页面、弹层与播放状态都不会因为改缩放而重置。
class UiScaleScope extends StatelessWidget {
  const UiScaleScope({super.key, required this.scale, required this.child});

  final double scale;
  final Widget child;

  /// 输入框菜单的锚点由 Flutter 按全局坐标提供，需要换到根弹层的坐标。
  /// 所有输入框共用此入口，菜单本身仍随界面等比缩放。
  static Widget buildTextContextMenu(
    BuildContext context,
    EditableTextState editableTextState,
  ) {
    if (SystemContextMenu.isSupportedByField(editableTextState)) {
      return SystemContextMenu.editableText(
        editableTextState: editableTextState,
      );
    }
    if (context.findAncestorWidgetOfExactType<UiScaleScope>() == null) {
      return AdaptiveTextSelectionToolbar.editableText(
        editableTextState: editableTextState,
      );
    }
    final RenderBox overlay =
        Overlay.of(
              editableTextState.context,
              rootOverlay: true,
            ).context.findRenderObject()!
            as RenderBox;
    final editable = editableTextState.renderEditable;
    final Offset origin = editable.localToGlobal(Offset.zero);
    final Offset? secondaryTap = editable.lastSecondaryTapDownPosition;
    final TextSelectionToolbarAnchors anchors;
    if (secondaryTap != null) {
      anchors = TextSelectionToolbarAnchors(
        primaryAnchor: overlay.globalToLocal(secondaryTap),
      );
    } else {
      final points = editable.getEndpointsForSelection(
        editableTextState.textEditingValue.selection,
      );
      final heights = editableTextState.getGlyphHeights();
      final bool multiline =
          points.last.point.dy - points.first.point.dy >
          heights.endGlyphHeight / 2;
      final double x = multiline
          ? editable.size.width / 2
          : (points.first.point.dx + points.last.point.dx) / 2;
      Offset selectionAnchor(double y) => overlay.globalToLocal(
        editable.localToGlobal(Offset(x, y.clamp(0.0, editable.size.height))),
      );
      anchors = TextSelectionToolbarAnchors(
        primaryAnchor: selectionAnchor(
          points.first.point.dy - heights.startGlyphHeight,
        ),
        secondaryAnchor: selectionAnchor(points.last.point.dy),
      );
    }
    // Flutter 的菜单跟随层会减去输入框的全局原点，缩放后产生额外偏移。
    // 抵消这层变换，让菜单按根弹层坐标定位，并按整个窗口做边缘避让。
    return Transform(
      transform: Matrix4.translationValues(origin.dx, origin.dy, 0)
        ..multiply(Matrix4.inverted(editable.getTransformTo(overlay))),
      child: AdaptiveTextSelectionToolbar.buttonItems(
        buttonItems: editableTextState.contextMenuButtonItems,
        anchors: anchors,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final double effectiveScale = scale > 0 ? scale : 1.0;
    final MediaQueryData media = MediaQuery.of(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        final double height = constraints.maxHeight;
        if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
          return child;
        }
        final double logicalWidth = width / effectiveScale;
        final double logicalHeight = height / effectiveScale;
        return SizedBox(
          width: width,
          height: height,
          child: FittedBox(
            fit: BoxFit.contain,
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: logicalWidth,
              height: logicalHeight,
              child: MediaQuery(
                data: media.copyWith(
                  size: Size(logicalWidth, logicalHeight),
                  // 边距也要换到缩小后的逻辑坐标，避免整体放大后重复避让。
                  padding: media.padding / effectiveScale,
                  viewPadding: media.viewPadding / effectiveScale,
                  viewInsets: media.viewInsets / effectiveScale,
                  systemGestureInsets:
                      media.systemGestureInsets / effectiveScale,
                  // 逻辑视口缩小后，同样的物理像素对应更多逻辑像素；
                  // 提高 dpr 让封面等按需解码的图片保持清晰。
                  devicePixelRatio: media.devicePixelRatio * effectiveScale,
                ),
                child: child,
              ),
            ),
          ),
        );
      },
    );
  }
}
