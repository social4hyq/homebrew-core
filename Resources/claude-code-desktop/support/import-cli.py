"""Verify, sign, and stage a user-provided Linux ARM64 Claude Code CLI locally."""
import argparse
import os
import shlex
import shutil
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

EM_AARCH64 = 183
MAX_FILE_BYTES = 512 * 1024 * 1024


def progress(pct, stage):
    sys.stdout.write(f'PROGRESS {pct if pct is not None else "-"} {stage}\n')
    sys.stdout.flush()


def is_arm64_elf(path: Path) -> bool:
    with path.open('rb') as handle:
        header = handle.read(20)
    if len(header) < 20 or header[:4] != b'\x7fELF':
        return False
    ei_class, ei_data = header[4], header[5]
    if ei_class != 2 or ei_data != 1:
        return False
    e_machine = struct.unpack('<H', header[18:20])[0]
    return e_machine == EM_AARCH64


def extract_cli(source: Path, work: Path) -> Path:
    info = source.stat()
    if not stat.S_ISREG(info.st_mode) or info.st_size == 0 or info.st_size > MAX_FILE_BYTES:
        raise ValueError('请选择有效的 Linux ARM64 Claude Code CLI 文件或安装包')
    with source.open('rb') as handle:
        magic = handle.read(4)
    binary = work / 'claude.bin'
    if magic[:2] == b'\x1f\x8b':
        progress(30, '解压 CLI 安装包')
        with tarfile.open(source, 'r:gz') as archive:
            candidates = [
                member for member in archive.getmembers()
                if member.isfile() and os.path.basename(member.name) == 'claude'
            ]
            if not candidates:
                raise ValueError('压缩包中未找到 claude 可执行文件')
            member = candidates[0]
            with archive.extractfile(member) as src, binary.open('xb') as dst:
                shutil.copyfileobj(src, dst)
    else:
        progress(30, '读取 CLI 文件')
        with source.open('rb') as src, binary.open('xb') as dst:
            shutil.copyfileobj(src, dst)
    if not is_arm64_elf(binary):
        raise ValueError('所选文件不是 Linux ARM64 (aarch64) ELF 可执行程序')
    return binary


def import_cli(source: Path, target_dir: Path, brew_prefix: Path) -> Path:
    selfsign = brew_prefix / 'opt/ohos-selfsign/bin/selfsign'
    shim = brew_prefix / 'opt/ohos-compat-shim/bin/ohos-shim'
    if not selfsign.is_file():
        raise FileNotFoundError(f'缺少签名工具：{selfsign}')
    if not shim.is_file():
        raise FileNotFoundError(f'缺少兼容启动器：{shim}')

    target_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target_dir, prefix='.claude-cli-') as work_dir:
        work = Path(work_dir)
        binary = extract_cli(source, work)
        progress(65, '签名 CLI 可执行文件')
        subprocess.run([str(selfsign), str(binary)], check=True)
        binary.chmod(0o700)

        final_bin = target_dir / 'claude.bin'
        final_wrapper = target_dir / 'claude'
        staged_wrapper = work / 'claude'
        staged_wrapper.write_text(
            '#!/bin/sh\n'
            'set -eu\n'
            'export CLAUDE_CODE_TMPDIR="${CLAUDE_CODE_TMPDIR:-/data/storage/el2/base/cache}"\n'
            f'exec {shlex.quote(str(shim))} {shlex.quote(str(final_bin))} "$@"\n',
            encoding='utf-8',
        )
        staged_wrapper.chmod(0o700)

        progress(90, '写入 CLI 启动器')
        binary.replace(final_bin)
        staged_wrapper.replace(final_wrapper)
    progress(100, 'CLI 导入完成')
    return target_dir / 'claude'


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('target_dir', type=Path)
    parser.add_argument('brew_prefix', type=Path)
    args = parser.parse_args()
    import_cli(args.source, args.target_dir, args.brew_prefix)
