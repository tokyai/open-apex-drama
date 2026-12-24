import 'package:flutter_test/flutter_test.dart';
import 'package:apexduanju/app_state/update_channel_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    updateChannelNotifier.value = UpdateChannel.prerelease;
    updateChannelChosenNotifier.value = false;
  });

  test('无落盘值时默认通道是 prerelease', () async {
    updateChannelNotifier.value = UpdateChannel.stable;
    await loadUpdateChannel();
    expect(updateChannelNotifier.value, UpdateChannel.prerelease);
    expect(UpdateChannel.parse(null), UpdateChannel.prerelease);
  });

  test('saveUpdateChannel 更新 notifier 并落盘', () async {
    await saveUpdateChannel(UpdateChannel.prerelease);
    expect(updateChannelNotifier.value, UpdateChannel.prerelease);
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('update.channel.v1'), 'prerelease');
  });

  test('重启后 loadUpdateChannel 读回持久化值', () async {
    await saveUpdateChannel(UpdateChannel.prerelease);
    // 模拟重启：重置内存态后再加载。
    SharedPreferences.setMockInitialValues(<String, Object>{
      'update.channel.v1': 'prerelease',
    });
    updateChannelNotifier.value = UpdateChannel.stable;
    await loadUpdateChannel();
    expect(updateChannelNotifier.value, UpdateChannel.prerelease);
  });

  test('持久化了非法值时回落默认的 prerelease', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'update.channel.v1': 'bogus',
    });
    await loadUpdateChannel();
    expect(updateChannelNotifier.value, UpdateChannel.prerelease);
  });

  test('显式选过 stable 后重启仍是 stable，不被新默认覆盖', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'update.channel.v1': 'stable',
    });
    await loadUpdateChannel();
    expect(updateChannelNotifier.value, UpdateChannel.stable);
  });

  test('无落盘值时 chosen 为 false，合法落盘值时为 true', () async {
    await loadUpdateChannel();
    expect(updateChannelChosenNotifier.value, isFalse);
    SharedPreferences.setMockInitialValues(<String, Object>{
      'update.channel.v1': 'bogus',
    });
    await loadUpdateChannel();
    expect(updateChannelChosenNotifier.value, isFalse);
    SharedPreferences.setMockInitialValues(<String, Object>{
      'update.channel.v1': 'stable',
    });
    await loadUpdateChannel();
    expect(updateChannelChosenNotifier.value, isTrue);
  });

  test('saveUpdateChannel 后 chosen 为 true', () async {
    await saveUpdateChannel(UpdateChannel.stable);
    expect(updateChannelChosenNotifier.value, isTrue);
  });

  test('延期版本可存可读，无落盘时为 null', () async {
    await loadUpdateChannel();
    expect(guidePostponedVersion, isNull);
    await saveGuidePostponedVersion('1.10.0');
    expect(guidePostponedVersion, '1.10.0');
    SharedPreferences.setMockInitialValues(<String, Object>{
      'update.channel.guidePostponed.v1': '1.10.0',
    });
    await loadUpdateChannel();
    expect(guidePostponedVersion, '1.10.0');
  });

  group('shouldShowUpdateChannelGuide', () {
    bool show({
      bool chosen = false,
      String? postponed,
      String current = '1.10.0',
    }) => shouldShowUpdateChannelGuide(
      channelChosen: chosen,
      postponedVersion: postponed,
      currentVersion: current,
    );

    test('从未选过、未推迟过时弹', () {
      expect(show(), isTrue);
    });
    test('仅 1.10.3 跳过通道引导，下一版仍按用户选择判断', () {
      expect(show(current: '1.10.3'), isFalse);
      expect(show(current: '1.10.4'), isTrue);
      expect(show(current: '1.10.4', chosen: true), isFalse);
    });
    test('已显式选过通道时不弹', () {
      expect(show(chosen: true), isFalse);
    });
    test('本版本推迟过时不弹', () {
      expect(show(postponed: '1.10.0'), isFalse);
    });
    test('上个版本推迟过时再弹', () {
      expect(show(postponed: '1.9.2'), isTrue);
    });
    test('当前版本为空时不弹', () {
      expect(show(current: ''), isFalse);
    });
  });
}
