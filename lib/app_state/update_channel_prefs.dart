import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 应用内更新通道：稳定 / 预发布。
///
/// 稳定通道只收已转正的正式版；预发布通道额外收 GitHub prerelease
/// Release（版本号同为 vx.y.z，无后缀）。默认预发布；已显式选过
/// 稳定通道的用户有落盘值，不受默认变更影响。
enum UpdateChannel {
  stable('stable', '稳定', '更稳定'),
  prerelease('prerelease', '预发布', '更新及时，可能不稳定');

  const UpdateChannel(this.storageValue, this.label, this.description);

  /// SharedPreferences 里的存储值。
  final String storageValue;

  /// 界面展示名。
  final String label;

  /// 一句话说明，展示在通道选择项下方。
  final String description;

  static UpdateChannel parse(String? raw) {
    for (final UpdateChannel channel in UpdateChannel.values) {
      if (channel.storageValue == raw) {
        return channel;
      }
    }
    return UpdateChannel.prerelease;
  }
}

/// 当前更新通道（文件内 load/save + 顶层 notifier，与其它 app_state 一致）。
final ValueNotifier<UpdateChannel> updateChannelNotifier =
    ValueNotifier<UpdateChannel>(UpdateChannel.prerelease);

/// 用户是否显式选过通道：只有落盘值是合法 [UpdateChannel.storageValue]
/// 时才为 true。它与「当前通道值」分开，是因为无落盘值时当前值回落到
/// 默认的预发布——两者通道相同、语义不同（没表达过偏好 vs 明确选过）。
/// 首次打开的通道引导靠它判断「已经表达过的人永不再弹」。
final ValueNotifier<bool> updateChannelChosenNotifier = ValueNotifier<bool>(
  false,
);

const String _kChannelKey = 'update.channel.v1';

/// 通道引导「稍后再说」的落盘版本：本版本内不再弹，下个版本再弹。
const String _kGuidePostponedVersionKey = 'update.channel.guidePostponed.v1';

String? _guidePostponedVersion;

/// 「稍后再说」时点过的版本号；未推迟过为 null。
String? get guidePostponedVersion => _guidePostponedVersion;

/// 启动时恢复更新通道偏好（在 runApp 前调用）。
Future<void> loadUpdateChannel() async {
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final String? raw = prefs.getString(_kChannelKey);
    updateChannelNotifier.value = UpdateChannel.parse(raw);
    updateChannelChosenNotifier.value = UpdateChannel.values.any(
      (UpdateChannel channel) => channel.storageValue == raw,
    );
    _guidePostponedVersion = prefs.getString(_kGuidePostponedVersionKey);
  } catch (_) {
    // 偏好读不出来不影响使用：按默认预发布通道处理。
  }
}

Future<void> saveUpdateChannel(UpdateChannel channel) async {
  updateChannelNotifier.value = channel;
  updateChannelChosenNotifier.value = true;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kChannelKey, channel.storageValue);
  } catch (_) {
    // 落盘失败不影响本次会话状态。
  }
}

/// 记录「稍后再说」推迟到的版本（含版本号本身）。版本号精确相等比较：
/// 同版本不再弹，升到任意后续版本再弹。
Future<void> saveGuidePostponedVersion(String version) async {
  _guidePostponedVersion = version;
  try {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kGuidePostponedVersionKey, version);
  } catch (_) {
    // 落盘失败不影响本次会话状态。
  }
}

/// 通道引导是否该弹出：从未显式选过通道、且未在本版本推迟过。
bool shouldShowUpdateChannelGuide({
  required bool channelChosen,
  required String? postponedVersion,
  required String currentVersion,
}) {
  // 本次合并只跳过 1.10.3 的通道引导，不代用户选择通道，也不跳过新版检查。
  if (currentVersion == '1.10.3') return false;
  return !channelChosen &&
      currentVersion.isNotEmpty &&
      postponedVersion != currentVersion;
}
