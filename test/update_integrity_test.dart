import 'dart:io';
import 'dart:typed_data';

import 'package:apexduanju/services/update_integrity.dart';
import 'package:apexduanju/services/update_manifest.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';

void main() {
  const String owner = 'Sxuan-Coder';
  const String repo = 'open-apex-drama';
  const String version = '1.9.2';
  const String asset =
      'https://github.com/Sxuan-Coder/open-apex-drama/releases/download/v1.9.2/ApexDrama-v1.9.2-arm64-v8a.apk';

  String? allow(String url) => UpdateIntegrity.allowedDownloadUrl(
    url,
    owner: owner,
    repo: repo,
    version: version,
  );

  group('allowedDownloadUrl', () {
    test('本仓库该版本的 Release 资产与发布页原样放行', () {
      expect(allow(asset), asset);
      expect(
        allow('https://github.com/Sxuan-Coder/open-apex-drama/releases/tag/v1.9.2'),
        'https://github.com/Sxuan-Coder/open-apex-drama/releases/tag/v1.9.2',
      );
      expect(
        allow('https://github.com/Sxuan-Coder/open-apex-drama/releases/latest'),
        'https://github.com/Sxuan-Coder/open-apex-drama/releases/latest',
      );
      expect(
        allow('https://www.github.com/Sxuan-Coder/open-apex-drama/releases/latest'),
        'https://www.github.com/Sxuan-Coder/open-apex-drama/releases/latest',
      );
    });

    test('非 https、非 GitHub 主机、带用户信息的一律拒绝', () {
      expect(allow('http://$owner.github.com/x.apk'), isNull);
      expect(allow('https://gh-proxy.com/$asset'), isNull);
      expect(allow('https://github.com.evil.example/$asset'), isNull);
      expect(allow('https://github.com@evil.example/x.apk'), isNull);
      expect(allow('file:///C:/Windows/System32/calc.exe'), isNull);
      expect(allow('ms-msdt:x'), isNull);
      expect(allow('not a url'), isNull);
      expect(allow(''), isNull);
    });

    test('别的仓库、别的版本、别的 Release 分支不放行', () {
      expect(
        allow('https://github.com/attacker/evil/releases/download/v1.9.2/x.apk'),
        isNull,
      );
      expect(
        allow('https://github.com/Sxuan-Coder/open-apex-drama/releases/download/v1.9.1/ApexDrama-v1.9.1-arm64-v8a.apk'),
        isNull,
      );
      expect(
        allow('https://github.com/Sxuan-Coder/open-apex-drama/archive/refs/tags/v1.9.2.zip'),
        isNull,
      );
      expect(
        allow('https://github.com/Sxuan-Coder/open-apex-drama/releases/tag/v1.9.1'),
        isNull,
      );
    });

    test('资产名带路径分隔符或 .. 不放行', () {
      const String base =
          'https://github.com/Sxuan-Coder/open-apex-drama/releases/download/v1.9.2';
      expect(allow('$base/..%2F..%2Fx.apk'), isNull);
      expect(allow('$base/a/b.apk'), isNull);
      expect(allow('$base/..'), isNull);
      expect(allow('$base/'), isNull);
    });
  });

  group('isReleaseAsset', () {
    test('只有 /releases/download/ 下的地址算安装包', () {
      expect(UpdateIntegrity.isReleaseAsset(asset), isTrue);
      expect(
        UpdateIntegrity.isReleaseAsset(
          'https://github.com/Sxuan-Coder/open-apex-drama/releases/tag/v1.9.2',
        ),
        isFalse,
      );
    });
  });

  group('parseDigest', () {
    const String hex =
        '89af5211e781c5bd478f4d44bd809ba214b07ee89e69947bc8cde7ad1de297ce';

    test('GitHub 的 sha256:<hex> 转成小写十六进制', () {
      expect(UpdateIntegrity.parseDigest('sha256:$hex'), hex);
      expect(UpdateIntegrity.parseDigest('sha256:${hex.toUpperCase()}'), hex);
    });

    test('缺失、算法不符、长度不符都当作没有摘要', () {
      expect(UpdateIntegrity.parseDigest(null), isNull);
      expect(UpdateIntegrity.parseDigest(''), isNull);
      expect(UpdateIntegrity.parseDigest('sha512:$hex'), isNull);
      expect(UpdateIntegrity.parseDigest('sha256:abc'), isNull);
      expect(
        UpdateIntegrity.parseDigest('sha256:${hex.substring(1)}'),
        isNull,
      );
      expect(UpdateIntegrity.parseDigest(42), isNull);
    });
  });

  group('operatorOf', () {
    test('官方直链与三家镜像各算一家，其余按主机名', () {
      expect(UpdateIntegrity.operatorOf(asset), 'official');
      expect(UpdateIntegrity.operatorOf('https://gh-proxy.com/$asset'), 'gh-proxy');
      expect(UpdateIntegrity.operatorOf('https://ghfast.top/$asset'), 'ghfast');
      expect(
        UpdateIntegrity.operatorOf(
          'https://xget.xi-xu.me/gh/Sxuan-Coder/open-apex-drama/releases/download/v1.9.2/ApexDrama-v1.9.2-arm64-v8a.apk',
        ),
        'xget',
      );
      expect(UpdateIntegrity.operatorOf('http://127.0.0.1:8080/a.apk'), '127.0.0.1');
      expect(UpdateIntegrity.operatorOf('http://localhost:8080/a.apk'), 'localhost');
    });
  });

  group('isSafeFileName', () {
    test('发布资产名与页面名段都合法', () {
      expect(UpdateIntegrity.isSafeFileName('ApexDrama-v1.9.2-arm64-v8a.apk'), isTrue);
      expect(UpdateIntegrity.isSafeFileName('ApexDrama-1.9.1_ios_unsigned.ipa'), isTrue);
      expect(UpdateIntegrity.isSafeFileName('latest'), isTrue);
    });

    test('路径分隔符、..、隐藏文件、控制字符、超长都不合法', () {
      expect(UpdateIntegrity.isSafeFileName(''), isFalse);
      expect(UpdateIntegrity.isSafeFileName('..'), isFalse);
      expect(UpdateIntegrity.isSafeFileName('../x.apk'), isFalse);
      expect(UpdateIntegrity.isSafeFileName('a/b.apk'), isFalse);
      expect(UpdateIntegrity.isSafeFileName(r'a\b.apk'), isFalse);
      expect(UpdateIntegrity.isSafeFileName('.hidden.apk'), isFalse);
      expect(UpdateIntegrity.isSafeFileName('x.apk\u0000'), isFalse);
      expect(UpdateIntegrity.isSafeFileName('${'a' * 128}.apk'), isFalse);
    });
  });

  group('isExpectedAssetName', () {
    test('每个平台只认自己的约定命名', () {
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-v1.9.2-arm64-v8a.apk',
          version: version,
          target: UpdateTarget.android,
        ),
        isTrue,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-v1.9.2-armeabi-v7a.apk',
          version: version,
          target: UpdateTarget.android,
        ),
        isTrue,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-1.9.2-windows-x64-setup.exe',
          version: version,
          target: UpdateTarget.windows,
        ),
        isTrue,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-1.9.2-windows-x64.zip',
          version: version,
          target: UpdateTarget.windows,
        ),
        isTrue,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-1.9.2-linux-x64.tar.gz',
          version: version,
          target: UpdateTarget.linux,
        ),
        isTrue,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-1.9.2-macos-universal.zip',
          version: version,
          target: UpdateTarget.macos,
        ),
        isTrue,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-1.9.2_ios_unsigned.ipa',
          version: version,
          target: UpdateTarget.ios,
        ),
        isTrue,
      );
      // APK 不能冒充 iOS 包，反之亦然。
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-v1.9.2-arm64-v8a.apk',
          version: version,
          target: UpdateTarget.ios,
        ),
        isFalse,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-1.9.2_ios_unsigned.ipa',
          version: version,
          target: UpdateTarget.android,
        ),
        isFalse,
      );
    });

    test('平台不符、版本不符、可执行脚本、页面名都不认', () {
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-v1.9.2-arm64-v8a.apk',
          version: version,
          target: UpdateTarget.windows,
        ),
        isFalse,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-1.9.2-macos-universal.zip',
          version: version,
          target: UpdateTarget.linux,
        ),
        isFalse,
      );
      // Windows 与 macOS 都用 .zip，不能只看扩展名互相放行。
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-1.9.2-macos-universal.zip',
          version: version,
          target: UpdateTarget.windows,
        ),
        isFalse,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-1.9.2-windows-x64.zip',
          version: version,
          target: UpdateTarget.macos,
        ),
        isFalse,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-v1.9.1-arm64-v8a.apk',
          version: version,
          target: UpdateTarget.android,
        ),
        isFalse,
      );
      // 1.9.2 只是 1.9.20 的前缀，不能蒙混过关。
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-v1.9.20-arm64-v8a.apk',
          version: version,
          target: UpdateTarget.android,
        ),
        isFalse,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'evil.bat',
          version: version,
          target: UpdateTarget.windows,
        ),
        isFalse,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'ApexDrama-v1.9.2-arm64-v8a.apk.bat',
          version: version,
          target: UpdateTarget.android,
        ),
        isFalse,
      );
      expect(
        UpdateIntegrity.isExpectedAssetName(
          'latest',
          version: version,
          target: UpdateTarget.android,
        ),
        isFalse,
      );
    });
  });

  group('sha256File', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('update_integrity_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('与标准向量一致', () async {
      final File file = File('${tempDir.path}${Platform.pathSeparator}abc')
        ..writeAsStringSync('abc');
      expect(
        await UpdateIntegrity.sha256File(file.path),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    });

    test('大文件分块计算结果与一次性计算一致', () async {
      final Uint8List bytes = Uint8List(3 * 1024 * 1024 + 17);
      for (int i = 0; i < bytes.length; i++) {
        bytes[i] = i & 0xFF;
      }
      final File file = File('${tempDir.path}${Platform.pathSeparator}big')
        ..writeAsBytesSync(bytes);
      expect(
        await UpdateIntegrity.sha256File(file.path),
        crypto.sha256.convert(bytes).toString(),
      );
    });
  });

  group('IntegrityGate', () {
    const String expected =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

    test('有可信摘要：对上就落盘，对不上直接作废', () {
      final IntegrityGate gate = IntegrityGate(expected);
      final ({String? promote, bool keep}) ok = gate.offer(
        operator: 'gh-proxy',
        partPath: 'p0',
        sha256: expected,
      );
      expect(ok.promote, 'p0');
      expect(ok.keep, isFalse);

      final IntegrityGate other = IntegrityGate(expected);
      final ({String? promote, bool keep}) bad = other.offer(
        operator: 'xget',
        partPath: 'p1',
        sha256: 'bb',
      );
      expect(bad.promote, isNull);
      expect(bad.keep, isFalse);
      expect(other.canStillSucceed(<String>['official']), isTrue);
      expect(other.canStillSucceed(<String>[]), isFalse);
    });

    test('没有可信摘要：先到的一份先扣住，同一家再来也不算数', () {
      final IntegrityGate gate = IntegrityGate(null);
      final ({String? promote, bool keep}) first = gate.offer(
        operator: 'gh-proxy',
        partPath: 'p0',
        sha256: 'aa',
      );
      expect(first.promote, isNull);
      expect(first.keep, isTrue);
      expect(gate.canStillSucceed(<String>['official']), isTrue);

      final ({String? promote, bool keep}) again = gate.offer(
        operator: 'gh-proxy',
        partPath: 'p0b',
        sha256: 'aa',
      );
      expect(again.promote, isNull);
      expect(again.keep, isFalse);
      // 剩下的候选全是已报到过的那一家：凑不齐两家。
      expect(gate.canStillSucceed(<String>['gh-proxy']), isFalse);
    });

    test('没有可信摘要：另一家字节一致才采纳先到的那份', () {
      final IntegrityGate gate = IntegrityGate(null);
      gate.offer(operator: 'xget', partPath: 'p0', sha256: 'aa');
      final ({String? promote, bool keep}) second = gate.offer(
        operator: 'ghfast',
        partPath: 'p1',
        sha256: 'aa',
      );
      expect(second.promote, 'p0');
      expect(second.keep, isFalse);
      // 裁决只出一次：之后再有候选报上来一律作废。
      final ({String? promote, bool keep}) late = gate.offer(
        operator: 'official',
        partPath: 'p2',
        sha256: 'bb',
      );
      expect(late.promote, isNull);
      expect(late.keep, isFalse);
    });

    test('没有可信摘要：两家不一致时继续等第三家裁决', () {
      final IntegrityGate gate = IntegrityGate(null);
      gate.offer(operator: 'xget', partPath: 'p0', sha256: 'aa');
      final ({String? promote, bool keep}) odd = gate.offer(
        operator: 'ghfast',
        partPath: 'p1',
        sha256: 'bb',
      );
      expect(odd.promote, isNull);
      expect(odd.keep, isTrue);
      expect(gate.leftovers, unorderedEquals(<String>['p0', 'p1']));
      expect(gate.canStillSucceed(<String>[]), isFalse);

      final ({String? promote, bool keep}) arbiter = gate.offer(
        operator: 'official',
        partPath: 'p2',
        sha256: 'bb',
      );
      expect(arbiter.promote, 'p1');
      expect(arbiter.keep, isFalse);
    });
  });
}
