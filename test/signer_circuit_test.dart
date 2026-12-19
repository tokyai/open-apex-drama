import 'package:flutter_test/flutter_test.dart';

import 'package:apexduanju/data/remote/signer_circuit.dart';

/// 签名服务的熔断：失败后退回内置签名一段时间，期满放行一次探测。
void main() {
  late DateTime now;
  late SignerCircuit circuit;

  setUp(() {
    now = DateTime.utc(2026, 12, 16, 15, 46);
    circuit = SignerCircuit(now: () => now);
  });

  test('失败后进入冷却，冷却期满自动放行', () {
    expect(circuit.onBuiltin, isFalse);

    final Duration cooldown = circuit.trip();

    expect(const Duration(seconds: 30), cooldown);
    expect(circuit.onBuiltin, isTrue);
    now = now.add(const Duration(seconds: 29));
    expect(circuit.onBuiltin, isTrue);
    now = now.add(const Duration(seconds: 1));
    expect(circuit.onBuiltin, isFalse);
  });

  test('连续失败冷却时间翻倍，封顶 5 分钟', () {
    expect(const Duration(seconds: 30), circuit.trip());
    now = now.add(const Duration(seconds: 31));
    expect(const Duration(seconds: 60), circuit.trip());
    now = now.add(const Duration(seconds: 61));
    expect(const Duration(seconds: 120), circuit.trip());
    now = now.add(const Duration(seconds: 121));
    expect(const Duration(seconds: 240), circuit.trip());
    now = now.add(const Duration(seconds: 241));
    expect(const Duration(seconds: 300), circuit.trip());
    now = now.add(const Duration(seconds: 301));
    expect(const Duration(seconds: 300), circuit.trip());
    expect(6, circuit.failures);
  });

  test('冷却期内的重复失败不重复计数，也不顺延冷却', () {
    circuit.trip();
    now = now.add(const Duration(seconds: 5));

    final Duration cooldown = circuit.trip();

    expect(1, circuit.failures);
    expect(const Duration(seconds: 30), cooldown);
    // 距第一次失败 31 秒：没有被第二次失败拖到 35 秒。
    now = now.add(const Duration(seconds: 26));
    expect(circuit.onBuiltin, isFalse);
  });

  test('冷却期内内置签名被拒会缩短冷却', () {
    circuit.trip();
    now = now.add(const Duration(seconds: 3));

    circuit.builtinRejected();

    expect(circuit.onBuiltin, isTrue);
    now = now.add(const Duration(seconds: 10));
    expect(circuit.onBuiltin, isFalse);
    expect(1, circuit.failures);
  });

  test('内置签名被拒只会缩短冷却，不会延长', () {
    circuit.builtinRejected();
    expect(circuit.onBuiltin, isFalse);

    circuit.trip();
    now = now.add(const Duration(seconds: 28));

    circuit.builtinRejected();

    // 越过原本的 30 秒：没有因为这次拒绝被延到第 38 秒。
    now = now.add(const Duration(seconds: 3));
    expect(circuit.onBuiltin, isFalse);
  });

  test('探测成功后清零', () {
    circuit.trip();
    now = now.add(const Duration(seconds: 31));
    circuit.trip();
    expect(Duration.zero, circuit.sinceFailure);

    circuit.reset();

    expect(0, circuit.failures);
    expect(circuit.onBuiltin, isFalse);
    expect(circuit.sinceFailure, isNull);
  });

  test('按 SDK 报错文本分辨签名服务失败的环节', () {
    expect(
      SignerFailurePhase.connect,
      signerFailurePhase(
        'openhongguo: signer unavailable: openhongguo-signer: Post '
        '"https://sign.example/feature-hash": dial tcp 203.0.113.10:443: '
        'connectex: A connection attempt failed because the connected party '
        'did not properly respond',
      ),
    );
    expect(
      SignerFailurePhase.read,
      signerFailurePhase(
        'openhongguo: signer unavailable: openhongguo-signer: Post '
        '"https://sign.example/feature-hash": read tcp '
        '192.0.2.2:51000->203.0.113.10:443: wsarecv: A connection attempt '
        'failed',
      ),
    );
    expect(
      SignerFailurePhase.read,
      signerFailurePhase(
        'openhongguo-signer: context deadline exceeded '
        '(Client.Timeout exceeded while awaiting headers)',
      ),
    );
    expect(
      SignerFailurePhase.http,
      signerFailurePhase('openhongguo-signer: HTTP 429'),
    );
    expect(
      SignerFailurePhase.other,
      signerFailurePhase('openhongguo-signer: no signature returned'),
    );
    expect(SignerFailurePhase.other, signerFailurePhase('signer down'));
  });
}
