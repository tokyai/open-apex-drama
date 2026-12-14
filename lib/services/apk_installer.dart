import 'dart:io';

import 'package:flutter/services.dart';

/// Android「安装未知应用」授权桥接。
///
/// 安装 APK 受两层限制：Manifest 声明 `REQUEST_INSTALL_PACKAGES`（已声明）
/// 和用户为本应用打开「安装未知应用」。后者没有运行时弹窗，只能跳系统
/// 设置让用户手动开启。返回后需确认授权并校验文件才能打开安装器。
class ApkInstaller {
  const ApkInstaller._();

  static const MethodChannel _channel = MethodChannel('apexduanju/install');

  /// 是否已允许安装未知应用；非 Android 恒为 true。
  static Future<bool> canInstall() async {
    if (!Platform.isAndroid) {
      return true;
    }
    try {
      return await _channel.invokeMethod<bool>('canRequestPackageInstalls') ??
          false;
    } on PlatformException {
      // 通道异常时按未授权处理，引导用户去设置总比静默失败好。
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 安装前重新验证缓存文件、正式签名、包名及版本，授权返回后也不可跳过。
  static Future<bool> verify(String path, String version, String sha256) async {
    final valid = await _channel.invokeMethod<bool>('verifyApk', {
      'path': path,
      'version': version,
      'sha256': sha256,
    });
    return valid == true;
  }

  /// 等待系统授权页返回，结果表示用户是否已授权。
  static Future<bool> openSettings() async {
    if (!Platform.isAndroid) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('openInstallSettings') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
