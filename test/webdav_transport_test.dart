import 'package:apexduanju/services/webdav_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const List<String> localHosts = <String>[
    'http://192.168.1.10:5005/dav',
    'http://10.0.0.2/dav/',
    'http://172.16.4.4/dav',
    'http://172.31.255.254/dav',
    'http://127.0.0.1:8080/dav',
    'http://localhost:8080/dav',
    'http://nas/dav',
    'http://my-nas/dav/',
    'http://nas.local:5005/dav',
    'http://nas.lan/dav',
    'http://nas.home.arpa/dav',
    'http://[fe80::1]:5005/dav',
    'http://[fd00::1]:5005/dav',
    'http://[::1]:8080/dav',
    'http://192.168.1.1',
  ];

  const List<String> publicHosts = <String>[
    'http://dav.jianguoyun.com/dav/',
    'http://nas.example.com:5005/dav',
    'http://8.8.8.8/dav',
    // 刚好落在私网段之外。
    'http://172.32.0.1/dav',
    'http://192.169.0.1/dav',
    'http://11.0.0.1/dav',
    'http://[2001:db8::1]/dav',
    // 以私网地址开头的主机名，不能被前缀骗过。
    'http://192.168.1.1.example.com/dav',
  ];

  group('plaintextHttpWarning', () {
    test('局域网地址用明文 HTTP 不提示（自建 NAS 是设计用途）', () {
      for (final String url in localHosts) {
        expect(plaintextHttpWarning(url), isNull, reason: url);
      }
    });

    test('https 不提示', () {
      expect(plaintextHttpWarning('https://dav.jianguoyun.com/dav/'), isNull);
      expect(plaintextHttpWarning('https://192.168.1.10/dav'), isNull);
    });

    test('公网地址用明文 HTTP 给出风险提示', () {
      for (final String url in publicHosts) {
        expect(plaintextHttpWarning(url), isNotNull, reason: url);
      }
      expect(plaintextHttpWarning('  http://nas.example.com/dav  '), isNotNull);
    });

    test('不是 HTTP 地址时不出提示，格式错误交给表单校验', () {
      expect(plaintextHttpWarning(''), isNull);
      expect(plaintextHttpWarning('ftp://x'), isNull);
      expect(plaintextHttpWarning('dav.example.com'), isNull);
      expect(plaintextHttpWarning('http://'), isNull);
    });
  });
}
