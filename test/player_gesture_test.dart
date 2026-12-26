import 'package:apexduanju/app_state/playback_prefs.dart';
import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/models/drama.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'support/fake_platform_player.dart';

/// 播放页点击序列回归：单击/双击分离、双击不被拆成两次单击。
///
/// 断言用「锁定入口按钮」（tooltip '锁定控制层'）是否在树上——移动端
/// 横屏/竖屏且控制层可见时渲染，正好可作为控制层可见性的探针。
void main() {
  final Drama drama = mockFeatured.first;
  late FakePlatformPlayer created;

  setUp(() {
    portraitControlsModeNotifier.value = kDefaultPortraitControlsMode;
  });

  // widget 测试里 defaultTargetPlatform 默认就是 android，无需覆盖。

  Future<void> pumpPlayer(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          catalogRepositoryProvider.overrideWithValue(MockCatalogRepository()),
          playbackRepositoryProvider.overrideWithValue(
            MockPlaybackRepository(),
          ),
          rankRepositoryProvider.overrideWithValue(MockRankRepository()),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          home: PlayerScreen(
            drama: drama,
            environment: PlayerEnvironment(
              now: DateTime.now,
              platformPlayerFactory: () {
                created = FakePlatformPlayer();
                return created;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
  }

  Finder lockEntry() => find.byTooltip('锁定控制层');

  /// 控制层可见性探针：读包裹锁定入口的 AnimatedOpacity 实际透明度
  /// （控制层隐藏时控件仍留在树上，只是 opacity=0 且不接收指针）。
  bool controlsVisible(WidgetTester tester) {
    final Finder wrapper = find
        .ancestor(of: lockEntry(), matching: find.byType(AnimatedOpacity))
        .first;
    return tester.widget<AnimatedOpacity>(wrapper).opacity > 0.5;
  }

  testWidgets('横屏单击切换控制栏，320ms 后生效', (WidgetTester tester) async {
    await pumpPlayer(tester, const Size(800, 400));
    await created.play();
    await tester.pump();
    expect(controlsVisible(tester), isTrue);

    await tester.tapAt(const Offset(400, 120));
    // 未过双击窗口前不应立即执行。
    await tester.pump(const Duration(milliseconds: 100));
    expect(controlsVisible(tester), isTrue);
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pumpAndSettle();
    expect(controlsVisible(tester), isFalse);
  });

  testWidgets('横屏双击只切一次，不拆成两次单击', (WidgetTester tester) async {
    await pumpPlayer(tester, const Size(800, 400));
    expect(controlsVisible(tester), isTrue);

    // 两次快速点击（间隔小于 320ms）：应识别为双击，控制栏保持不变。
    await tester.tapAt(const Offset(400, 120));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tapAt(const Offset(400, 120));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(controlsVisible(tester), isTrue);
  });

  testWidgets('竖屏双击不被拆成两次单击（无异常）', (WidgetTester tester) async {
    await pumpPlayer(tester, const Size(400, 800));

    await tester.tapAt(const Offset(200, 260));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tapAt(const Offset(200, 260));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('竖屏默认档单击只显隐控制栏（不暂停档）', (WidgetTester tester) async {
    await pumpPlayer(tester, const Size(400, 800));
    await created.play();
    await tester.pump();
    expect(controlsVisible(tester), isTrue);
    // 非恒显档：右侧操作栏仍居中（top/bottom 均为 0 的全高定位）。
    final Positioned centeredRail = tester.widget<Positioned>(
      find
          .ancestor(
            of: find.byTooltip('播放设置'),
            matching: find.byType(Positioned),
          )
          .first,
    );
    expect(centeredRail.top, 0);
    expect(centeredRail.bottom, 0);

    await tester.tapAt(const Offset(200, 260));
    await tester.pump(const Duration(milliseconds: 100));
    // 仍在双击窗口内，单击尚未生效。
    expect(controlsVisible(tester), isTrue);
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pumpAndSettle();
    // 不暂停档：单击把控制栏收起，而不是「唤出+暂停」后保持可见。
    expect(controlsVisible(tester), isFalse);

    await tester.tapAt(const Offset(200, 260));
    await tester.pump(const Duration(milliseconds: 420));
    await tester.pumpAndSettle();
    expect(controlsVisible(tester), isTrue);
  });

  testWidgets('竖屏单击暂停档：单击后控制栏保持可见', (WidgetTester tester) async {
    portraitControlsModeNotifier.value =
        PortraitControlsMode.pauseWithControls;
    await pumpPlayer(tester, const Size(400, 800));
    await created.play();
    await tester.pump();
    expect(controlsVisible(tester), isTrue);

    await tester.tapAt(const Offset(200, 260));
    await tester.pump(const Duration(milliseconds: 420));
    await tester.pumpAndSettle();
    // 旧档单击=唤出+切播放：控制栏不收起（与不暂停档可区分）。
    expect(controlsVisible(tester), isTrue);
  });

  testWidgets('竖屏常显档：单击切播放/暂停且超过自动隐藏时间仍可见', (
    WidgetTester tester,
  ) async {
    portraitControlsModeNotifier.value =
        PortraitControlsMode.alwaysVisible;
    await pumpPlayer(tester, const Size(400, 800));
    await created.play();
    await tester.pump();

    // 常显档：右侧操作栏贴右下角锚定（不挡画面中心），图标缩小。
    final Positioned bottomRail = tester.widget<Positioned>(
      find
          .ancestor(
            of: find.byTooltip('播放设置'),
            matching: find.byType(Positioned),
          )
          .first,
    );
    expect(bottomRail.top, isNull);
    expect(bottomRail.bottom, 120);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.tune_rounded)).size,
      23,
    );

    // 常显档单击直接切播放状态，不必双击。
    await tester.tapAt(const Offset(200, 260));
    await tester.pump(const Duration(milliseconds: 420));
    await tester.pumpAndSettle();
    expect(created.state.playing, isFalse);
    expect(controlsVisible(tester), isTrue);

    // 恢复播放并超过 2 秒自动隐藏延时仍常显。
    await tester.tapAt(const Offset(200, 260));
    await tester.pump(const Duration(milliseconds: 420));
    await tester.pumpAndSettle();
    expect(created.state.playing, isTrue);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(controlsVisible(tester), isTrue);
  });

  testWidgets('竖屏可锁定控制层并解锁恢复', (WidgetTester tester) async {
    await pumpPlayer(tester, const Size(400, 800));
    await created.play();
    await tester.pump();
    expect(lockEntry(), findsOneWidget);

    await tester.tap(lockEntry());
    await tester.pumpAndSettle();
    expect(controlsVisible(tester), isFalse);
    expect(find.byTooltip('解除锁定'), findsOneWidget);

    await tester.tap(find.byTooltip('解除锁定'));
    await tester.pumpAndSettle();
    expect(controlsVisible(tester), isTrue);
    expect(find.byTooltip('解除锁定'), findsNothing);
  });
}
