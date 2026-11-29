"""Extract a verified Antigravity IDE archive into private app storage."""
import argparse
import hashlib
import json
import os
import shutil
import stat
import tempfile
from pathlib import Path
from assemble_local_payload import selected_app
from ohos_compat import patch_vendor

support = Path(__file__).resolve().parent
pin = json.loads((support / 'vendor.json').read_text())
parser = argparse.ArgumentParser(description=__doc__, epilog=f'Official download: {pin["url"]}')
parser.add_argument('archive', type=Path)
parser.add_argument('destination', type=Path)
args = parser.parse_args()
root = args.destination.parent
with tempfile.TemporaryDirectory(dir=root, prefix='.import-') as directory:
    scratch = Path(directory)
    snapshot = scratch / 'vendor.tar.gz'
    with args.archive.open('rb') as source, snapshot.open('xb') as target:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > 2 * 1024 ** 3:
            parser.error('expected a regular archive of at most 2 GiB')
        shutil.copyfileobj(source, target)
    with snapshot.open('rb') as source:
        if hashlib.file_digest(source, 'sha256').hexdigest() != pin['sha256']:
            parser.error('official Antigravity IDE archive SHA-256 mismatch')
    payload = scratch / 'payload'
    payload.mkdir(mode=0o700)
    selected_app(snapshot, payload)
    patch_vendor(payload)
    payload.rename(args.destination)
