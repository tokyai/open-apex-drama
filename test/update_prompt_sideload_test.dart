import 'package:apexduanju/services/update_prompt.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('pickSideloadScheme', () {
    test('两个都装了优先 SideStore（设备端运行，无需电脑 AltServer）', () {
      expect(
        UpdatePrompt.pickSideloadSchemeForTest(
          sideStoreInstalled: true,
          altStoreInstalled: true,
        ),
        'sidestore',
      );
    });

    test('只装 AltStore 时用 AltStore', () {
      expect(
        UpdatePrompt.pickSideloadSchemeForTest(
          sideStoreInstalled: false,
          altStoreInstalled: true,
        ),
        'altstore',
      );
    });

    test('都没装时返回 null（弹窗不给这个按钮）', () {
      expect(
        UpdatePrompt.pickSideloadSchemeForTest(
          sideStoreInstalled: false,
          altStoreInstalled: false,
        ),
        isNull,
      );
    });
  });

  group('buildSideloadInstallUrl', () {
    const String ipaUrl =
        'https://github.com/o/r/releases/download/v1.6.1/'
        'ApexDrama-1.6.1_ios_unsigned.ipa';

    test('拼直装链接，IPA 地址整体编码进 url 参数', () {
      expect(
        UpdatePrompt.buildSideloadInstallUrlForTest(
          scheme: 'sidestore',
          downloadUrl: ipaUrl,
        ),
        'sidestore://install?url=${Uri.encodeComponent(ipaUrl)}',
      );
    });

    test('无 scheme 时返回 null', () {
      expect(
        UpdatePrompt.buildSideloadInstallUrlForTest(
          scheme: null,
          downloadUrl: ipaUrl,
        ),
        isNull,
      );
    });

    test('下载地址不是 IPA 直链（回落到 Release 页面）时返回 null', () {
      expect(
        UpdatePrompt.buildSideloadInstallUrlForTest(
          scheme: 'sidestore',
          downloadUrl: 'https://github.com/o/r/releases/latest',
        ),
        isNull,
      );
    });
  });
}
