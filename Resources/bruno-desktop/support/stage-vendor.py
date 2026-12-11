#!/usr/bin/env python3
"""Stage a source-built Bruno runtime directory for the Electron-OHOS HAP."""
import argparse
import json
import shutil
import subprocess
from pathlib import Path


def stage_vendor(src_root: Path, res_root: Path, version: str) -> None:
    vendor = res_root / 'vendor'
    if vendor.exists():
        shutil.rmtree(vendor)
    web = vendor / 'web'
    web.mkdir(parents=True)

    # Copy built frontend and rewrite root-relative /static paths for file:// loading.
    shutil.copytree(src_root / 'packages/bruno-app/dist', web, dirs_exist_ok=True)
    for html in web.glob('*.html'):
        html.write_text(html.read_text(encoding='utf-8').replace('/static', './static'), encoding='utf-8')
    css_dir = web / 'static/css'
    if css_dir.is_dir():
        for css in css_dir.glob('*.css'):
            css.write_text(css.read_text(encoding='utf-8').replace('/static/font', '../../static/font'), encoding='utf-8')
    for source_map in web.rglob('*.map'):
        source_map.unlink()

    shutil.copytree(src_root / 'packages/bruno-electron/src', vendor / 'src')
    shutil.copytree(src_root / 'packages/bruno-electron/resources', vendor / 'resources')

    sample_src = src_root / 'packages/bruno-electron/resources/data/sample-collection.json'
    if sample_src.is_file():
        sample_dst = res_root / 'data/sample-collection.json'
        sample_dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(sample_src, sample_dst)

    # Collect runtime dependencies of bruno-electron and all transitive @usebruno/* workspaces.
    ws_map = {}
    for pj in (src_root / 'packages').glob('*/package.json'):
        data = json.loads(pj.read_text(encoding='utf-8'))
        if 'name' in data:
            ws_map[data['name']] = (pj.parent, data)

    elec_pkg = json.loads((src_root / 'packages/bruno-electron/package.json').read_text(encoding='utf-8'))
    merged_deps = {}
    queue = list(elec_pkg.get('dependencies', {}).items())
    seen_ws = set()
    ws_to_copy = []
    while queue:
        name, ver = queue.pop(0)
        if name in ws_map:
            if name in seen_ws:
                continue
            seen_ws.add(name)
            ws_dir, ws_data = ws_map[name]
            ws_to_copy.append((name, ws_dir, ws_data))
            for dep_name, dep_ver in ws_data.get('dependencies', {}).items():
                queue.append((dep_name, dep_ver))
        else:
            merged_deps.setdefault(name, ver)

    elec_pkg['version'] = version
    elec_pkg['dependencies'] = dict(sorted(merged_deps.items()))
    elec_pkg.pop('devDependencies', None)
    elec_pkg.pop('optionalDependencies', None)
    (vendor / 'package.json').write_text(json.dumps(elec_pkg, indent=2) + '\n', encoding='utf-8')

    subprocess.run(
        ['npm', 'install', '--omit=dev', '--ignore-scripts', '--no-audit', '--no-fund'],
        cwd=vendor,
        check=True,
    )

    for name, ws_dir, ws_data in ws_to_copy:
        dest = vendor / 'node_modules' / name
        dest.mkdir(parents=True, exist_ok=True)
        for item in ws_data.get('files', ['dist', 'src', 'package.json']):
            src_item = ws_dir / item
            dst_item = dest / item
            if src_item.is_dir():
                shutil.copytree(src_item, dst_item, dirs_exist_ok=True)
            elif src_item.is_file():
                dst_item.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(src_item, dst_item)
        shutil.copy2(ws_dir / 'package.json', dest / 'package.json')

    # Strip Windows-only prebuilds and non-runtime artifacts so no foreign .node files enter the HAP.
    for path in (
        vendor / 'node_modules/native-reg/prebuilds',
    ):
        if path.exists():
            shutil.rmtree(path)
    for pattern in ('*.d.ts', '*.d.mts', '*.d.cts', '*.map'):
        for artifact in (vendor / 'node_modules').rglob(pattern):
            if artifact.is_file():
                artifact.unlink()


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('src_root', type=Path)
    parser.add_argument('res_root', type=Path)
    parser.add_argument('version', type=str)
    args = parser.parse_args()
    stage_vendor(args.src_root, args.res_root, args.version)
