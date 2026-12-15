"""检查爱思助手签名的单架构 Runner，生成 iOS OTA 清单。SHIXIAOYANG，2026/12/14。"""
from __future__ import annotations

import hashlib
import html
import plistlib
import ssl
import struct
import subprocess
import tempfile
import zipfile
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlencode

BUNDLE = 'com.apex.apexduanju'
# 展示名与手机桌面一致，下载地址仍使用固定文件名 ApexDrama.ipa。
DISPLAY_NAME = '酷甜短剧'


def openssl(*args: str, data: bytes = b'') -> bytes:
    """让本地 OpenSSL 核对 CMS 内容，证书信任链和吊销状态仍由 iOS 判定。"""
    # 私人描述文件通过管道传递，不在控制台打印证书或设备信息。
    result = subprocess.run(['openssl', *args], input=data, capture_output=True, timeout=30)
    if result.returncode:
        raise ValueError('签名验证失败，请检查 IPA 或本机 OpenSSL')
    return result.stdout


def signature_slots(binary: bytes) -> dict[int, bytes]:
    """从 Runner 的 LC_CODE_SIGNATURE 读取代码目录、授权和 CMS 签名。"""
    # 本项目打包的是单架构 arm64，其他格式直接拒绝，避免错读偏移。
    if binary[:8] != bytes.fromhex('cffaedfe0c000001'):
        raise ValueError('仅支持本项目单架构 arm64 IPA')
    offset = 32
    for _ in range(struct.unpack_from('<I', binary, 16)[0]):
        command, length = struct.unpack_from('<II', binary, offset)
        if command == 0x1D:
            start, size = struct.unpack_from('<II', binary, offset + 8)
            break
        if length < 8:
            raise ValueError('Mach-O 结构无效')
        offset += length
    else:
        raise ValueError('未检测到主程序签名')

    # 签名块使用大端序。每个槽位都必须完整且唯一。
    blob = binary[start:start + size]
    magic, total, count = struct.unpack_from('>III', blob)
    if magic != 0xFADE0CC0 or total > len(blob) or count > 64:
        raise ValueError('无效的主程序签名块')
    slots = {}
    for i in range(count):
        slot, pos = struct.unpack_from('>II', blob, 12 + 8 * i)
        length = struct.unpack_from('>I', blob, pos + 4)[0]
        if length < 8 or pos + length > total or slot in slots:
            raise ValueError('签名槽损坏')
        slots[slot] = blob[pos:pos + length]
    if not {0, 5, 0x10000}.issubset(slots):
        raise ValueError('缺少签名、权限或代码目录')
    return slots


def verify_code(binary: bytes, slots: dict[int, bytes], info: bytes, resources: bytes) -> None:
    """核对 CMS 所签代码目录中的分页及关键文件摘要。"""
    # CodeDirectory 的正数槽是代码页，负数槽是权限、Info.plist 等签名输入。
    code = slots[0]
    base, ident, special, count, limit = struct.unpack_from('>5I', code, 16)
    width, algorithm, _, power = code[36:40]
    digest = {1: hashlib.sha1, 2: hashlib.sha256, 4: hashlib.sha384}.get(algorithm)
    if not digest or width != digest().digest_size or power not in (12, 14):
        raise ValueError('不支持的代码目录摘要格式')
    page = 1 << power
    if limit <= 0 or limit > len(binary) or count != (limit + page - 1) // page:
        raise ValueError('无效的签名页数')
    if code[ident:].split(b'\0', 1)[0] != BUNDLE.encode():
        raise ValueError('代码目录包名不匹配')
    for i in range(count):
        block = binary[i * page:min((i + 1) * page, limit)]
        pos = base + i * width
        if digest(block).digest() != code[pos:pos + width]:
            raise ValueError('主程序内容与签名不匹配')

    # 同时核对 XML 和可能存在的 DER 权限原文，防止只改包名或版本后发布。
    entries = {1: info, 3: resources, 5: slots[5]}
    if 7 in slots:
        entries[7] = slots[7]
    for i, data in entries.items():
        pos = base - i * width
        if i > special or pos < 0 or digest(data).digest() != code[pos:pos + width]:
            raise ValueError('应用信息、资源清单或签名权限被改动')


def verify_signer(slots: dict[int, bytes], profile: dict) -> datetime:
    """限定签名人来自当前描述文件，返回实际使用证书的失效时间。"""
    # 临时目录只存公开证书和代码目录。with 在失败时也会回收文件。
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        code = folder / 'code'
        code.write_bytes(slots[0])
        allowed = folder / 'allowed.pem'
        signer = folder / 'signer.pem'
        certificates = [ssl.DER_cert_to_PEM_cert(cert) for cert in profile['DeveloperCertificates']]
        allowed.write_text(''.join(certificates), encoding='ascii')
        openssl('cms', '-verify', '-binary', '-inform', 'DER', '-noverify', '-nointern',
                '-certfile', str(allowed), '-content', str(code), '-signer', str(signer),
                data=slots[0x10000][8:])
        dates = openssl('x509', '-noout', '-dates', '-dateopt', 'iso_8601', '-in', str(signer))
    # OpenSSL 3 以 UTC 输出，禁止用本机时区解释证书的起止时间。
    start, end = dates.decode('ascii').splitlines()
    if datetime.fromisoformat(start.split('=', 1)[1]) > datetime.now(timezone.utc):
        raise ValueError('签名证书尚未生效')
    return datetime.fromisoformat(end.split('=', 1)[1])


def inspect_ipa(path: Path) -> dict:
    """只读签名包，提取发布需要的版本、私人目录和身份指纹。"""
    # 不按文件名判断是否签名，爱思助手可能保留 unsigned 文件名。
    prefix = 'Payload/Runner.app/'
    with zipfile.ZipFile(path) as archive:
        if len(set(archive.namelist())) != len(archive.namelist()):
            raise ValueError('IPA 中存在重复条目')
        if sum(f.file_size for f in archive.infolist()) > 1024 ** 3 or archive.testzip():
            raise ValueError('IPA 文件过大或损坏')
        raw = archive.read(prefix + 'Info.plist')
        info = plistlib.loads(raw)
        if info['CFBundleIdentifier'] != BUNDLE or info['CFBundleExecutable'] != 'Runner':
            raise ValueError('不是本项目的安装包')
        embedded = archive.read(prefix + 'embedded.mobileprovision')
        binary = archive.read(prefix + 'Runner')
        resources = archive.read(prefix + '_CodeSignature/CodeResources')

    # 私人发布仅允许设备列表受限的描述文件，不打印 UDID。
    profile = plistlib.loads(openssl('cms', '-verify', '-noverify', '-binary', '-inform', 'DER', data=embedded))
    if not profile.get('ProvisionedDevices') or profile.get('ProvisionsAllDevices'):
        raise ValueError('私人 OTA 需要有授权设备列表的描述文件')
    slots = signature_slots(binary)
    verify_code(binary, slots, raw, resources)
    expiry = min(verify_signer(slots, profile), profile['ExpirationDate'].replace(tzinfo=timezone.utc))
    if expiry <= datetime.now(timezone.utc) or profile['CreationDate'].replace(tzinfo=timezone.utc) > datetime.now(timezone.utc):
        raise ValueError('签名证书或描述文件不在有效期内')

    # 兼容已用爱思助手多次覆盖的签名，签名身份和实际包名分开校验。
    entitlements = plistlib.loads(slots[5][8:])
    app = entitlements['application-identifier']
    team = entitlements['com.apple.developer.team-identifier']
    allowed = profile['Entitlements']['application-identifier']
    if team not in profile['TeamIdentifier'] or app.partition('.')[0] not in profile['ApplicationIdentifierPrefix']:
        raise ValueError('签名团队或 App ID 前缀不匹配')
    if app != allowed and not (allowed.endswith('*') and app.startswith(allowed[:-1])):
        raise ValueError('签名权限不在描述文件授权范围内')
    if app.partition('.')[2] != BUNDLE:
        print('提示：签名 App ID 后缀与包名不同，保留现有爱思签名身份，OTA 兼容性尚未验证。')
    identity = hashlib.sha256(f'{team}/{app}/{BUNDLE}'.encode()).hexdigest()
    return dict(version=info['CFBundleShortVersionString'], build=int(info['CFBundleVersion']),
                profile=hashlib.sha256(embedded).hexdigest(), identity=identity,
                expires=expiry.isoformat(), devices=len(profile['ProvisionedDevices']))


def write_ota(folder: Path, url: str, release: dict) -> None:
    """生成版本目录中的系统安装清单及首次安装页。"""
    # 安装地址固定为同版本目录，避免发布新版本时替换正在下载的内容。
    asset = {'kind': 'software-package', 'url': url + 'ApexDrama.ipa'}
    metadata = {'bundle-identifier': BUNDLE, 'bundle-version': str(release['build']),
                'kind': 'software', 'title': DISPLAY_NAME}
    manifest = {'items': [{'assets': [asset], 'metadata': metadata}]}
    (folder / 'manifest.plist').write_bytes(plistlib.dumps(manifest))
    query = urlencode({'action': 'download-manifest', 'url': url + 'manifest.plist'})
    link = html.escape('itms-services://?' + query, quote=True)
    notes = html.escape(release['notes'])
    page = f'''<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="referrer" content="no-referrer">
<meta name="robots" content="noindex,nofollow"><title>{DISPLAY_NAME} 安装</title>
<style>body{{font:17px/1.6 system-ui;max-width:32rem;margin:10vh auto;padding:24px;color:#172435}}
a{{display:block;background:#17634b;color:white;padding:12px;text-align:center;border-radius:12px;text-decoration:none}}
article{{white-space:pre-wrap;overflow-wrap:anywhere}}</style>
<h1>{DISPLAY_NAME} v{release['version']}</h1><p>请在已授权的 iPhone 上使用 Safari 打开，保留原应用。</p>
<a href="{link}">立即安装</a><article>{notes}</article></html>'''
    (folder / 'index.html').write_text(page, encoding='utf-8')
