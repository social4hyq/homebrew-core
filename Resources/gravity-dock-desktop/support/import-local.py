"""Prepare the language server from a local official Antigravity Hub archive."""
import argparse
import hashlib
import json
import os
import shutil
import stat
import subprocess
import tarfile
import tempfile
from pathlib import Path

support = Path(__file__).resolve().parent
pin = json.loads((support / 'vendor.json').read_text())
tools = json.loads((support / 'host.json').read_text())
parser = argparse.ArgumentParser(description=__doc__, epilog=f'Official download: {pin["url"]}')
parser.add_argument('archive', type=Path)
archive = parser.parse_args().archive
root = Path.home() / '.local/share/gravity-dock-desktop'
root.mkdir(mode=0o700, parents=True, exist_ok=True)
with tempfile.TemporaryDirectory(dir=root, prefix='.import-') as directory:
    binary = Path(directory) / 'language-server.bin'
    snapshot = Path(directory) / 'vendor.tar.gz'
    with archive.open('rb') as source, snapshot.open('xb') as target:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > 2 * 1024 ** 3:
            parser.error('expected a regular archive of at most 2 GiB')
        shutil.copyfileobj(source, target)
    with snapshot.open('rb') as source:
        if hashlib.file_digest(source, 'sha256').hexdigest() != pin['sha256']:
            parser.error('official Antigravity archive SHA-256 mismatch')
    with tarfile.open(snapshot, 'r:gz') as package:
        member = package.getmember('Antigravity-arm64/resources/bin/language_server')
        if not member.isfile():
            parser.error('expected a regular language_server file')
        with package.extractfile(member) as source, binary.open('xb') as target:
            shutil.copyfileobj(source, target)
    subprocess.run([tools['patchelf'], '--set-interpreter', tools['interpreter'], str(binary)], check=True)
    subprocess.run([tools['signer'], str(binary)], check=True)
    binary.chmod(0o700)
    binary.replace(root / f'{pin["sha256"]}.bin')
print('Import complete. Run ohos-app install gravity-dock-desktop --start.')
