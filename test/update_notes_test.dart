import 'package:apexduanju/services/update_notes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('UpdateNotes.sanitize', () {
    test('v1.9.1 形态：保留正文与 changelog，丢掉徽章段与 PR 地址', () {
      const String raw = '## 本次更新\n'
          '\n'
          '- **修复 macOS / iOS 视频黑屏**：画面全黑；本版已恢复\n'
          '- 增加发布包校验\n'
          '\n'
          "## What's Changed\n"
          '* feat(update): Linux 接入应用内更新 by @Sxuan-Coder in '
          'https://github.com/Sxuan-Coder/open-apex-drama/pull/107\n'
          '\n'
          '## 多平台下载\n'
          '\n'
          '[![Android arm64](https://img.shields.io/badge/Android-3DDC84)](https://github.com/x/a.apk) '
          '[![Windows 安装器](https://img.shields.io/badge/Windows-0078D6)](https://github.com/x/s.exe)';

      final String notes = UpdateNotes.sanitize(raw);

      expect(notes.contains('多平台下载'), isFalse);
      expect(notes.contains('shields.io'), isFalse);
      expect(notes.contains('http'), isFalse);
      expect(notes.contains('@Sxuan-Coder'), isFalse);
      expect(notes.contains('本次更新'), isTrue);
      expect(notes.contains('修复 macOS / iOS 视频黑屏'), isTrue);
      expect(notes.contains('feat(update): Linux 接入应用内更新'), isTrue);
    });

    test('徽章段后面的同级标题与内容不被吞掉', () {
      const String raw = '## 多平台下载\n'
          '\n'
          '[![Android](https://img.shields.io/badge/Android-3DDC84)](https://github.com/x/a.apk)\n'
          '\n'
          '## 附注\n'
          '\n'
          '- 支持覆盖安装';

      expect(UpdateNotes.sanitize(raw), '## 附注\n\n- 支持覆盖安装');
    });

    test('链接只留文字，图片整段去掉', () {
      final String notes = UpdateNotes.sanitize(
        '- 详见 [发布页](https://github.com/x)，截图 ![预览](https://img/x.png) 已就绪',
      );
      expect(notes, '- 详见 发布页，截图 已就绪');
    });

    test('裸地址与署名尾巴清掉，Full Changelog 行整行丢弃', () {
      const String raw = '* 修复 by @a-b_c in https://github.com/x/pull/1\n'
          '\n'
          '**Full Changelog**: https://github.com/x/commits/v1.9.1';

      expect(UpdateNotes.sanitize(raw), '* 修复');
    });

    test('纯文字说明原样返回', () {
      const String raw = '## 本次更新\n\n- **修复**：播放\n- 优化选集';
      expect(UpdateNotes.sanitize(raw), raw);
    });

    test('空正文返回空串，交给调用方兜底文案', () {
      expect(UpdateNotes.sanitize(''), '');
      expect(UpdateNotes.sanitize('  \n\n '), '');
      expect(
        UpdateNotes.sanitize('## 多平台下载\n\n[![a](https://img/x)](https://d)'),
        '',
      );
    });
  });
}
