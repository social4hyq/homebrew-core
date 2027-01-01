#!/usr/bin/env python3
"""Embed build-time files and trees into an unsigned OHOS shell HAP.

The formula HAP must already carry the runtime files that the desktop app needs
after installation, so `ohos-app install` does not depend on Homebrew paths on
the device. This script adds files below the HAP root (usually libs/arm64-v8a
and resources/resfile/resources/app), updates module.json's native-library and
executable declarations, and writes a fresh archive for signing.
"""
import argparse
import fnmatch
import json
import os
import re
import shutil
import stat
import subprocess
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile, ZipInfo


def add_file(archive, name, source, mode, stored=False):
    entry = ZipInfo(name)
    entry.create_system = 3
    entry.compress_type = ZIP_STORED if stored else ZIP_DEFLATED
    entry.flag_bits = 0x800
    entry.external_attr = (stat.S_IFREG | mode) << 16
    with Path(source).open('rb') as inp, archive.open(entry, 'w') as out:
        shutil.copyfileobj(inp, out)


def clean_target(target):
    target = target.strip('/')
    parts = Path(target).parts
    if not target or target.startswith('/') or '\\' in target or '..' in parts or '.' in parts:
        raise SystemExit(f'invalid HAP target: {target!r}')
    if target.startswith('libs/') and '.' not in Path(target).name:
        raise SystemExit(f'libs entry without a dot in its file name cannot be code-signed: {target}')
    return target


def check_dynamic_entries(source, item, readelf):
    if "soname" not in item and "needed" not in item:
        return
    result = subprocess.run([str(readelf), "-W", "-d", str(source)], check=True, text=True, capture_output=True)
    entries = re.findall(r"\((NEEDED|SONAME)\).*?\[([^]]+)\]", result.stdout)
    expected = item.get("soname")
    if expected and ("SONAME", expected) not in entries:
        raise SystemExit(f"{source}: expected DT_SONAME {expected}")
    missing = set(item.get("needed", [])) - {name for tag, name in entries if tag == "NEEDED"}
    if missing:
        raise SystemExit(f"{source}: missing DT_NEEDED entries {', '.join(sorted(missing))}")



def collect(spec, readelf):
    files = []
    targets = set()

    def add(source, target, mode, stored, executable):
        target = clean_target(target)
        if target in targets:
            raise SystemExit(f'duplicate HAP target: {target}')
        targets.add(target)
        files.append((Path(source), target, mode, stored, executable))

    for item in spec.get('files', []):
        source = Path(item['source'])
        if not source.is_file():
            raise SystemExit(f'missing embed source: {source}')
        check_dynamic_entries(source, item, readelf)
        mode = int(item.get('mode', 0o644))
        executable = bool(item.get('executable', False))
        stored = bool(item.get('stored', executable))
        add(source, item['target'], mode, stored, executable)

    for item in spec.get('trees', []):
        root = Path(item['source'])
        if not root.is_dir():
            raise SystemExit(f'missing embed tree: {root}')
        target_root = item['target'].strip('/')
        mode = int(item.get('mode', 0o644))
        stored = bool(item.get('stored', False))
        excludes = item.get('exclude', [])
        for current, dirs, names in os.walk(root, followlinks=False):
            current_path = Path(current)
            dirs[:] = sorted(d for d in dirs if not (current_path / d).is_symlink())
            for name in sorted(names):
                source = current_path / name
                if source.is_symlink() or not source.is_file():
                    continue
                relative = source.relative_to(root).as_posix()
                if any(fnmatch.fnmatch(relative, pattern) for pattern in excludes):
                    continue
                add(source, f'{target_root}/{relative}', mode, stored, False)
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--spec', type=Path, required=True)
    parser.add_argument('--readelf', default='readelf')
    args = parser.parse_args()

    if args.source.resolve() == args.output.resolve():
        raise SystemExit('output must differ from source')
    spec = json.loads(args.spec.read_text())
    files = collect(spec, args.readelf)

    with ZipFile(args.source) as src:
        module = json.loads(src.read('module.json'))
        module_info = module.setdefault('module', {})
        module_info['extractNativeLibs'] = True
        declared = module_info.setdefault('executableBinaryPaths', [])
        seen = {item.get('path') for item in declared if isinstance(item, dict)}
        for _, target, _, _, executable in files:
            if executable and target not in seen:
                declared.append({'path': target})
                seen.add(target)
        module_bytes = json.dumps(module, separators=(',', ':'), ensure_ascii=False).encode('utf-8')

        replace = {target for _, target, _, _, _ in files}
        with args.output.open('xb') as stream, ZipFile(stream, 'w', compression=ZIP_DEFLATED) as dest:
            for entry in src.infolist():
                if entry.is_dir() or entry.filename in replace or entry.filename == 'module.json':
                    continue
                with src.open(entry) as inp, dest.open(entry, 'w') as out:
                    shutil.copyfileobj(inp, out)
            dest.writestr('module.json', module_bytes)
            for source, target, mode, stored, _ in files:
                add_file(dest, target, source, mode, stored)


if __name__ == '__main__':
    main()
