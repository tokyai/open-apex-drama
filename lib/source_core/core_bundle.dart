// 作者：SHIXIAOYANG，日期：2026/11/21。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

/// 更新包错误不携带下载地址、设备档案或媒体密钥。
class CoreBundleException implements Exception {
  const CoreBundleException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// 已签名的本地核心包；版本目录不可覆盖，避免替换正在使用的文件。
class CoreBundle {
  CoreBundle({
    required this.directory,
    required this.version,
    required this.coreVersion,
    required this.files,
  });

  static const runtimeABI = 1;
  static const requiredFiles = ['core.wasm', 'wasm_exec.js'];
  static const _channel = MethodChannel('apexduanju/core_runtime');

  /// 编译时固定公钥。远程清单不能改写安装包的信任锚。
  static Future<void> verifySignature(String payload, String signature) async {
    const key = String.fromEnvironment(
      'CORE_UPDATE_PUBLIC_KEY',
      defaultValue: 'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEw/S8Bd67cuAD/HMdSKL7hQfotP7C0bfPMpirkvNnwF3ebJ1hjsxrwzR+LiKtspKBiCZrNULTo91oSXcIs/TBZg==',
    );
    if (key.isEmpty) throw const CoreBundleException('尚未配置核心验签公钥');
    final accepted = await _channel.invokeMethod<bool>('verify', {
      'key': base64Decode(key),
      'payload': base64Decode(payload),
      'signature': base64Decode(signature),
    });
    if (accepted != true) throw const CoreBundleException('核心签名校验失败');
  }

  static Future<String?> _digest(File file) =>
      _channel.invokeMethod<String>('digest', {'path': file.path});
  static const manifestLimit = 36 * 1024;
  static const fileLimit = 32 * 1024 * 1024;
  final Directory directory;
  final int version;
  final String coreVersion;
  final Map<String, ({int size, String digest})> files;

  /// 校验原始签名负载后读取兼容性；不执行清单指定的代码或接受任意文件名。
  static Future<CoreBundle> verify({
    required List<int> envelope,
    required Directory directory,
    required int appVersion,
    required Future<void> Function(String, String) verifySignature,
  }) async {
    // 先限制清单大小，再检查签名容器，避免解析无限输入。
    if (envelope.length > manifestLimit) {
      throw const CoreBundleException('核心更新清单过大');
    }
    final signed = jsonDecode(utf8.decode(envelope));
    if (signed is! Map ||
        signed['payload'] is! String ||
        signed['signature'] is! String) {
      throw const CoreBundleException('核心更新清单格式无效');
    }
    final encoded = signed['payload'] as String;
    final signature = signed['signature'] as String;
    final payload = base64Decode(encoded);
    if (payload.length > 24 * 1024 ||
        base64Decode(signature).length > 80 ||
        base64Decode(signature).length < 8) {
      throw const CoreBundleException('核心更新签名格式无效');
    }
    await verifySignature(encoded, signature);

    // 签名通过后才信任版本号、核心 ABI 和文件摘要。
    final manifest = jsonDecode(utf8.decode(payload));
    if (manifest is! Map) {
      throw const CoreBundleException('核心更新负载无效');
    }
    final version = manifest['version'];
    final minimum = manifest['minAppVersion'];
    final coreVersion = manifest['coreVersion'];
    if (manifest['schema'] != 1 ||
        manifest['runtimeABI'] != runtimeABI ||
        version is! int ||
        version <= 0 ||
        version > 9007199254740991 ||
        minimum is! int ||
        minimum < 1 ||
        minimum > appVersion ||
        coreVersion is! String ||
        !RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(coreVersion) ||
        coreVersion.length > 64) {
      throw const CoreBundleException('此核心包需要更新安装包');
    }

    // 固定的业务工件不含网页界面，也不允许路径穿越或额外原生程序。
    final entries = manifest['files'];
    if (entries is! List || entries.length != requiredFiles.length) {
      throw const CoreBundleException('核心工件清单无效');
    }
    final files = <String, ({int size, String digest})>{};
    var total = 0;
    for (final entry in entries) {
      if (entry is! Map) throw const CoreBundleException('核心工件条目无效');
      final name = entry['path'];
      final size = entry['size'];
      final digest = entry['sha256'];
      if (name is! String ||
          !requiredFiles.contains(name) ||
          files.containsKey(name) ||
          size is! int ||
          size <= 0 ||
          size > fileLimit ||
          digest is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
        throw const CoreBundleException('核心工件名称、大小或摘要无效');
      }
      files[name] = (size: size, digest: digest);
      total += size;
    }
    if (!files.containsKey('core.wasm') ||
        !files.containsKey('wasm_exec.js') ||
        total > 64 * 1024 * 1024) {
      throw const CoreBundleException('核心工件不完整或过大');
    }
    return CoreBundle(
      directory: directory,
      version: version,
      coreVersion: coreVersion,
      files: files,
    );
  }

  /// 用流核对文件摘要和实际大小，拒绝符号链接及损坏的本地更新包。
  Future<void> verifyFiles({
    Future<String?> Function(File) digestOf = _digest,
  }) async {
    // 目录本身不能是链接，避免只校验文件名却跳出应用私有目录。
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw const CoreBundleException('本地核心目录无效');
    }
    for (final name in requiredFiles) {
      final expected = files[name];
      final file = File.fromUri(directory.uri.resolve(name));
      if (expected == null ||
          await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await file.length() != expected.size) {
        throw const CoreBundleException('本地核心工件缺失或大小不符');
      }
      final digest = await digestOf(file);
      if (digest != expected.digest) {
        throw const CoreBundleException('本地核心工件完整性校验失败');
      }
    }
  }
}
