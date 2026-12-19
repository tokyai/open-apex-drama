/// 签名服务失败在哪个环节。值即落进诊断日志的名字，改名会改变历史日志的读法。
enum SignerFailurePhase {
  /// TCP 没连上：拨号超时、连接被拒、域名解析不了。
  connect,

  /// 连上了但对端不回数据：读超时、整次请求超时。
  read,

  /// 签名服务或它前面的网关回了错误状态码。
  http,

  /// 其他：响应里没有签名、无法解析等。
  other,
}

final RegExp _httpStatus = RegExp(r'openhongguo-signer: http (\d{3})');

/// 从 SDK 的错误文本里认出签名服务失败的环节。
///
/// SDK 对签名服务的失败只给一个 `SIGNER_UNAVAILABLE`，原因全在文本里
/// （见 fork 的 `sdk/remote_signer.go`）。这里只用来归类，原文不落日志。
SignerFailurePhase signerFailurePhase(String message) {
  final String text = message.toLowerCase();
  if (_httpStatus.hasMatch(text)) {
    return SignerFailurePhase.http;
  }
  if (text.contains('dial tcp') ||
      text.contains('no such host') ||
      text.contains('connection refused')) {
    return SignerFailurePhase.connect;
  }
  if (text.contains('read tcp') ||
      text.contains('write tcp') ||
      text.contains('wsarecv') ||
      text.contains('client.timeout') ||
      text.contains('deadline exceeded')) {
    return SignerFailurePhase.read;
  }
  return SignerFailurePhase.other;
}

/// 签名服务的熔断器。
///
/// 签名服务调用失败后退回内置签名一段时间（冷却），期满后的下一次取址换回
/// 签名服务再试一次：成功就清零，失败就把冷却时间翻倍。冷却期间若内置签名
/// 也被服务端拒绝，继续等下去没有意义，冷却缩到 [rejectedDwell]，让下一次
/// 取址尽早回头探测。
///
/// 2026-12-16 之前是「失败一次，整个进程都回不到签名服务」：签名服务只抖了
/// 一下（一次建连超时），而内置签名正被门禁，之后整场会话的取址全部失败，
/// 表现为第 1 集能看、第 2 集起一直转圈。
class SignerCircuit {
  SignerCircuit({
    DateTime Function()? now,
    this.baseCooldown = defaultCooldown,
    this.maxCooldown = defaultMaxCooldown,
    this.rejectedDwell = defaultRejectedDwell,
  }) : _now = now ?? DateTime.now;

  static const Duration defaultCooldown = Duration(seconds: 30);
  static const Duration defaultMaxCooldown = Duration(minutes: 5);

  /// 内置签名也被拒之后还留多久给当前这轮重试（取址的退避是 1s / 3s / 6s）。
  static const Duration defaultRejectedDwell = Duration(seconds: 10);

  final DateTime Function() _now;
  final Duration baseCooldown;
  final Duration maxCooldown;
  final Duration rejectedDwell;

  DateTime? _cooldownUntil;
  DateTime? _failedAt;
  int _failures = 0;

  /// 此刻是否该用内置签名（熔断冷却中）。
  bool get onBuiltin {
    final DateTime? until = _cooldownUntil;
    return until != null && _now().isBefore(until);
  }

  /// 连续失败次数；探测成功后归零。
  int get failures => _failures;

  /// 上一次签名服务失败之后过去的时长；从没失败过为 null。
  Duration? get sinceFailure {
    final DateTime? failedAt = _failedAt;
    return failedAt == null ? null : _now().difference(failedAt);
  }

  /// 签名服务调用失败，返回本次的冷却时长。
  ///
  /// 冷却中的重复失败（并发的几个请求同时失败）不重复计数，也不顺延冷却。
  Duration trip() {
    final DateTime now = _now();
    if (!onBuiltin) {
      _failures++;
      _cooldownUntil = now.add(cooldownFor(_failures));
    }
    _failedAt = now;
    return cooldownFor(_failures);
  }

  /// 第 [failures] 次连续失败对应的冷却时长。
  Duration cooldownFor(int failures) {
    Duration cooldown = baseCooldown;
    for (int i = 1; i < failures && cooldown < maxCooldown; i++) {
      cooldown *= 2;
    }
    return cooldown > maxCooldown ? maxCooldown : cooldown;
  }

  /// 内置签名也被服务端拒绝：把冷却缩到 [rejectedDwell]，只缩不延。
  void builtinRejected() {
    final DateTime? until = _cooldownUntil;
    if (until == null || !onBuiltin) {
      return;
    }
    final DateTime sooner = _now().add(rejectedDwell);
    if (sooner.isBefore(until)) {
      _cooldownUntil = sooner;
    }
  }

  /// 探测成功：回到签名服务，失败计数归零。
  void reset() {
    _failures = 0;
    _cooldownUntil = null;
    _failedAt = null;
  }
}
