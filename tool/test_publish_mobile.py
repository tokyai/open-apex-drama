"""移动端正式发布回归测试，不依赖 SSH、私钥或手机。SHIXIAOYANG，2026/12/14。"""
from __future__ import annotations

import hashlib
import io
import json
import os
import plistlib
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch
from xml.etree import ElementTree

import activate_mobile
import ios_ota
import publish_mobile


class MobilePublishTest(unittest.TestCase):
    """用临时目录模拟静态服务器，检查版本切换边界。"""

    def setUp(self) -> None:
        """建立已发布的旧版本及独立的上传目录。"""
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.latest = self.root / 'latest.json'
        self.release = publish_mobile.release_info('1.9.1', 'ios')
        self.release['identity'] = 'same'
        self.old = dict(self.release, version='1.9.0', build=190)
        self.latest.write_text(json.dumps(self.old), encoding='utf-8')
        self.stage = '.upload-test'
        self.folder = self.root / self.stage

    def upload(self) -> None:
        """模拟上传后尚未激活的版本。"""
        self.change('prepare', '191')
        path = self.folder / 'ApexDrama.ipa'
        path.write_bytes(b'fake-ipa')
        files = {path.name: publish_mobile.file_info(path)}
        payload = json.dumps({'release': self.release, 'files': files}).encode()
        (self.folder / 'release.json').write_bytes(payload)
        self.digest = hashlib.sha256(payload).hexdigest()

    def change(self, action: str, expected: str = '') -> None:
        """模拟远端处理一次独立的发布请求。"""
        activate_mobile.change(self.root, action, self.stage, '1.9.1', expected)

    def test_only_activated_release_becomes_visible(self) -> None:
        """网络校验前旧清单保持有效，原包重试可恢复中断的发布。"""
        self.upload()
        self.change('stage')
        self.assertEqual(json.loads(self.latest.read_text()), self.old)
        self.upload()
        self.change('stage')
        self.change('activate', self.digest)
        self.assertEqual(json.loads(self.latest.read_text(encoding='utf-8')), self.release)
        with self.assertRaises(ValueError):
            self.change('prepare', '191')
        with self.assertRaises(ValueError):
            self.change('prepare', '189')

    def test_rejects_changed_signing_identity(self) -> None:
        """不允许用其他签名身份覆盖原有用户。"""
        self.release['identity'] = 'different'
        self.upload()
        with self.assertRaises(ValueError):
            self.change('stage')
        self.assertEqual(json.loads(self.latest.read_text()), self.old)

    def test_incomplete_upload_keeps_old_manifest(self) -> None:
        """损坏包无法切换到最新版本。"""
        self.upload()
        (self.folder / 'ApexDrama.ipa').write_bytes(b'short')
        with self.assertRaises(ValueError):
            self.change('stage')
        self.assertEqual(json.loads(self.latest.read_text()), self.old)

    def test_racing_release_cannot_roll_back_latest(self) -> None:
        """校验期间若有新版上线，旧任务不得覆盖新版。"""
        self.upload()
        self.change('stage')
        self.latest.write_text(json.dumps(dict(self.release, build=192)))
        with self.assertRaises(ValueError):
            self.change('activate', self.digest)
        self.assertEqual(json.loads(self.latest.read_text())['build'], 192)

    def test_http_wrong_content_is_rejected(self) -> None:
        """响应大小一致也要检查摘要。"""
        self.upload()
        expected = publish_mobile.file_info(self.folder / 'ApexDrama.ipa')
        with self.assertRaises(ValueError):
            publish_mobile.verify_stream(io.BytesIO(b'fake-apk'), expected)
        publish_mobile.verify_stream(io.BytesIO(b'fake-ipa'), expected)

    def test_ota_targets_real_bundle_and_escapes_notes(self) -> None:
        """清单使用实际包名和构建号，网页中的日志不可执行。"""
        self.release['notes'] = '<script>alert(1)</script>'
        base = 'https://example.invalid/ios/releases/1.9.1/'
        ios_ota.write_ota(self.root, base, self.release)
        item = plistlib.loads((self.root / 'manifest.plist').read_bytes())['items'][0]
        self.assertEqual(item['metadata']['bundle-identifier'], ios_ota.BUNDLE)
        self.assertEqual(item['metadata']['bundle-version'], '191')
        self.assertEqual(item['assets'][0]['url'], base + 'ApexDrama.ipa')
        page = (self.root / 'index.html').read_text(encoding='utf-8')
        self.assertNotIn('<script>', page)
        self.assertIn('itms-services://?action=download-manifest&amp;url=', page)

    def test_ios_and_ota_use_android_display_name(self) -> None:
        """桌面、系统安装提示和首次安装页应显示同一个应用名。"""
        # 以 Android 桌面名称为准，避免改名时遗漏 iOS 原生资源。
        android = ElementTree.parse(publish_mobile.ROOT / 'android/app/src/main/AndroidManifest.xml')
        application = android.find('application')
        self.assertIsNotNone(application)
        name = application.attrib['{http://schemas.android.com/apk/res/android}label']
        info = plistlib.loads((publish_mobile.ROOT / 'ios/Runner/Info.plist').read_bytes())
        self.assertEqual(info['CFBundleDisplayName'], name)
        self.assertEqual(info['CFBundleName'], name)

        # 核对实际生成的清单与网页，避免只改了一处展示文案。
        ios_ota.write_ota(self.root, 'https://example.invalid/ios/releases/1.9.1/', self.release)
        manifest = plistlib.loads((self.root / 'manifest.plist').read_bytes())
        page = (self.root / 'index.html').read_text(encoding='utf-8')
        self.assertEqual(manifest['items'][0]['metadata']['title'], name)
        self.assertIn(f'<title>{name} 安装</title>', page)
        self.assertIn(f'<h1>{name} v1.9.1</h1>', page)

    def test_ssh_and_scp_use_same_pinned_configuration(self) -> None:
        """非默认端口也要使用同一份主机校验配置。"""
        config = self.root / 'ssh_config'
        config.write_text('Host example', encoding='utf-8')
        settings = {'APEX_SSH_CONFIG': str(config), 'APEX_SSH_PORT': '2222'}
        with patch.dict(os.environ, settings):
            options = publish_mobile.ssh_options()
            self.assertIn('StrictHostKeyChecking=yes', options)
            self.assertIn('BatchMode=yes', options)
            self.assertIn(str(config.resolve()), options)
            self.assertIn('Port=2222', options)
            os.environ['APEX_SSH_PORT'] = '65536'
            with self.assertRaises(ValueError):
                publish_mobile.ssh_options()

    def test_activation_needs_successful_public_readback(self) -> None:
        """区分版本文件校验失败和切换成功后清单回读失败。"""
        self.folder.mkdir()
        (self.folder / 'ApexDrama.ipa').write_bytes(b'pkg')
        settings = {'APEX_SSH_HOST': 'example', 'APEX_APP_ROOT': '/srv/apex-app'}
        base = 'https://example.invalid/apex-app/'
        with patch.dict(os.environ, settings), patch('publish_mobile.remote') as remote, \
                patch('subprocess.run'), patch('publish_mobile.verify_https') as verify:
            verify.side_effect = ValueError('文件摘要错误')
            with self.assertRaisesRegex(ValueError, '文件摘要错误'):
                publish_mobile.publish(self.folder, 'ios/test', self.release, base)
            self.assertEqual([call.args[1] for call in remote.call_args_list], ['prepare', 'stage'])
            (self.folder / 'release.json').unlink()
            verify.side_effect = [None, OSError('offline')]
            with self.assertRaisesRegex(ValueError, '已切换清单'):
                publish_mobile.publish(self.folder, 'ios/test', self.release, base)
            self.assertEqual(remote.call_args.args[1], 'activate')
            self.assertIn('latest.json', verify.call_args.args[1])

    def test_android_requires_both_abis(self) -> None:
        """在临时目录构造两个分包，缺一个时拒绝生成 Android 清单。"""
        self.folder.mkdir()
        for abi in publish_mobile.ABIS:
            apk = self.root / f'ApexDrama-v1.9.1-{abi}.apk'
            with zipfile.ZipFile(apk, 'w') as archive:
                archive.writestr(f'lib/{abi}/libapp.so', abi)
        channel, release = publish_mobile.prepare_android('1.9.1', self.root, self.folder)
        self.assertEqual(channel, 'android')
        self.assertEqual(set(release['files']), set(publish_mobile.ABIS))
        apk.unlink()
        with self.assertRaises(FileNotFoundError):
            publish_mobile.prepare_android('1.9.1', self.root, self.folder)


if __name__ == '__main__':
    unittest.main()
