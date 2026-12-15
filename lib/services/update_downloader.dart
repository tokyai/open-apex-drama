import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'update_mirror_probe.dart';
import 'update_mirrors.dart';

/// 应用内下载更新包。
///
/// 启动后 [UpdateMirrorProbe] 会在后台测速三个镜像；下载时所有候选地址
/// （镜像 + 官方直链）同时发起，谁先下完用谁，其余立即取消。安装包只有
/// 二十兆左右，瓶颈在中转站带宽而非用户带宽，并发比逐个重试快得多。
/// 全部失败返回 null，由调用方降级为打开网页下载。
///
/// 镜像格式见 [UpdateMirrors]。
class UpdateDownloader {
  const UpdateDownloader._();

  /// 下载候选 URL：按 [order]（测速顺序）排列，官方直链始终最后。
  static List<String> candidateUrls(String assetUrl, {List<String>? order}) {
    return UpdateMirrors.candidates(assetUrl, order: order);
  }

  /// 流式下载到临时目录，成功返回文件完整路径。
  ///
  /// [onProgress] 参数 0.0~1.0（服务端未返回长度时上报 -1 表示不确定），
  /// 取所有并发流里最快的那个。单个候选连接超时 15s、连续 [stallTimeout]
  /// 收不到字节才判定卡死；全部候选失败才返回 null。
  static Future<String?> download(
    String assetUrl, {
    String? fileName,
    void Function(double progress)? onProgress,
    HttpClient? client,

    /// 连续多久收不到数据判定该候选卡死；测试注入用。
    Duration stallTimeout = const Duration(seconds: 30),

    /// 测试注入用；默认系统临时目录。
    Directory? directory,

    /// 测试注入用；默认中转站 + 官方直链（见 [candidateUrls]）。
    List<String>? urls,
  }) async {
    final String name = fileName ?? assetUrl.split('/').last.split('?').first;
    final Directory dir = directory ?? await getTemporaryDirectory();
    final String savePath =
        '${dir.path}${Platform.pathSeparator}apexduanju-update-$name';

    // 已完整下载过（文件名含版本，不会串版本）就直接复用：安装授权失败
    // 后用户再次点击更新时无需重新下载。下载中写入 .part，完成才改名，
    // 因此存在即代表文件完整。
    final File cached = File(savePath);
    if (await cached.exists() && await cached.length() > 0) {
      onProgress?.call(1);
      return savePath;
    }

    final List<String>? order = urls == null
        ? await UpdateMirrorProbe.preferredOrder()
        : null;
    final List<String> candidates =
        urls ?? candidateUrls(assetUrl, order: order);
    return _raceDownload(
      candidates,
      savePath,
      onProgress,
      client,
      stallTimeout: stallTimeout,
    );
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

  /// 所有候选并发下载，首个完成者胜出并落为正式文件，其余流作废。
  static Future<String?> _raceDownload(
    List<String> urls,
    String savePath,
    void Function(double progress)? onProgress,
    HttpClient? externalClient, {
    required Duration stallTimeout,
  }) async {
    final HttpClient client = externalClient ?? HttpClient();
    client.connectionTimeout = const Duration(seconds: 15);
    try {
      final Completer<String?> winner = Completer<String?>();
      final _RaceState state = _RaceState(urls.length);
      for (int i = 0; i < urls.length; i++) {
        unawaited(
          _tryDownload(
            urls[i],
            savePath,
            '$savePath.$i.part',
            client,
            onProgress: (double value) {
              final double? report = state.report(value);
              if (report != null) {
                onProgress?.call(report);
              }
            },
            isCancelled: () => winner.isCompleted,
            stallTimeout: stallTimeout,
          ).then((String? path) {
            if (path != null) {
              if (!winner.isCompleted) {
                winner.complete(path);
              }
            } else if (state.allSettled() && !winner.isCompleted) {
              winner.complete(null);
            }
          }),
        );
      }
      return await winner.future;
    } finally {
      // force 关闭会掐断落选流还在传输的连接。
      if (externalClient == null) {
        client.close(force: true);
      }
    }
  }

  static Future<String?> _tryDownload(
    String url,
    String savePath,
    String partPath,
    HttpClient client, {
    required void Function(double progress) onProgress,
    required bool Function() isCancelled,
    required Duration stallTimeout,
  }) async {
    try {
      final HttpClientRequest request = await client.getUrl(Uri.parse(url));
      request.headers.set(HttpHeaders.userAgentHeader, 'ApexDrama-App');
      request.followRedirects = true;
      final HttpClientResponse response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().catchError((Object _) => response);
        return null;
      }
      final int? total = response.contentLength > 0
          ? response.contentLength
          : null;
      final IOSink sink = File(partPath).openWrite();
      int received = 0;
      Timer? stall;
      try {
        final Completer<void> done = Completer<void>();
        // 一次性计时器，每收到一块数据就重置：只有「连续 stallTimeout
        // 收不到任何字节」才算卡死。用 Timer.periodic 会退化成「整体下载
        // 必须在 stallTimeout 内完成」，慢速或大包一律被掐断。
        void resetStall() {
          stall?.cancel();
          stall = Timer(stallTimeout, () {
            if (!done.isCompleted) {
              done.completeError(const SocketException('download stalled'));
            }
          });
        }

        resetStall();
        late StreamSubscription<List<int>> sub;
        sub = response.listen(
          (List<int> chunk) {
            if (isCancelled()) {
              sub.cancel();
              if (!done.isCompleted) {
                done.complete();
              }
              return;
            }
            received += chunk.length;
            sink.add(chunk);
            resetStall();
            onProgress(
              total == null ? -1 : (received / total).clamp(0.0, 1.0),
            );
          },
          onDone: () {
            if (!done.isCompleted) {
              done.complete();
            }
          },
          onError: (Object error) {
            if (!done.isCompleted) {
              done.completeError(error);
            }
          },
          cancelOnError: true,
        );
        await done.future;
        await sub.cancel();
        await sink.flush();
        await sink.close();
        // 已有别的候选先下完：丢弃自己的半截文件，不覆盖胜出的正式文件。
        if (isCancelled()) {
          await _deletePart(partPath);
          return null;
        }
        // 完整收完才改名为正式文件，避免下次误复用半截包。
        final File target = File(savePath);
        if (await target.exists()) {
          await target.delete();
        }
        await File(partPath).rename(savePath);
        return savePath;
      } catch (_) {
        await sink.close().catchError((Object _) => sink);
        await _deletePart(partPath);
        return null;
      } finally {
        stall?.cancel();
      }
    } catch (_) {
      return null;
    }
  }

  static Future<void> _deletePart(String partPath) async {
    final File partial = File(partPath);
    if (await partial.exists()) {
      await partial.delete().catchError((Object _) => partial);
    }
  }
}

/// 并发下载的共享状态：进度只上报最快的流，并统计是否全部失败。
class _RaceState {
  _RaceState(this._total);

  final int _total;
  double _best = 0;
  int _settled = 0;

  /// 进度比当前最快的高才上报；-1（长度未知）只在尚无已知进度时上报。
  double? report(double value) {
    if (value < 0 ? _best > 0 : value <= _best) {
      return null;
    }
    _best = value < 0 ? 0 : value;
    return value;
  }

  bool allSettled() => ++_settled >= _total;
}
