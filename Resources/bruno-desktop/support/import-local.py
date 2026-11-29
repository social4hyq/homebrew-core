"""Verify and prepare a user-selected Bruno Debian package locally."""
import argparse
import importlib.util
import json
import os
import shutil
import stat
import tempfile
from pathlib import Path


def prepare(source, output, pin):
    spec = importlib.util.spec_from_file_location('bruno_payload', Path(__file__).with_name('assemble-local-hap.py'))
    payload = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(payload)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix='.bruno-import-') as work:
        work = Path(work)
        snapshot = work / 'source.deb'
        with source.open('rb') as original, snapshot.open('xb') as target:
            info = os.fstat(original.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_size > 1024 ** 3:
                raise ValueError('Expected a regular Debian package of at most 1 GiB')
            shutil.copyfileobj(original, target)
        selected, _ = payload.selected_payload(snapshot, work, (pin['version'], pin['sha256']))
        snapshot.unlink()
        staged = work / 'payload'
        staged.mkdir(mode=0o700)
        for name, (member, mode) in selected.items():
            destination = staged / ('vendor.asar' if name == payload.ASAR else
                                    'vendor.asar.unpacked/' + name.removeprefix(payload.UNPACKED))
            destination.parent.mkdir(parents=True, exist_ok=True)
            member.rename(destination)
            destination.chmod(0o700 if mode & 0o111 else 0o600)
        staged.rename(output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('pin', type=Path)
    args = parser.parse_args()
    prepare(args.source, args.output, json.loads(args.pin.read_text()))
