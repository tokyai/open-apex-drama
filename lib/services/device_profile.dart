import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 设备环境探测：目前只服务于「电视遥控模式」的默认值（issue #88）——
/// 区分安卓手机 / 平板（触屏）与安卓电视 / 盒子（遥控器）。
///
/// 判定用官方声明：Leanback 是 Android TV 认证设备的系统特性，杂牌盒子
/// 即使没过认证，`UiModeManager` 报的 TELEVISION 一般也兜得住；两者取 OR。
/// 三星 DeX 报 DESKTOP 不报 TELEVISION，手机接大屏不会误判。
const MethodChannel _deviceChannel = MethodChannel('apexduanju/device');

/// 设备支持的 ABI 列表（首个为首选 ABI）；非 Android 或通道不可用返回空。
Future<List<String>> deviceSupportedAbis() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return const <String>[];
  }
  try {
    final Object? abis = await _deviceChannel.invokeMethod<Object>(
      'supportedAbis',
    );
    if (abis is List) {
      return abis.whereType<String>().toList();
    }
    return const <String>[];
  } on MissingPluginException {
    return const <String>[];
  } on PlatformException {
    return const <String>[];
  }
}

/// 从设备 ABI 列表里挑更新包用的架构 token：64 位优先 `arm64-v8a`，
/// 只有 32 位时选 `armeabi-v7a`；都没有（如 x86 模拟器、非 Android）
/// 返回 null，由调用方走历史默认（arm64 包）。
String? preferredAndroidAbiToken(List<String> supportedAbis) {
  if (supportedAbis.contains('arm64-v8a')) {
    return 'arm64-v8a';
  }
  if (supportedAbis.contains('armeabi-v7a')) {
    return 'armeabi-v7a';
  }
  return null;
}

/// 便捷组合：查询设备 ABI 并直接给出更新包架构 token。
Future<String?> deviceAndroidAbiToken() async =>
    preferredAndroidAbiToken(await deviceSupportedAbis());

/// 强制调起系统软键盘（电视端专用，issue #135）。
///
/// Flutter 的 `TextInput.show` 走隐式调起（SHOW_IMPLICIT），在安卓电视上
/// 经常被系统压住不弹；原生侧用 `SHOW_FORCED` 对当前焦点视图强制显示，
/// 这是原生电视应用的惯用调法。通道缺失（非安卓壳）返回 false。
Future<bool> showTvSystemKeyboard() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return false;
  }
  try {
    final Object? shown = await _deviceChannel.invokeMethod<Object>(
      'showKeyboard',
    );
    return shown == true;
  } on MissingPluginException {
    return false; // 老安装包没有这个方法时按没调起来处理。
  } on PlatformException {
    return false;
  }
}

/// 遥控模式下把输入框内的上 / 下方向键改成移动焦点（issue #173）。
///
/// 输入框获焦后，Flutter 默认把方向键绑成光标移动：单行框里按上 / 下
/// 只会把光标移到行首 / 行尾并消费事件，焦点永远走不到下一行——多行
/// 表单里只有首尾两行够得着，中间的填不了。调用方须先判遥控模式，
/// 且要在输入框外层 Focus 的 onKeyEvent 里调用（事件先冒泡到外层，
/// 再轮到 EditableText 的快捷键）；左右方向键保留光标移动。
/// 方向键以外的按键、以及没有可用方向时返回 false 交回原处理。
bool moveFocusOnTvArrowKey(FocusNode node, KeyEvent event) {
  if (event is! KeyDownEvent) {
    return false;
  }
  final TraversalDirection? direction = switch (event.logicalKey) {
    LogicalKeyboardKey.arrowDown => TraversalDirection.down,
    LogicalKeyboardKey.arrowUp => TraversalDirection.up,
    _ => null,
  };
  if (direction == null) {
    return false;
  }
  final BuildContext? context = node.context;
  if (context == null) {
    return false;
  }
  Actions.invoke(context, DirectionalFocusIntent(direction));
  return true;
}

/// 当前设备是否在视频输出兼容名单上（issue #150）。
///
/// 名单机型的 HEVC 硬解向 Flutter 默认的 ImageReader Surface 分配
/// 输出缓冲失败（Amlogic 报 -1010）而回退软解；原生侧按 `Build.DEVICE` / `Build.MODEL` 匹配，
/// 名单只放有同类故障实测记录的机型。
/// 非 Android 或通道不可用返回 false。
Future<bool> detectSurfaceCompatDevice() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return false;
  }
  try {
    final Object? hit = await _deviceChannel.invokeMethod<Object>(
      'isSurfaceCompatDevice',
    );
    return hit == true;
  } on Object {
    return false; // 通道缺失 / 无绑定等异常一律不命中，避免误开。
  }
}

/// 把视频兼容输出的选择下发原生侧（issue #150）。
///
/// 原生侧置 `FlutterRenderer.debugForceSurfaceProducerGlTextures`：
/// 置位期间创建的 SurfaceProducer 走 SurfaceTexture 分支，
/// 已创建的实例不受影响。非 Android 或通道不可用时静默跳过。
Future<void> applySurfaceCompat(bool enabled) async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return;
  }
  try {
    await _deviceChannel.invokeMethod<Object>(
      'setForceSurfaceTexture',
      <String, Object>{'enabled': enabled},
    );
  } on Object {
    // 下发失败只影响本次会话的输出模式，不值得打断启动 / 设置操作。
  }
}

/// 当前是否安卓电视 / 盒子。桌面与 iOS 没有注册这个通道，一律 false。
Future<bool> detectTvEnvironment() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return false;
  }
  try {
    final Object? isTv = await _deviceChannel.invokeMethod<Object>('isTv');
    return isTv == true;
  } on MissingPluginException {
    return false; // 通道没注册（老安装包 / 非电视壳）。
  } on PlatformException {
    return false; // 原生侧异常时不赌：按非电视处理。
  }
}
