import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'update_download_race.dart';
import 'update_integrity.dart';
import 'update_manifest.dart' show UpdateTarget;
import 'update_mirror_probe.dart';
import 'update_mirrors.dart';

export 'update_download_race.dart' show UpdatePhase;

/// 应用内下载更新包。
///
/// 启动后 [UpdateMirrorProbe] 会在后台测速三个镜像；下载时所有候选地址
/// （镜像 + 官方直链）同时发起。安装包近 30～45 MB，瓶颈在中转站带宽而非
/// 用户带宽，并发比逐个重试快得多。
///
/// 镜像只负责传字节，不被信任：候选下完先算 SHA-256，过了 [IntegrityGate]
/// 才改名为正式文件——有 GitHub 给出的摘要就按它验，没有就要求两家独立
/// 运营的来源字节一致。没有候选通过校验则返回 null，由调用方降级为打开
/// 网页下载。
///
/// 镜像格式见 [UpdateMirrors]。
class UpdateDownloader {
  const UpdateDownloader._();

  /// 落盘文件名的前缀：`<临时目录>/apexduanju-update-<资产名>`。
  static const String filePrefix = 'apexduanju-update-';

  /// 下载候选 URL：按 [order]（测速顺序）排列，官方直链始终最后。
  static List<String> candidateUrls(String assetUrl, {List<String>? order}) {
    return UpdateMirrors.candidates(assetUrl, order: order);
  }

  /// 下载落盘的文件能否交给系统安装：文件名必须是本平台、该版本的约定
  /// 资产命名（去掉前缀后交给 [UpdateIntegrity.isExpectedAssetName]）。
  /// 打开前再验一次，发布页存成的文件、换皮脚本都过不了。
  static bool isOpenablePackage(
    String path, {
    required String version,
    required UpdateTarget target,
  }) {
    final String name = path.split(RegExp(r'[\\/]')).last;
    if (!name.startsWith(filePrefix)) {
      return false;
    }
    return UpdateIntegrity.isExpectedAssetName(
      name.substring(filePrefix.length),
      version: version,
      target: target,
    );
  }

  /// 流式下载到临时目录，成功返回文件完整路径。
  ///
  /// [onProgress] 参数 0.0~1.0（服务端未返回长度时上报 -1 表示不确定），
  /// 取所有并发流里最快的那个。单个候选连接超时 15s、连续 [stallTimeout]
  /// 收不到字节才判定卡死；没有候选通过校验才返回 null。
  ///
  /// [expectedSha256] 是 GitHub API 给出的资产摘要：传了就只认与它一致的
  /// 候选；不传则要求两家独立来源字节一致（见 [IntegrityGate]）。
  /// [onPhase] 在第一路候选下完、开始校验时回调一次。
  static Future<String?> download(
    String assetUrl, {
    String? fileName,
    void Function(double progress)? onProgress,
    void Function(UpdatePhase phase)? onPhase,
    String? expectedSha256,
    HttpClient? client,

    /// 连续多久收不到数据判定该候选卡死；测试注入用。
    Duration stallTimeout = const Duration(seconds: 30),

    /// 测试注入用；默认系统临时目录。
    Directory? directory,

    /// 测试注入用；默认中转站 + 官方直链（见 [candidateUrls]）。
    List<String>? urls,
  }) async {
    final String name = fileName ?? assetUrl.split('/').last.split('?').first;
    // 文件名来自地址末段：先挡住路径分隔符与 `..`，打开前调用方还要按
    // 平台约定校验命名。
    if (!UpdateIntegrity.isSafeFileName(name)) {
      return null;
    }
    final Directory dir = directory ?? await getTemporaryDirectory();
    final String savePath =
        '${dir.path}${Platform.pathSeparator}$filePrefix$name';
    if (await _reuseVerified(savePath, expectedSha256: expectedSha256)) {
      onProgress?.call(1);
      return savePath;
    }

    final List<String>? order =
        urls == null ? await UpdateMirrorProbe.preferredOrder() : null;
    final List<String> candidates =
        urls ?? candidateUrls(assetUrl, order: order);
    final UpdateRace race = UpdateRace(
      urls: candidates,
      savePath: savePath,
      gate: IntegrityGate(expectedSha256),
      onProgress: onProgress,
      onPhase: onPhase,
    );
    final HttpClient http = client ?? HttpClient();
    http.connectionTimeout = const Duration(seconds: 15);
    try {
      return await race.run(http, stallTimeout: stallTimeout);
    } finally {
      // force 关闭会掐断落选流还在传输的连接。
      if (client == null) {
        http.close(force: true);
      }
    }
  }

  /// 单一可信来源的 APK 支持续传。按摘要隔离缓存，安装前由原生再次验证。
  static Future<File> downloadApk(
    Uri url,
    String digest,
    int size, {
    required void Function(double) onProgress,
    Directory? directory,
  }) async {
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(digest)) {
      throw const FormatException('安装包摘要无效');
    }
    final dir = directory ?? await getTemporaryDirectory();
    final apk = File.fromUri(dir.uri.resolve('apexduanju-update-$digest.apk'));
    // 只清理本功能生成的旧摘要文件，保留当前版本的下载进度。
    final oldPackage = RegExp(
      r'^apexduanju-update-[0-9a-f]{64}\.apk(\.part)?$',
    );
    await for (final entry in dir.list(followLinks: false)) {
      final name = entry.uri.pathSegments.last;
      if (entry is File &&
          oldPackage.hasMatch(name) &&
          !name.contains(digest)) {
        try {
          await entry.delete();
        } on FileSystemException {
          // 系统清缓存时文件可能已被移除，不阻断新包下载。
        }
      }
    }
    final part = File('${apk.path}.part');
    if (await apk.exists() && await apk.length() == size) return apk;
    var offset = await part.exists() ? await part.length() : 0;
    if (offset == size) return part.rename(apk.path);
    if (offset > size) offset = 0;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    const timeout = Duration(seconds: 30);
    try {
      final request = await client.getUrl(url).timeout(timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (offset > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$offset-');
      }
      final response = await request.close().timeout(timeout);
      if (response.statusCode == HttpStatus.ok) {
        // 服务端不支持 Range 时从头写，不能拼接到旧文件。
        offset = 0;
      } else if (response.statusCode != HttpStatus.partialContent ||
          response.headers.value(HttpHeaders.contentRangeHeader) !=
              'bytes $offset-${size - 1}/$size') {
        throw const HttpException('安装包下载响应异常');
      }
      if (response.contentLength >= 0 &&
          response.contentLength != size - offset) {
        throw const HttpException('安装包长度不匹配');
      }
      final output = await part.open(
        mode: offset > 0 ? FileMode.append : FileMode.write,
      );
      try {
        await for (final bytes in response.timeout(timeout)) {
          offset += bytes.length;
          if (offset > size) throw const HttpException('安装包超过声明大小');
          await output.writeFrom(bytes);
          onProgress(offset / size);
        }
      } finally {
        await output.close();
      }
      if (offset != size) throw const HttpException('下载中断');
      return await part.rename(apk.path);
    } finally {
      client.close(force: true);
    }
  }

  /// 临时目录里已有同名文件时，只有带「已校验」标记且内容与标记一致才
  /// 复用（安装授权失败后用户再次点击更新时无需重新下载）。旧版本下载的
  /// 包没有标记，内容被改过的包标记对不上；有 [expectedSha256] 时标记还
  /// 必须与它一致，否则一律删掉重下。
  static Future<bool> _reuseVerified(
    String savePath, {
    String? expectedSha256,
  }) async {
    final File cached = File(savePath);
    final File marker = File('$savePath.sha256');
    try {
      if (await cached.exists() && await cached.length() > 0) {
        final String? recorded =
            await marker.exists() ? await marker.readAsString() : null;
        final String? expected = expectedSha256;
        if (recorded != null &&
            (expected == null || recorded == expected) &&
            recorded ==
                await UpdateIntegrity.sha256File(savePath)) {
          return true;
        }
      }
    } catch (_) {
      // 读不了就当没校验过。
    }
    await cached.delete().catchError((Object _) => cached);
    await marker.delete().catchError((Object _) => marker);
    return false;
  }
}
