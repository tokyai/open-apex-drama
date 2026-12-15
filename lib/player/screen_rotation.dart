import 'package:flutter/material.dart';

/// 播放页桌面「旋转画面」的全局状态：0 = 不旋转，1 = 顺时针 90°，
/// 3 = 逆时针 90°。只影响当前会话，不做持久化（配合显示器物理竖放
/// 是临时场景， remembering 反而容易让下一部剧莫名歪着）。
///
/// 旋转必须包在 [MaterialApp.builder] 层、把整个 App 子树（含根
/// Navigator）一起转，而不是只转播放页：播放页的选集 / 清晰度 /
/// 倍速等弹层都走 `showModalBottomSheet` 的根导航器，只转播放页
/// 子树会漏掉它们，弹层会横着出现在物理竖放的屏幕上。播放页此时
/// 铺满全屏，转整个子树在视觉上与只转播放页等价。
final ValueNotifier<int> screenRotationTurns = ValueNotifier<int>(0);

/// 旋转按钮的提示文案：描述「下一步点下去会发生什么」。
String screenRotationTooltip(int turns) {
  switch (turns % 4) {
    case 1:
      return '旋转画面（逆时针）';
    case 3:
      return '还原画面方向';
    default:
      return '旋转画面（顺时针）';
  }
}

/// 包住整个 App：旋转生效时把子树转 [screenRotationTurns] 个直角，
/// 并把 MediaQuery 的尺寸换成转置后的——旋转子树里的布局与
/// `MediaQuery.sizeOf` 的消费方（弹幕区域、进度条、手势分区）要按
/// 「旋转后的虚拟屏幕」取值，否则按窗口原始宽高计算会错位。
class ScreenRotationScope extends StatelessWidget {
  const ScreenRotationScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: screenRotationTurns,
      builder: (BuildContext context, int turns, Widget? rotated) {
        final Widget content = rotated ?? child;
        final int quarter = turns % 4;
        if (quarter == 0) {
          return content;
        }
        final Size size = MediaQuery.sizeOf(context);
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: Size(size.height, size.width),
          ),
          child: RotatedBox(quarterTurns: quarter, child: content),
        );
      },
    );
  }
}
