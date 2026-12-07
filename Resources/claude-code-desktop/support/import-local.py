"""Verify and prepare a user-selected Claude Desktop Debian package locally."""
import argparse
import importlib.util
import json
import os
import stat
import sys
import tempfile
import time
from pathlib import Path


def progress(pct, stage):
    sys.stdout.write(f'PROGRESS {pct if pct is not None else "-"} {stage}\n')
    sys.stdout.flush()


def prepare(source, output, pin):
    spec = importlib.util.spec_from_file_location('claude_payload', Path(__file__).with_name('assemble-local-hap.py'))
    payload = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(payload)
    with tempfile.TemporaryDirectory(dir=output.parent, prefix='.claude-import-') as work:
        work = Path(work)
        snapshot = work / 'source.deb'
        with source.open('rb') as original, snapshot.open('xb') as target:
            info = os.fstat(original.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_size > 1024 ** 3:
                raise ValueError('Expected a regular Debian package of at most 1 GiB')
            total = info.st_size
            copied = 0
            last = 0.0
            progress(0, '复制安装包')
            while True:
                chunk = original.read(1024 * 1024)
                if not chunk:
                    break
                target.write(chunk)
                copied += len(chunk)
                now = time.monotonic()
                if now - last >= 0.2:
                    last = now
                    progress(min(49, int(copied / total * 49)), '复制安装包')
        progress(50, '校验并解包安装包')
        selected = payload.selected_payload(snapshot, work, (pin['version'], pin['sha256']))
        snapshot.unlink()
        progress(80, '适配桌面组件')
        archive = selected['app.asar'][0]
        payload.read_app_package(archive, pin['version'])
        staged = work / 'payload'
        staged.mkdir(mode=0o700)
        for name, (member, mode) in selected.items():
            destination = staged / ('vendor' + name[3:] if name.startswith('app.asar') else name)
            destination.parent.mkdir(parents=True, exist_ok=True)
            if name == 'app.asar':
                destination.write_bytes(payload.patch_vendor_asar(member.read_bytes()))
            else:
                member.rename(destination)
            destination.chmod(0o700 if mode & 0o111 else 0o600)
        progress(95, '写入组件')
        staged.rename(output)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('pin', type=Path)
    args = parser.parse_args()
    prepare(args.source, args.output, json.loads(args.pin.read_text()))
