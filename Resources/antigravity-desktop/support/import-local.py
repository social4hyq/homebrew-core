"""Prepare the language server from a local official Antigravity Hub archive."""
import argparse
import hashlib
import json
import os
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
from pathlib import Path

support = Path(__file__).resolve().parent
pin = json.loads((support / 'vendor.json').read_text())
tools = json.loads((support / 'host.json').read_text())
parser = argparse.ArgumentParser(description=__doc__, epilog=f'Official download: {pin["url"]}')
parser.add_argument('archive', type=Path)
archive = parser.parse_args().archive


def progress(pct, stage):
    sys.stderr.write(f'\r  {pct:3d}%  {stage:<24}')
    sys.stderr.flush()


def finish_stage(stage):
    sys.stderr.write(f'\r  100%  {stage:<24}\n')
    sys.stderr.flush()


root = Path.home() / '.local/share/antigravity-desktop'
root.mkdir(mode=0o700, parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(dir=root, prefix='.import-') as directory:
    binary = Path(directory) / 'language-server.bin'
    snapshot = Path(directory) / 'vendor.tar.gz'
    with archive.open('rb') as source, snapshot.open('xb') as target:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > 2 * 1024 ** 3:
            parser.error('expected a regular archive of at most 2 GiB')
        total = info.st_size
        copied = 0
        last = 0.0
        progress(0, '复制安装包')
        while True:
            chunk = source.read(1024 * 1024)
            if not chunk:
                break
            target.write(chunk)
            copied += len(chunk)
            now = time.monotonic()
            if now - last >= 0.2:
                last = now
                progress(min(49, int(copied / total * 49)), '复制安装包')
    finish_stage('复制安装包')
    progress(50, '校验安装包')
    with snapshot.open('rb') as source:
        if hashlib.file_digest(source, 'sha256').hexdigest() != pin['sha256']:
            sys.stderr.write('\n')
            parser.error('official Antigravity archive SHA-256 mismatch')
    finish_stage('校验安装包')
    progress(50, '解包语言服务器')
    with tarfile.open(snapshot, 'r:gz') as package:
        member = package.getmember('Antigravity-arm64/resources/bin/language_server')
        if not member.isfile():
            sys.stderr.write('\n')
            parser.error('expected a regular language_server file')
        with package.extractfile(member) as source, binary.open('xb') as target:
            shutil.copyfileobj(source, target)
    finish_stage('解包语言服务器')
    progress(80, '适配运行环境')
    subprocess.run([tools['patchelf'], '--set-interpreter', tools['interpreter'], str(binary)], check=True)
    subprocess.run([tools['signer'], str(binary)], check=True)
    binary.chmod(0o700)
    progress(95, '写入组件')
    binary.replace(root / f'{pin["sha256"]}.bin')
    finish_stage('写入组件')
print('Import complete. Restart Hybrora for AGY to use the new language server:')
print('  ohos-app install antigravity-desktop --start')
