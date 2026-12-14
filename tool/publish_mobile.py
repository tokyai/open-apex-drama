"""通过 SSH 上传分平台产物，通过 HTTPS 校验后切换 latest.json。SHIXIAOYANG，2026/12/14。"""
from __future__ import annotations

import argparse
import hashlib
import http.client
import io
import json
import os
import re
import shlex
import shutil
import subprocess
import struct
import sys
import tempfile
import uuid
import zipfile
from pathlib import Path
from urllib.parse import urlsplit

from ios_ota import BUNDLE, inspect_ipa, write_ota

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_URL = 'https://104.233.232.238:8443/apex-app/'
ABIS = ('arm64-v8a', 'armeabi-v7a')


def file_info(path: Path) -> dict:
    """分块计算摘要，避免把整个 APK 或 IPA 放进内存。"""
    size = path.stat().st_size
    if not 0 < size <= 512 * 1024 * 1024:
        raise ValueError('安装文件大小不合法')
    with path.open('rb') as stream:
        digest = hashlib.file_digest(stream, 'sha256').hexdigest()
    return {'sha256': digest, 'size': size}


def release_info(version: str, platform: str) -> dict:
    """按项目的正式版本规则取构建号和唯一的更新说明。"""
    if not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]', version):
        raise ValueError('版本号必须为 x.y.z，patch 只能一位')
    major, minor, patch = map(int, version.split('.'))
    updates = json.loads((ROOT / 'updates.json').read_text(encoding='utf-8-sig'))
    notes = updates.get(version, {}).get('notes')
    if not isinstance(notes, str) or not notes.strip():
        raise ValueError(f'updates.json 缺少正式版 {version} 的更新说明')
    return dict(version=version, build=major * 100 + minor * 10 + patch,
                platform=platform, bundleId=BUNDLE, notes=notes, files={})


def prepare_ios(ipa: Path, folder: Path, base: str) -> tuple[str, dict]:
    """复制到临时目录后检查同一份字节，原始文件不会被修改。"""
    target = folder / 'ApexDrama.ipa'
    shutil.copyfile(ipa, target)
    info = inspect_ipa(target)
    release = release_info(info['version'], 'ios')
    if info['build'] != release['build']:
        raise ValueError('包内构建号与项目版本规则不一致')
    release.update(identity=info['identity'], expires=info['expires'])
    release['files']['ios'] = file_info(target)
    channel = 'ios/' + info['profile']
    url = f"{base}{channel}/releases/{release['version']}/"
    write_ota(folder, url, release)
    print(f"授权设备 {info['devices']} 台，签名有效期至 {info['expires']}")
    return channel, release


def prepare_android(version: str, source: Path, folder: Path) -> tuple[str, dict]:
    """仅接收正式构建的两种分包，缺任一架构都不更新清单。"""
    release = release_info(version, 'android')
    for abi in ABIS:
        name = f'ApexDrama-v{version}-{abi}.apk'
        target = folder / name
        shutil.copyfile(source / name, target)
        with zipfile.ZipFile(target) as archive:
            if f'lib/{abi}/libapp.so' not in archive.namelist() or archive.testzip():
                raise ValueError(f'APK 架构不匹配或包已损坏：{abi}')
        release['files'][abi] = file_info(target)
    return 'android', release


def verify_https(url: str, files: dict) -> None:
    """逐个回读 HTTPS 对外文件；禁止重定向，不记录私人链接。"""
    endpoint = urlsplit(url)
    for name, expected in files.items():
        connection = http.client.HTTPSConnection(endpoint.hostname, endpoint.port, timeout=45)
        try:
            connection.request('GET', endpoint.path + name, headers={'Cache-Control': 'no-cache'})
            response = connection.getresponse()
            if response.status != 200:
                raise ValueError(f'{name} 校验失败，HTTP {response.status}')
            verify_stream(response, expected)
        finally:
            connection.close()


def verify_stream(response: http.client.HTTPResponse | io.BytesIO, expected: dict) -> None:
    """同时核验长度和摘要，拦截被替换为 HTML 的错误响应。"""
    digest = hashlib.sha256()
    size = 0
    while chunk := response.read(1024 * 256):
        size += len(chunk)
        if size > expected['size']:
            raise ValueError('服务器文件过大')
        digest.update(chunk)
    if size != expected['size'] or digest.hexdigest() != expected['sha256']:
        raise ValueError('服务器返回的文件与本地不一致')


def ssh_options() -> list[str]:
    """SSH 和 SCP 共用已信任的主机、非默认端口及本机配置，禁止交互式降级。"""
    options = ['-o', 'StrictHostKeyChecking=yes', '-o', 'BatchMode=yes']
    config = os.getenv('APEX_SSH_CONFIG')
    if config:
        options.extend(['-F', str(Path(config).resolve(strict=True))])
    port = os.getenv('APEX_SSH_PORT')
    if port:
        if not port.isascii() or not port.isdigit() or not 0 < int(port) <= 65535:
            raise ValueError('APEX_SSH_PORT 必须是有效端口')
        options.extend(['-o', f'Port={int(port)}'])
    return options


def remote(host: str, *args: str) -> None:
    """服务器只运行随仓库提供的发布流程，不需常驻服务或保存凭据。"""
    # 通过标准输入发送脚本，由远端 Python 执行；SSH 使用本机已信任的主机配置。
    script = Path(__file__).with_name('activate_mobile.py').read_bytes()
    command = shlex.join(['python3', '-', *args])
    subprocess.run(['ssh', *ssh_options(), host, command],
                   input=script, check=True, timeout=90)


def publish(folder: Path, channel: str, release: dict, base: str) -> None:
    """先传到独立目录，校验完成前不修改在线版本。"""
    host = os.getenv('APEX_SSH_HOST', '')
    root = os.getenv('APEX_APP_ROOT', '').rstrip('/')
    if not re.fullmatch(r'[a-zA-Z0-9_][a-zA-Z0-9_.@-]*', host):
        raise ValueError('请配置 APEX_SSH_HOST 为 SSH 别名或 user@host')
    if not re.fullmatch(r'/[a-zA-Z0-9_./-]+/apex-app', root) or '..' in root.split('/'):
        raise ValueError('请配置 APEX_APP_ROOT 绝对路径，以 /apex-app 结尾')
    version = release['version']
    destination = f'{root}/{channel}'
    stage = '.upload-' + uuid.uuid4().hex
    url = f'{base}{channel}/releases/{version}/'
    files = {file.name: file_info(file) for file in sorted(folder.iterdir())}
    payload = json.dumps({'release': release, 'files': files}, ensure_ascii=False).encode()
    if len(payload) > 512 * 1024:
        raise ValueError('更新清单过大')
    (folder / 'release.json').write_bytes(payload)
    # 从临时目录工作，避免 Windows 盘符或空格被 scp 解释成远端路径。
    remote(host, 'prepare', destination, stage, version, str(release['build']))
    print('上传版本文件…')
    subprocess.run(['scp', '-q', *ssh_options(),
                    *files, 'release.json', f'{host}:{destination}/{stage}/'],
                   cwd=folder, check=True, timeout=1800)
    remote(host, 'stage', destination, stage, version)
    print('通过 HTTPS 核对全部文件…')
    verify_https(url, files)
    remote(host, 'activate', destination, stage, version, hashlib.sha256(payload).hexdigest())
    # 切换后核实客户端能取得相同清单。失败时提示检查现状，不能盲目回退版本。
    content = json.dumps(release, ensure_ascii=False).encode()
    expected = {'size': len(content), 'sha256': hashlib.sha256(content).hexdigest()}
    try:
        verify_https(f'{base}{channel}/', {'latest.json': expected})
    except (OSError, ValueError, http.client.HTTPException) as error:
        raise ValueError('已切换清单，但 HTTPS 回读失败，请核实线上版本') from error
    print(f'{version} 已发布并回读确认')
    if release['platform'] == 'ios' and sys.stdout.isatty():
        print('私人安装页，请只分享给授权设备：', url + 'index.html')


def main() -> None:
    """默认只执行本地预检，显式 --publish 才会访问服务器。"""
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--ios', type=Path)
    group.add_argument('--android', metavar='VERSION')
    parser.add_argument('--dist', type=Path, default=ROOT / 'dist')
    parser.add_argument('--publish', action='store_true')
    args = parser.parse_args()
    base = os.environ.get('APP_UPDATE_URL') or DEFAULT_URL
    endpoint = urlsplit(base)
    if (endpoint.scheme != 'https' or not endpoint.hostname or endpoint.username is not None
            or endpoint.query or endpoint.fragment or not base.endswith('/')):
        raise ValueError('APP_UPDATE_URL 应为以 / 结尾的 HTTPS 目录')
    # with 确保预检和正式发布均不残留签名包。
    with tempfile.TemporaryDirectory() as temp:
        folder = Path(temp)
        if args.ios:
            channel, release = prepare_ios(args.ios, folder, base)
        else:
            channel, release = prepare_android(args.android, args.dist, folder)
        print(f"{release['platform']} {release['version']}+{release['build']} 预检通过")
        if args.publish:
            publish(folder, channel, release, base)
        else:
            print('本地预检完成，未上传。')


if __name__ == '__main__':
    try:
        main()
    except subprocess.SubprocessError:
        sys.exit('发布中止，请检查 SSH 连接、服务器权限及远端报错。')
    except (OSError, ValueError, KeyError, struct.error, zipfile.BadZipFile, http.client.HTTPException) as error:
        sys.exit(f'发布中止：{error}')
