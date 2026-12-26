import 'package:apexduanju/app_state/tv_prefs.dart';
import 'package:apexduanju/data/repository/mock_repositories.dart';
import 'package:apexduanju/providers/data_providers.dart';
import 'package:apexduanju/screens/home_screen.dart';
import 'package:apexduanju/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 首页轮播在电视上不适配：桌面端早已因宽窗比例失衡隐藏（且无运营位
/// 内容），但隐藏判断只认桌面平台，安卓电视漏了过去，横幅还占着大半屏
/// 并与遥控左右键的焦点移动打架。电视遥控模式下应隐藏轮播。
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  tearDown(() {
    tvControlModeNotifier.value = false;
  });

  Future<void> pumpHome(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 720);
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
          home: const Scaffold(body: HomeScreen()),
        ),
      ),
    );
    // mock 仓库的人为延迟需要显式推进假时钟让 feed 落地。
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
  }

  testWidgets('电视遥控模式下首页隐藏轮播', (tester) async {
    tvControlModeNotifier.value = true;
    await pumpHome(tester);

    expect(find.byType(PageView), findsNothing);
  });

  // widget 测试跑在桌面宿主上，Platform.isWindows 恒真、桌面分支本就隐藏
  // 轮播，非遥控模式的保留路径只能靠纯函数覆盖四种组合。
  group('homeCarouselVisible', () {
    test('移动端且非遥控模式保留', () {
      expect(
        homeCarouselVisible(isDesktop: false, tvMode: false),
        isTrue,
      );
    });

    test('移动端但遥控模式隐藏', () {
      expect(
        homeCarouselVisible(isDesktop: false, tvMode: true),
        isFalse,
      );
    });

    test('桌面端无论遥控与否都隐藏', () {
      expect(
        homeCarouselVisible(isDesktop: true, tvMode: false),
        isFalse,
      );
      expect(
        homeCarouselVisible(isDesktop: true, tvMode: true),
        isFalse,
      );
    });
  });
}
