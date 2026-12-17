import 'dart:async';
import 'dart:io';

import 'update_integrity.dart';
import 'update_stall_watch.dart';

/// 直连下载的阶段：界面据此切换提示文案。
enum UpdatePhase { downloading, verifying }

/// 一轮并发下载。
///
/// 所有候选同时发起；每路下完先算 SHA-256 再交给 [IntegrityGate]，第一个
/// 通过校验的候选改名为正式文件并写下已校验标记，其余流作废。没有候选
/// 通过校验时返回 null，且不留下任何文件。
class UpdateRace {
  UpdateRace({
    required List<String> urls,
    required this.savePath,
    required this.gate,
    this.onProgress,
    this.onPhase,
  }) {
    _urls = urls;
    for (int i = 0; i < urls.length; i++) {
      _pending[i] = UpdateIntegrity.operatorOf(urls[i]);
    }
  }

  late final List<String> _urls;
  final String savePath;
  final IntegrityGate gate;
  final void Function(double progress)? onProgress;
  final void Function(UpdatePhase phase)? onPhase;
  final Completer<String?> _winner = Completer<String?>();

  /// 还没出结果的候选：序号 → 来源归属。算摘要期间也算「没出结果」，
  /// 否则会被误判成「剩下的候选凑不齐」而提前判负。
  final Map<int, String> _pending = <int, String>{};

  bool _verifying = false;

  /// 已裁决出胜者、正在改名：这期间不能因为「没有候选了」判负。
  bool _committing = false;

  double _best = 0;

  String partPath(int i) => '$savePath.$i.part';

  /// 跑完这一轮：第一个通过校验的候选的正式路径，或 null。
  Future<String?> run(HttpClient client, {required Duration stallTimeout}) async {
    if (_urls.isEmpty) {
      return null;
    }
    for (int i = 0; i < _urls.length; i++) {
      unawaited(_runOne(i, client, stallTimeout));
    }
    final String? result = await _winner.future;
    // 落选流收到下一块数据才会自己收尾；这里兜底清一遍半成品。
    for (int i = 0; i < _urls.length; i++) {
      await _deletePart(partPath(i));
    }
    return result;
  }

  Future<void> _runOne(int i, HttpClient client, Duration stallTimeout) async {
    final String operator = _pending[i]!;
    final String partPath = this.partPath(i);
    final String? done = await _download(
      _urls[i],
      partPath,
      client,
      stallTimeout: stallTimeout,
      onProgress: (double value) {
        final double? report = _report(value);
        if (report != null) {
          onProgress?.call(report);
        }
      },
      isCancelled: () => _winner.isCompleted,
    );
    if (done == null) {
      _pending.remove(i);
      _settle();
      return;
    }
    if (!_verifying) {
      _verifying = true;
      onPhase?.call(UpdatePhase.verifying);
    }
    // 胜者落盘后的兜底清理可能已经删掉这一份：算不出摘要按落选处理。
    final String digest;
    try {
      digest = await UpdateIntegrity.sha256File(done);
    } catch (_) {
      await _deletePart(done);
      _pending.remove(i);
      _settle();
      return;
    }
    _pending.remove(i);
    if (_winner.isCompleted) {
      await _deletePart(done);
      _settle();
      return;
    }
    final ({String? promote, bool keep}) verdict = gate.offer(
      operator: operator,
      partPath: done,
      sha256: digest,
    );
    if (verdict.promote == null) {
      // 没被采纳：扣住的留着等下一家，作废的删掉。
      if (!verdict.keep) {
        await _deletePart(done);
      }
      _settle();
      return;
    }
    _committing = true;
    // 触发裁决的这份只是见证：被采纳的是先前扣住的另一份时，它不落盘。
    if (verdict.promote != done) {
      await _deletePart(done);
    }
    final bool committed = await _commit(verdict.promote!, digest);
    _committing = false;
    if (committed) {
      if (!_winner.isCompleted) {
        _winner.complete(savePath);
      }
      return;
    }
    _settle();
  }

  /// 剩下的候选再怎么等也凑不齐校验条件：判负。
  void _settle() {
    if (!_winner.isCompleted &&
        !_committing &&
        !gate.canStillSucceed(_pending.values)) {
      _winner.complete(null);
    }
  }

  /// 进度比当前最快的高才上报；-1（长度未知）只在尚无已知进度时上报。
  double? _report(double value) {
    if (value < 0 ? _best > 0 : value <= _best) {
      return null;
    }
    _best = value < 0 ? 0 : value;
    return value;
  }

  /// 下载一路候选到 [partPath]，完整收完返回 [partPath]；失败、被取消或
  /// 被判卡死返回 null（半成品已清理）。不改名：落盘由裁决统一安排。
  static Future<String?> _download(
    String url,
    String partPath,
    HttpClient client, {
    required Duration stallTimeout,
    required void Function(double progress) onProgress,
    required bool Function() isCancelled,
  }) async {
    final HttpClientResponse? response = await _open(url, client);
    if (response == null) {
      return null;
    }
    return _save(
      response,
      partPath,
      stallTimeout: stallTimeout,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }

  /// 建连并校验状态码；任何失败返回 null（响应体已排空，连接可复用）。
  static Future<HttpClientResponse?> _open(
    String url,
    HttpClient client,
  ) async {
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
      return response;
    } catch (_) {
      return null;
    }
  }

  /// 把响应流写进 [partPath]，带无进度超时；完整收完返回 [partPath]。
  static Future<String?> _save(
    HttpClientResponse response,
    String partPath, {
    required Duration stallTimeout,
    required void Function(double progress) onProgress,
    required bool Function() isCancelled,
  }) async {
    final IOSink sink;
    try {
      sink = File(partPath).openWrite();
    } catch (_) {
      return null;
    }
    final int? total = response.contentLength > 0
        ? response.contentLength
        : null;
    final Completer<void> done = Completer<void>();
    final StallWatch stall = StallWatch(stallTimeout, done);
    int received = 0;
    StreamSubscription<List<int>>? sub;
    try {
      stall.touch();
      sub = response.listen(
        (List<int> chunk) {
          if (isCancelled()) {
            sub?.cancel();
            if (!done.isCompleted) {
              done.complete();
            }
            return;
          }
          received += chunk.length;
          sink.add(chunk);
          stall.touch();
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
      sub = null;
      await sink.flush();
      await sink.close();
      // 已有别的候选先通过校验：丢弃自己的半截文件。
      if (isCancelled()) {
        await _deletePart(partPath);
        return null;
      }
      return partPath;
    } catch (_) {
      // stall 超时等失败路径也必须取消响应订阅，否则迟到数据会写进已
      // 关闭的 sink，抛出未处理的 StateError。
      await sub?.cancel();
      sub = null;
      await sink.close().catchError((Object _) => sink);
      await _deletePart(partPath);
      return null;
    } finally {
      stall.cancel();
    }
  }

  /// 把通过校验的半成品改名为正式文件，并写下已校验标记（[digest] 是
  /// 裁决时算出的 SHA-256）。
  Future<bool> _commit(String partPath, String digest) async {
    try {
      final File target = File(savePath);
      if (await target.exists()) {
        await target.delete();
      }
      await File(partPath).rename(savePath);
      await File('$savePath.sha256').writeAsString(digest);
      return true;
    } catch (_) {
      // 改名失败（Windows 上目标被占用等）：这份不留在临时目录里。
      await _deletePart(partPath);
      return false;
    }
  }

  static Future<void> _deletePart(String partPath) async {
    final File partial = File(partPath);
    if (await partial.exists()) {
      await partial.delete().catchError((Object _) => partial);
    }
  }
}
