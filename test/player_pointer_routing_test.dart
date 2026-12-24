import 'package:apexduanju/data/mock_data.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/player/player_environment.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/player_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_clock.dart';
import 'support/fake_platform_player.dart';

/// 点击来源分流：
/// - 鼠标维持桌面语义，单击立即切播放/暂停；
/// - 触摸/触控笔复用移动横屏语义，单击显隐控制栏、双击切播放；
/// - Windows 触摸合成的鼠标事件按位置与时间窗去重，优先真实触摸。
void main() {
  late List<FakePlatformPlayer> created;

  setUp(() {
    created = <FakePlatformPlayer>[];
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  Future<void> settle(WidgetTester tester) async {
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.pumpAndSettle();
  }

  Future<void> pumpPlayer(
    WidgetTester tester, {
    Size size = const Size(1280, 720),
  }) async {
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
          home: PlayerScreen(
            drama: mockHero,
            environment: PlayerEnvironment(
              now: FakeClock().now,
              platformPlayerFactory: () {
                final FakePlatformPlayer player = FakePlatformPlayer();
                created.add(player);
                return player;
              },
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  double controlsOpacity(WidgetTester tester) => tester
      .widget<AnimatedOpacity>(find.byKey(const Key('player-controls')))
      .opacity;

  const Offset screenCenter = Offset(640, 360);

  testWidgets('桌面鼠标单击立即切播放，不走触摸控制栏语义', (tester) async {
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: screenCenter);
    await mouse.down(screenCenter);
    await mouse.up();
    addTearDown(mouse.removePointer);
    await tester.pump();

    expect(created.single.state.playing, isFalse, reason: '鼠标单击立即切到暂停');
    expect(controlsOpacity(tester), 1, reason: '暂停后控制栏常显');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('桌面触屏单击显隐控制栏，等待双击窗口', (tester) async {
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    await tester.tapAt(screenCenter);
    await tester.pump(const Duration(milliseconds: 100));
    expect(controlsOpacity(tester), 0, reason: '需等待双击判定窗口');
    expect(created.single.state.playing, isTrue);

    await tester.pump(const Duration(milliseconds: 400));
    expect(controlsOpacity(tester), 1, reason: '触摸单击唤出控制栏');
    expect(created.single.state.playing, isTrue, reason: '触摸单击不切播放');

    await tester.tapAt(screenCenter);
    await tester.pump(const Duration(milliseconds: 400));
    expect(controlsOpacity(tester), 0, reason: '再次单击收起控制栏');
    expect(created.single.state.playing, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('桌面触屏双击切换播放', (tester) async {
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    await tester.tapAt(screenCenter);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tapAt(screenCenter);
    await tester.pump(const Duration(milliseconds: 400));

    expect(created.single.state.playing, isFalse, reason: '触摸双击切到暂停');
    expect(controlsOpacity(tester), 1, reason: '暂停后控制栏常显');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('触控笔单击复用触摸显隐控制栏语义', (tester) async {
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    final TestGesture stylus = await tester.createGesture(
      kind: PointerDeviceKind.stylus,
    );
    await stylus.addPointer(location: screenCenter);
    await stylus.down(screenCenter);
    await stylus.up();
    addTearDown(stylus.removePointer);
    await tester.pump(const Duration(milliseconds: 400));

    expect(controlsOpacity(tester), 1, reason: '触控笔单击唤出控制栏');
    expect(created.single.state.playing, isTrue, reason: '触控笔单击不切播放');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Windows 触摸合成鼠标事件按位置时间窗去重', (tester) async {
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    // 真实触摸单击后，系统在同一位置立即合成一次鼠标点击。
    await tester.tapAt(screenCenter);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: screenCenter);
    await mouse.down(screenCenter);
    await mouse.up();
    addTearDown(mouse.removePointer);
    await tester.pump(const Duration(milliseconds: 400));

    expect(
      created.single.state.playing,
      isTrue,
      reason: '合成鼠标点击不能把触摸单击误判成桌面播放切换',
    );
    expect(controlsOpacity(tester), 1, reason: '按真实触摸的单击语义显示控制栏');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('触摸按下期间到达的合成鼠标点击同样让位真实触摸', (tester) async {
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    final TestGesture touch = await tester.startGesture(screenCenter);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: screenCenter);
    await mouse.down(screenCenter);
    await mouse.up();
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(created.single.state.playing, isTrue);
    expect(controlsOpacity(tester), 0);

    await touch.up();
    await tester.pump(const Duration(milliseconds: 400));
    expect(created.single.state.playing, isTrue);
    expect(controlsOpacity(tester), 1, reason: '真实触摸单击唤出控制栏');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('暂停时触屏单击不收起控制栏', (tester) async {
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: screenCenter);
    await mouse.down(screenCenter);
    await mouse.up();
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(created.single.state.playing, isFalse);
    expect(controlsOpacity(tester), 1);

    await tester.tapAt(screenCenter);
    await tester.pump(const Duration(milliseconds: 400));
    expect(created.single.state.playing, isFalse);
    expect(controlsOpacity(tester), 1, reason: '暂停时控制栏常显，触屏单击不收起');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Android 平板触屏单击显隐控制栏，双击切播放', (tester) async {
    await pumpPlayer(tester, size: const Size(1024, 768));
    await created.single.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    const Offset tabletCenter = Offset(512, 384);
    await tester.tapAt(tabletCenter);
    await tester.pump(const Duration(milliseconds: 400));
    expect(controlsOpacity(tester), 1, reason: '平板触屏单击唤出控制栏');
    expect(created.single.state.playing, isTrue);

    await tester.tapAt(tabletCenter);
    await tester.pump(const Duration(milliseconds: 400));
    expect(controlsOpacity(tester), 0, reason: '再次单击收起控制栏');

    await tester.tapAt(tabletCenter);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tapAt(tabletCenter);
    await tester.pump(const Duration(milliseconds: 400));
    expect(created.single.state.playing, isFalse, reason: '平板触屏双击切到暂停');
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('触摸去重窗口结束后真实鼠标点击仍生效', (tester) async {
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    await tester.tapAt(screenCenter);
    await tester.pump(const Duration(milliseconds: 400));
    expect(created.single.state.playing, isTrue);
    expect(controlsOpacity(tester), 1);

    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: screenCenter);
    await mouse.down(screenCenter);
    await mouse.up();
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(
      created.single.state.playing,
      isFalse,
      reason: '时间窗结束后真实鼠标点击不被误吞',
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('一次触摸只吞掉一次合成鼠标点击', (tester) async {
    await pumpPlayer(tester);
    await created.single.play();
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(controlsOpacity(tester), 0);

    await tester.tapAt(screenCenter);
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: screenCenter);
    addTearDown(mouse.removePointer);
    await mouse.down(screenCenter);
    await mouse.up();
    await tester.pump();
    expect(created.single.state.playing, isTrue, reason: '合成鼠标点击被忽略');

    await mouse.down(screenCenter);
    await mouse.up();
    await tester.pump();
    expect(
      created.single.state.playing,
      isFalse,
      reason: '紧随其后的真实鼠标点击仍可切换播放',
    );
    // 冲掉触摸单击的 320ms 待定计时器；暂停态不应把控制栏收起。
    await tester.pump(const Duration(milliseconds: 400));
    expect(created.single.state.playing, isFalse);
    expect(controlsOpacity(tester), 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('鼠标点击取消尚未落地的触摸单击', (tester) async {
    await pumpPlayer(tester);
    await created.single.pause();
    await tester.pump();
    expect(created.single.state.playing, isFalse);
    expect(controlsOpacity(tester), 1);

    // 暂停态触屏摸一下，程序等 320ms 判定是否双击；鼠标在窗口内点击
    // 另一位置恢复播放（避开同位置合成鼠标去重），触摸单击不应再落地。
    await tester.tapAt(screenCenter);
    await tester.pump(const Duration(milliseconds: 100));
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: const Offset(300, 200));
    await mouse.down(const Offset(300, 200));
    await mouse.up();
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(created.single.state.playing, isTrue, reason: '鼠标点击恢复播放');
    expect(controlsOpacity(tester), 1);

    await tester.pump(const Duration(milliseconds: 400));
    expect(
      controlsOpacity(tester),
      1,
      reason: '被鼠标点击取消的触摸单击不应在稍后落地收起控制栏',
    );

    await tester.pump(const Duration(seconds: 3));
    expect(controlsOpacity(tester), 0, reason: '播放中按 3 秒超时正常隐藏');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('触摸后同位置的真实鼠标点击不被去重丢弃', (tester) async {
    await pumpPlayer(tester);
    await created.single.pause();
    await tester.pump();
    expect(created.single.state.playing, isFalse);
    expect(controlsOpacity(tester), 1);

    // 触摸单击后 Windows 会把鼠标坐标移到触摸位置；稍后在同一位置单击真实鼠标。
    await tester.tapAt(screenCenter);
    await tester.pump(const Duration(milliseconds: 120));
    final TestGesture mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await mouse.addPointer(location: screenCenter);
    await mouse.down(screenCenter);
    await mouse.up();
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(
      created.single.state.playing,
      isTrue,
      reason: '同位置真实鼠标点击不应被合成鼠标去重误吞',
    );
    expect(controlsOpacity(tester), 1);

    await tester.pump(const Duration(milliseconds: 400));
    expect(
      controlsOpacity(tester),
      1,
      reason: '鼠标点击已取消待定触摸单击，控制栏按播放中规则保持到超时',
    );
    await tester.pump(const Duration(seconds: 3));
    expect(controlsOpacity(tester), 0, reason: '播放中按 3 秒超时正常隐藏');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
