import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'update_manifest.dart';
import 'update_mirrors.dart';

/// 更新包的可信边界：下载地址白名单、来源归属、落盘前的校验裁决。
///
/// 中转镜像只负责传字节，不被信任：
/// - 下载地址只认本仓库该版本的 Release（[allowedDownloadUrl]）。清单里的
///   `downloads` 覆盖值同样要过这一关：地址一旦能指向别处，所有镜像都会
///   如实代理同一份文件，「两家一致」就失去了意义；
/// - 候选下完后交给 [IntegrityGate] 裁决：有 GitHub 给出的摘要就按它验，
///   没有就要求两家独立运营的来源字节一致；
/// - 打开前文件名还必须是本平台的约定命名（[isExpectedAssetName]）。
class UpdateIntegrity {
  const UpdateIntegrity._();

  static const Set<String> _hosts = <String>{'github.com', 'www.github.com'};

  static final RegExp _safeFileName = RegExp(
    r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$',
  );

  static final RegExp _digest = RegExp(r'^sha256:([0-9A-Fa-f]{64})$');

  /// 下载地址白名单：https、GitHub 主机、本仓库该版本的 Release 路径。
  ///
  /// 放行则原样返回，否则 null，由调用方回退到发布页或按命名规则拼装的
  /// 固定地址。
  static String? allowedDownloadUrl(
    String url, {
    required String owner,
    required String repo,
    required String version,
  }) {
    final Uri? uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        !_hosts.contains(uri.host.toLowerCase()) ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    final List<String> segments = uri.pathSegments;
    if (segments.length < 4 ||
        segments[0] != owner ||
        segments[1] != repo ||
        segments[2] != 'releases') {
      return null;
    }
    final List<String> rest = segments.sublist(3);
    // 发布页：/releases/latest、/releases/tag/v<版本>。
    final bool isLatest = rest.length == 1 && rest[0] == 'latest';
    final bool isTagPage =
        rest.length == 2 && rest[0] == 'tag' && rest[1] == 'v$version';
    // 安装包：/releases/download/v<版本>/<文件名>。
    final bool isAsset =
        rest.length == 3 &&
        rest[0] == 'download' &&
        rest[1] == 'v$version' &&
        isSafeFileName(rest[2]);
    return isLatest || isTagPage || isAsset ? url : null;
  }

  /// 是否为 `/releases/download/` 下的安装包地址（发布页不算）。
  static bool isReleaseAsset(String url) {
    final List<String> segments = Uri.tryParse(url)?.pathSegments ??
        const <String>[];
    // <owner>/<repo>/releases/download/<tag>/<文件名>
    return segments.length >= 6 &&
        segments[segments.length - 4] == 'releases' &&
        segments[segments.length - 3] == 'download';
  }

  /// GitHub 资产的 `digest` 字段（`sha256:<hex>`）→ 小写十六进制；
  /// 缺失或格式不符返回 null。
  static String? parseDigest(Object? digest) {
    if (digest is! String) {
      return null;
    }
    final RegExpMatch? match = _digest.firstMatch(digest.trim());
    return match?.group(1)?.toLowerCase();
  }

  /// 候选地址的来源归属：官方直链与各家镜像各算一家，其余按主机名。
  static String operatorOf(String url) {
    final Uri? uri = Uri.tryParse(url);
    final String host = uri?.host ?? '';
    if (host.isEmpty) {
      return url;
    }
    if (_hosts.contains(host)) {
      return 'official';
    }
    return UpdateMirrors.idForHost(host) ?? host;
  }

  /// 能否当保存用的文件名：只允许字母数字与 `._-`，挡住路径分隔符、
  /// 隐藏文件与 `..`。
  static bool isSafeFileName(String name) => _safeFileName.hasMatch(name);

  /// 文件名是否为本平台约定的发布资产命名，且版本号与要更新的版本一致。
  static bool isExpectedAssetName(
    String name, {
    required String version,
    required UpdateTarget target,
  }) {
    if (!isSafeFileName(name)) {
      return false;
    }
    // Android 带 v 前缀，桌面不带；版本号后面不能紧跟数字或点，
    // 否则 1.9.2 会匹配上 1.9.20 的包。
    final String escaped = RegExp.escape(version);
    final bool named =
        RegExp('^ApexDrama-v$escaped(?![0-9.])').hasMatch(name) ||
        RegExp('^ApexDrama-$escaped(?![0-9.])').hasMatch(name);
    if (!named) {
      return false;
    }
    // Windows 与 macOS 都用 .zip，必须再按平台标识区分，否则两个平台的
    // 包会互相放行。
    final String lower = name.toLowerCase();
    return switch (target) {
      UpdateTarget.android => lower.endsWith('.apk'),
      UpdateTarget.windows =>
        lower.contains('-windows') &&
            (lower.endsWith('.exe') ||
                lower.endsWith('.zip') ||
                lower.endsWith('.msix')),
      UpdateTarget.linux =>
        lower.contains('-linux') && lower.endsWith('.tar.gz'),
      UpdateTarget.macos =>
        lower.contains('-macos') && lower.endsWith('.zip'),
      UpdateTarget.ios =>
        lower.contains('_ios') && lower.endsWith('.ipa'),
    };
  }

  /// 文件 SHA-256（小写十六进制）。在独立 isolate 里算，不卡界面。
  static Future<String> sha256File(String path) =>
      Isolate.run(() => _hashFile(path));

  static String _hashFile(String path) {
    final _HashSink sink = _HashSink();
    final Sink<List<int>> hash = crypto.sha256.startChunkedConversion(sink);
    final RandomAccessFile file = File(path).openSync();
    try {
      final Uint8List buffer = Uint8List(256 * 1024);
      while (true) {
        final int read = file.readIntoSync(buffer);
        if (read <= 0) {
          break;
        }
        hash.add(
          read == buffer.length
              ? buffer
              : Uint8List.sublistView(buffer, 0, read),
        );
      }
    } finally {
      file.closeSync();
    }
    hash.close();
    return sink.digest!.toString();
  }
}

/// 落盘前的校验裁决。每路候选下完后把来源与摘要报上来，由它决定谁能
/// 改名为正式文件：
/// - 构造时给了 [expectedSha256]（GitHub API 给出的资产摘要）：对上即采纳，
///   对不上作废；
/// - 没给：先到的扣住，等另一家独立运营的来源报上相同的摘要才采纳先到
///   的那份；各家都不一致就继续等后面的候选裁决。
class IntegrityGate {
  IntegrityGate(this.expectedSha256);

  /// 可信摘要；null 表示没有，改走「两家一致」。
  final String? expectedSha256;

  final Map<String, ({String partPath, String sha256})> _held =
      <String, ({String partPath, String sha256})>{};

  /// 已经裁决出一份：之后的候选一律作废，避免两家 2:2 分歧时各落各的盘。
  bool _decided = false;

  /// 报告一路候选下完。`promote` 非空表示该路径可以落盘（可能是先前扣住
  /// 的那一份，此时当前这份只是见证）；`keep` 为 true 表示当前这份先留着，
  /// 否则由调用方删除——唯一例外是当前这份自己就是 `promote`。
  ({String? promote, bool keep}) offer({
    required String operator,
    required String partPath,
    required String sha256,
  }) {
    if (_decided) {
      return (promote: null, keep: false);
    }
    final String? expected = expectedSha256;
    if (expected != null) {
      _decided = expected == sha256;
      return expected == sha256
          ? (promote: partPath, keep: false)
          : (promote: null, keep: false);
    }
    for (final MapEntry<String, ({String partPath, String sha256})> entry
        in _held.entries) {
      if (entry.key != operator && entry.value.sha256 == sha256) {
        _decided = true;
        return (promote: entry.value.partPath, keep: false);
      }
    }
    if (_held.containsKey(operator)) {
      return (promote: null, keep: false);
    }
    _held[operator] = (partPath: partPath, sha256: sha256);
    return (promote: null, keep: true);
  }

  /// 还在跑的候选是 [pendingOperators] 时，继续等下去还有没有结果。
  bool canStillSucceed(Iterable<String> pendingOperators) {
    final Set<String> pending = pendingOperators.toSet();
    if (expectedSha256 != null) {
      return pending.isNotEmpty;
    }
    if (pending.isEmpty) {
      return false;
    }
    return <String>{..._held.keys, ...pending}.length >= 2;
  }

  /// 被扣住的半成品路径，收尾时清理。
  Iterable<String> get leftovers =>
      _held.values.map((({String partPath, String sha256}) e) => e.partPath);
}

class _HashSink implements Sink<crypto.Digest> {
  crypto.Digest? digest;

  @override
  void add(crypto.Digest data) {
    digest = data;
  }

  @override
  void close() {}
}
