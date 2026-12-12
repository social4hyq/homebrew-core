"""Prepare the language server from a local official Antigravity Hub archive."""
import argparse
import hashlib
import json
import os
import shutil
import stat
import struct
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path


def progress(pct, stage):
    sys.stdout.write(f'PROGRESS {pct if pct is not None else "-"} {stage}\n')
    sys.stdout.flush()


def resolve_pin_and_tools(args):
    support = Path(__file__).resolve().parent
    pin_path = args.pin if args.pin else support / 'vendor.json'
    if not pin_path.is_file():
        pin_path = support / 'engine-pin.json'
    pin = json.loads(pin_path.read_text())

    if args.brew_prefix:
        prefix = args.brew_prefix
        tools = {
            'interpreter': str(prefix / 'opt/glibc/lib/ld-linux-aarch64.so.1'),
            'patchelf': str(prefix / 'opt/patchelf/bin/patchelf'),
            'signer': str(prefix / 'opt/ohos-selfsign/bin/selfsign'),
        }
    else:
        tools = json.loads((support / 'host.json').read_text())
    return pin, tools


def extract_asar_file(asar_bytes, filename):
    hdr_len = struct.unpack('<I', asar_bytes[12:16])[0]
    header = json.loads(asar_bytes[16:16 + hdr_len].decode('utf-8'))
    data_off = 8 + struct.unpack('<I', asar_bytes[4:8])[0]
    entry = header.get('files', {}).get(filename)
    if not entry or 'offset' not in entry or 'size' not in entry:
        return None
    start = data_off + int(entry['offset'])
    return asar_bytes[start:start + int(entry['size'])]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('--pin', type=Path, default=None)
    parser.add_argument('--brew-prefix', type=Path, default=None)
    parser.add_argument('--home', type=Path, default=None)
    args = parser.parse_args()

    pin, tools = resolve_pin_and_tools(args)
    home = args.home if args.home else Path.home()
    root = home / '.local/share/antigravity-desktop'
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root, prefix='.import-') as directory:
        binary = Path(directory) / 'language-server.bin'
        snapshot = Path(directory) / 'vendor.tar.gz'
        progress(10, '复制安装包')
        with args.archive.open('rb') as source, snapshot.open('xb') as target:
            info = os.fstat(source.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_size > 2 * 1024 ** 3:
                parser.error('expected a regular archive of at most 2 GiB')
            shutil.copyfileobj(source, target)
        progress(40, '校验 SHA-256')
        with snapshot.open('rb') as source:
            if hashlib.file_digest(source, 'sha256').hexdigest() != pin['sha256']:
                parser.error('official Antigravity archive SHA-256 mismatch')
        progress(65, '提取 language_server')
        with tarfile.open(snapshot, 'r:gz') as package:
            member = package.getmember('Antigravity-arm64/resources/bin/language_server')
            if not member.isfile():
                parser.error('expected a regular language_server file')
            with package.extractfile(member) as source, binary.open('xb') as target:
                shutil.copyfileobj(source, target)
            try:
                asar_member = package.getmember('Antigravity-arm64/resources/app.asar')
                if asar_member.isfile():
                    asar_bytes = package.extractfile(asar_member).read()
                    asar_tmp = Path(directory) / 'app.asar'
                    asar_tmp.write_bytes(asar_bytes)
                    asar_tmp.chmod(0o644)
                    asar_tmp.replace(root / f'{pin["sha256"]}.asar')
                    icon_bytes = extract_asar_file(asar_bytes, 'icon.png')
                    if icon_bytes:
                        icon_tmp = Path(directory) / 'official-icon.png'
                        icon_tmp.write_bytes(icon_bytes)
                        icon_tmp.chmod(0o644)
                        icon_tmp.replace(root / f'{pin["sha256"]}.icon.png')
            except KeyError:
                pass
        progress(85, '适配并签名引擎')
        subprocess.run([tools['patchelf'], '--set-interpreter', tools['interpreter'], str(binary)], check=True)
        subprocess.run([tools['signer'], str(binary)], check=True)
        binary.chmod(0o700)
        binary.replace(root / f'{pin["sha256"]}.bin')
    progress(100, '导入完成')
    print('Import complete. Run ohos-app install antigravity-desktop --start.')


if __name__ == '__main__':
    main()
