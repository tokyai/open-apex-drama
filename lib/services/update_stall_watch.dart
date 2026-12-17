import 'dart:async';
import 'dart:io';

/// 无进度计时：一次性计时器，每收到一块数据就重置一次——只有「连续
/// [timeout] 收不到任何字节」才算卡死。
///
/// 不要改回 `Timer.periodic`：那会退化成「整体下载必须在 timeout 内完成」，
/// 慢速或大包一律被掐断（issue #114）。
class StallWatch {
  StallWatch(this._timeout, this._done);

  final Duration _timeout;

  /// 超时后被置为失败的 completer。
  final Completer<void> _done;

  Timer? _timer;

  /// 收到数据：重新计时。
  void touch() {
    _timer?.cancel();
    _timer = Timer(_timeout, () {
      if (!_done.isCompleted) {
        _done.completeError(const SocketException('download stalled'));
      }
    });
  }

  void cancel() => _timer?.cancel();
}
