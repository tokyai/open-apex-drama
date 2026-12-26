import 'package:apexduanju/theme/app_theme.dart';
import 'package:apexduanju/widgets/update_channel_guide.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 电视 1080p（物理 1920×1080、dpr 2.0）逻辑高度只有 540，
/// 通道引导弹窗内容在该高度下溢出 25px，底部的「稍后再说」按钮被盖住。
void main() {
  testWidgets('960×540 逻辑尺寸弹宽窗引导不溢出且底部按钮可见', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showUpdateChannelGuide(context),
                child: const Text('打开引导'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('打开引导'));
    await tester.pumpAndSettle();

    // 无 RenderFlex 溢出异常。
    expect(tester.takeException(), isNull);

    // 「稍后再说」按钮完整落在 540 高的逻辑视口内（不靠滚动才能看见）。
    final Finder postpone = find.byKey(
      const ValueKey<String>('channel-guide-postpone'),
    );
    expect(postpone, findsOneWidget);
    final Rect rect = tester.getRect(postpone);
    expect(rect.bottom, lessThanOrEqualTo(540));
    expect(find.text('之后可随时在 设置 → 更新通道 里切换'), findsOneWidget);
    final Rect hintRect = tester.getRect(
      find.text('之后可随时在 设置 → 更新通道 里切换'),
    );
    expect(hintRect.bottom, lessThanOrEqualTo(540));
  });
}
