import 'package:apexduanju/player/screen_rotation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// ScreenRotationScope 的 MediaQuery 转置：size 恒转置；
/// rotateInsets（安卓伪横屏）时 padding/viewPadding/viewInsets 跟着
/// 直角四元轮转（顺时针：左←上、上←右、右←下、下←左），
/// 且窗口本身已横屏（个别机型忽略竖屏锁）时不再转第二次。
void main() {
  tearDown(() {
    screenRotationTurns.value = 0;
  });

  /// 在显式 MediaQuery 下挂 scope，捕获子树里实际看到的 MediaQueryData。
  Future<MediaQueryData> pumpCaptured(
    WidgetTester tester, {
    required int turns,
    required bool rotateInsets,
    required Size size,
    EdgeInsets padding = const EdgeInsets.fromLTRB(10, 20, 30, 40),
  }) async {
    screenRotationTurns.value = turns;
    MediaQueryData? captured;
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: size,
          padding: padding,
          viewPadding: padding,
          // 键盘避让：底部 300，给 viewInsets 轮转一个独立可辨的值。
          viewInsets: const EdgeInsets.only(bottom: 300),
        ),
        child: ScreenRotationScope(
          rotateInsets: rotateInsets,
          child: Builder(
            builder: (BuildContext context) {
              captured = MediaQuery.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pump();
    return captured!;
  }

  testWidgets('顺时针 90°：size 转置，padding 按直角轮转', (tester) async {
    final MediaQueryData data = await pumpCaptured(
      tester,
      turns: 1,
      rotateInsets: true,
      size: const Size(400, 800),
    );
    expect(find.byType(RotatedBox), findsOneWidget);
    expect(data.size, const Size(800, 400));
    // 顺时针四元轮转：左=原上(20)，上=原右(30)，右=原下(40)，下=原左(10)。
    expect(data.padding, const EdgeInsets.fromLTRB(20, 30, 40, 10));
    expect(data.viewPadding, const EdgeInsets.fromLTRB(20, 30, 40, 10));
    // viewInsets 底部 300 顺时针轮转到右缘。
    expect(data.viewInsets, const EdgeInsets.fromLTRB(0, 0, 300, 0));
  });

  testWidgets('逆时针 90°：padding 反向轮转', (tester) async {
    final MediaQueryData data = await pumpCaptured(
      tester,
      turns: 3,
      rotateInsets: true,
      size: const Size(400, 800),
    );
    expect(data.size, const Size(800, 400));
    // 逆时针四元轮转：左=原下(40)，上=原左(10)，右=原上(20)，下=原右(30)。
    expect(data.padding, const EdgeInsets.fromLTRB(40, 10, 20, 30));
    expect(data.viewPadding, const EdgeInsets.fromLTRB(40, 10, 20, 30));
    // viewInsets 底部 300 逆时针轮转到左缘。
    expect(data.viewInsets, const EdgeInsets.fromLTRB(300, 0, 0, 0));
  });

  testWidgets('桌面模式（rotateInsets=false）：只转 size，padding 不动', (
    tester,
  ) async {
    final MediaQueryData data = await pumpCaptured(
      tester,
      turns: 1,
      rotateInsets: false,
      size: const Size(400, 800),
    );
    expect(find.byType(RotatedBox), findsOneWidget);
    expect(data.size, const Size(800, 400));
    expect(data.padding, const EdgeInsets.fromLTRB(10, 20, 30, 40));
    expect(data.viewInsets, const EdgeInsets.only(bottom: 300));
  });

  testWidgets('安卓模式窗口已横屏：不二次旋转，size/padding 原样', (
    tester,
  ) async {
    final MediaQueryData data = await pumpCaptured(
      tester,
      turns: 1,
      rotateInsets: true,
      size: const Size(800, 400),
    );
    expect(find.byType(RotatedBox), findsNothing);
    expect(data.size, const Size(800, 400));
    expect(data.padding, const EdgeInsets.fromLTRB(10, 20, 30, 40));
  });

  testWidgets('turns=0：原样透传', (tester) async {
    final MediaQueryData data = await pumpCaptured(
      tester,
      turns: 0,
      rotateInsets: true,
      size: const Size(400, 800),
    );
    expect(find.byType(RotatedBox), findsNothing);
    expect(data.size, const Size(400, 800));
    expect(data.padding, const EdgeInsets.fromLTRB(10, 20, 30, 40));
  });
}
