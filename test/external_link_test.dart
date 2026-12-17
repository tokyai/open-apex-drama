import 'package:apexduanju/services/external_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('externalUri', () {
    test('http / https 原样放行（scheme 不区分大小写）', () {
      const String https = 'https://github.com/Sxuan-Coder/open-apex-drama';
      expect(externalUri(https), Uri.parse(https));
      const String http = 'HTTP://Example.com/a?b=1';
      expect(externalUri(http), Uri.parse(http));
    });

    test('本地文件、自定义协议、脚本协议一律不拉起', () {
      expect(externalUri('file:///C:/Windows/System32/calc.exe'), isNull);
      expect(externalUri('ms-msdt:x'), isNull);
      expect(externalUri('search-ms:query=x'), isNull);
      expect(externalUri('javascript:alert(1)'), isNull);
      expect(externalUri('intent://scan/#Intent;scheme=zxing;end'), isNull);
    });

    test('非法链接与没有主机的地址当作无效', () {
      expect(externalUri('not a url'), isNull);
      expect(externalUri('https:///no-host'), isNull);
      expect(externalUri(''), isNull);
    });
  });
}
