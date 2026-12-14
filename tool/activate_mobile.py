"""通过 SSH 标准输入执行，仅操作当前发布目录。SHIXIAOYANG，2026/12/14。"""
from __future__ import annotations

import hashlib
import json
import os
import sys
from pathlib import Path


def check_version(root: Path, release: dict) -> None:
    """切换前在锁内再读线上版本，拒绝回退、重发及不兼容签名。"""
    latest = root / 'latest.json'
    if not latest.exists():
        return
    old = json.loads(latest.read_text(encoding='utf-8'))
    if old['build'] >= release['build']:
        raise ValueError('该版本已发布或低于在线版本')
    for key in ('platform', 'bundleId', 'identity'):
        if old.get(key) != release.get(key):
            raise ValueError('与上次发布的应用身份不一致')


def check_files(folder: Path, files: dict) -> None:
    """检查本次上传内容，也允许复用上次已传完但尚未上线的同一份文件。"""
    for name, expected in files.items():
        if Path(name).name != name:
            raise ValueError('非法文件名')
        path = folder / name
        digest = hashlib.sha256()
        with path.open('rb') as stream:
            while chunk := stream.read(256 * 1024):
                digest.update(chunk)
        if path.stat().st_size != expected['size'] or digest.hexdigest() != expected['sha256']:
            raise ValueError('上传内容不完整或同版本文件冲突')


def change(root: Path, action: str, stage: str, version: str, expected: str = '') -> None:
    """先原子发布版本目录；调用方从 HTTPS 回读成功后再单独激活。"""
    folder = root / stage
    target = root / 'releases' / version
    if action == 'prepare':
        latest = root / 'latest.json'
        if latest.exists() and json.loads(latest.read_text(encoding='utf-8'))['build'] >= int(expected):
            raise ValueError('该版本已发布或低于在线版本')
        target.parent.mkdir(exist_ok=True)
        folder.mkdir(mode=0o700)
        return
    # 收到相同版本的并行任务时只允许相同发布内容重试，不允许原地覆盖。
    if action == 'stage':
        payload = (folder / 'release.json').read_bytes()
        data = json.loads(payload)
        check_version(root, data['release'])
        check_files(folder, data['files'])
        for path in folder.iterdir():
            path.chmod(0o644)
        if target.exists():
            if (target / 'release.json').read_bytes() != payload:
                raise ValueError('版本目录已存在且内容不同')
            for path in folder.iterdir():
                path.unlink()
            folder.rmdir()
        else:
            folder.rename(target)
        target.chmod(0o755)
        return
    # 以内容摘要绑定 HTTPS 验证通过的版本，禁止交叉激活另一次上传。
    payload = (target / 'release.json').read_bytes()
    if action != 'activate' or hashlib.sha256(payload).hexdigest() != expected:
        raise ValueError('未通过发布校验')
    data = json.loads(payload)
    release = data['release']
    check_version(root, release)
    check_files(target, data['files'])
    temp = root / (stage + '.json')
    temp.write_text(json.dumps(release, ensure_ascii=False), encoding='utf-8')
    temp.chmod(0o644)
    os.replace(temp, root / 'latest.json')


def main() -> None:
    """Linux 服务器按平台目录加进程锁，异常退出时自动释放。"""
    import fcntl
    action, destination, *args = sys.argv[1:]
    root = Path(destination)
    root.mkdir(parents=True, exist_ok=True)
    with (root / '.publish.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        change(root, action, *args)


if __name__ == '__main__':
    try:
        main()
    except OSError:
        sys.exit('服务器文件操作失败，请检查目录权限和可用空间')
    except (KeyError, ValueError) as error:
        sys.exit(f'服务器拒绝发布：{error}')
