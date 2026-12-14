// 作者 SHIXIAOYANG，2026/12/14。
import 'dart:ffi';

import 'update_manifest.dart';

/// 移动端只认发布器生成的同源文件，禁止清单把私人包转给外部镜像。
class MobileRelease {
  const MobileRelease._(
    this.version,
    this.notes,
    this.url,
    this.size,
    this.sha256,
  );

  final String version;
  final String notes;
  final Uri url;
  final int size;
  final String sha256;

  static const base = String.fromEnvironment(
    'APP_UPDATE_URL',
    defaultValue: 'https://104.233.232.238:8443/apex-app/',
  );

  /// 以进程架构保留原分包的 versionCode 偏移，不能只按手机硬件选包。
  static String androidAbi(Abi abi) {
    if (abi == Abi.androidArm64) return 'arm64-v8a';
    if (abi == Abi.androidArm) return 'armeabi-v7a';
    throw const FormatException('当前架构没有可用的安装包');
  }

  /// iOS 目录来自本机签名后的描述文件，不随公开的未签名 IPA 发布。
  static Uri directory({
    required bool ios,
    String? profile,
    String root = base,
  }) {
    final uri = Uri.tryParse(root);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !uri.path.endsWith('/')) {
      throw const FormatException('应用更新地址无效');
    }
    if (!ios) return uri.resolve('android/');
    if (profile == null || !_digest.hasMatch(profile)) {
      throw const FormatException('当前签名未配置私人更新');
    }
    return uri.resolve('ios/$profile/');
  }

  static final _digest = RegExp(r'^[0-9a-f]{64}$');

  /// 只接受当前平台已完整发布的新版本。iOS 下载交给系统，不在应用内落盘。
  static MobileRelease? parse(
    Map<String, dynamic> data,
    Uri directory,
    String currentVersion, {
    required String asset,
    DateTime? now,
  }) {
    final ios = asset == 'ios';
    final platform = ios ? 'ios' : 'android';
    final version = data['version'];
    final notes = data['notes'];
    final files = data['files'];
    if (data['platform'] != platform ||
        data['bundleId'] != 'com.apex.apexduanju' ||
        version is! String ||
        !RegExp(r'^\d+\.\d+\.\d$').hasMatch(version) ||
        notes is! String ||
        notes.trim().isEmpty ||
        files is! Map ||
        !const ['ios', 'arm64-v8a', 'armeabi-v7a'].contains(asset)) {
      throw const FormatException('应用更新清单无效');
    }
    if (!UpdateManifest.isNewerVersion(version, currentVersion)) return null;
    final file = files[asset];
    if (file is! Map) throw const FormatException('没有匹配的安装包');
    final size = file['size'];
    final digest = file['sha256'];
    if (size is! int ||
        size <= 0 ||
        size > 512 * 1024 * 1024 ||
        digest is! String ||
        !_digest.hasMatch(digest)) {
      throw const FormatException('安装包校验信息无效');
    }
    final release = directory.resolve('releases/$version/');
    Uri url;
    if (ios) {
      final expires = data['expires'];
      final expiry = expires is String ? DateTime.tryParse(expires) : null;
      if (expiry == null || !expiry.isAfter(now ?? DateTime.now())) {
        throw const FormatException('iOS 安装包签名已过期或缺少有效期');
      }
      final manifest = release.resolve('manifest.plist');
      url = Uri.parse(
        'itms-services://?action=download-manifest&url=${Uri.encodeComponent(manifest.toString())}',
      );
    } else {
      url = release.resolve('ApexDrama-v$version-$asset.apk');
    }
    return MobileRelease._(version, notes, url, size, digest);
  }
}
