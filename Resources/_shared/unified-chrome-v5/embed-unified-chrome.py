#!/usr/bin/env python3
"""Embed the shared unified-chrome entry/preload into an unsigned Electron HAP.

Usage:
  embed-unified-chrome.py <unsigned-hap> --node <node-binary> --config '<json>'

Updates the HAP zip in place, preserving entry compression types and external
attributes (stored embedded binaries keep their modes) and never touching
module.json, so permission overlays stay valid.
"""

import argparse
import hashlib
import json
import os
import pathlib
import subprocess
import tempfile
import zipfile


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("hap")
    parser.add_argument("--node", required=True)
    parser.add_argument("--config", default=None)
    parser.add_argument("--formula", default=None)
    args = parser.parse_args()

    hap = pathlib.Path(args.hap)
    here = pathlib.Path(__file__).resolve().parent
    if args.formula:
        all_cfgs = json.loads((pathlib.Path(__file__).resolve().parent / "configs.json").read_text())
        if args.formula not in all_cfgs:
            raise SystemExit(f"missing unified-chrome config for {args.formula}")
        cfg = all_cfgs[args.formula]
    else:
        cfg = json.loads(args.config or "{}")

    with zipfile.ZipFile(hap, "r") as zin:
        names = zin.namelist()
        pkg_entries = [n for n in names if n.endswith("resources/app/package.json")]
        if len(pkg_entries) != 1:
            raise SystemExit(f"expected 1 app/package.json in HAP, got {pkg_entries}")
        pkg_entry = pkg_entries[0]
        app_prefix = pkg_entry[:-len("package.json")]

        with tempfile.TemporaryDirectory(prefix="uc-hap-embed-") as tmp:
            app_dir = pathlib.Path(tmp) / "app"
            app_dir.mkdir(parents=True)
            extracted = []
            for n in names:
                if not n.startswith(app_prefix) or n.endswith("/"):
                    continue
                rel = n[len(app_prefix):]
                # Only extract text manifests/scripts needed for anchor patches.
                if not rel.endswith((".js", ".cjs", ".mjs", ".json")):
                    continue
                dest = app_dir / rel
                dest.parent.mkdir(parents=True, exist_ok=True)
                data = zin.read(n)
                dest.write_bytes(data)
                extracted.append(rel)

            before = {}
            for p in app_dir.rglob("*"):
                if p.is_file():
                    before[p.relative_to(app_dir).as_posix()] = hashlib.sha256(p.read_bytes()).hexdigest()

            stage_script = here / "stage-unified-chrome.cjs"
            r = subprocess.run(
                [args.node, str(stage_script), str(app_dir), json.dumps(cfg, ensure_ascii=False)],
                capture_output=True, text=True, timeout=180,
            )
            if r.returncode != 0:
                raise SystemExit(f"stage-unified-chrome failed: {r.stderr or r.stdout}")

            replacements = {}
            for p in app_dir.rglob("*"):
                if not p.is_file():
                    continue
                rel = p.relative_to(app_dir).as_posix()
                data = p.read_bytes()
                digest = hashlib.sha256(data).hexdigest()
                if rel not in before or before[rel] != digest:
                    replacements[app_prefix + rel] = data

            if not replacements:
                raise SystemExit("stage-unified-chrome produced no replacements")

            tmp_hap = hap.with_name(hap.name + ".uc.tmp")
            with zipfile.ZipFile(tmp_hap, "w") as zout:
                seen = set()
                for item in zin.infolist():
                    data = replacements.get(item.filename)
                    if data is not None:
                        seen.add(item.filename)
                    else:
                        data = zin.read(item.filename)
                    zi = zipfile.ZipInfo(item.filename, date_time=(1980, 1, 1, 0, 0, 0))
                    zi.compress_type = item.compress_type
                    zi.external_attr = item.external_attr
                    zout.writestr(zi, data)
                for fn, data in replacements.items():
                    if fn in seen:
                        continue
                    zi = zipfile.ZipInfo(fn, date_time=(1980, 1, 1, 0, 0, 0))
                    zi.compress_type = zipfile.ZIP_DEFLATED
                    zout.writestr(zi, data)
            os.replace(tmp_hap, hap)

    # Fail fast if package.json inside the HAP was not rewritten.
    with zipfile.ZipFile(hap, "r") as check:
        pkg = json.loads(check.read(pkg_entry))
        if pkg.get("main") != "unified-chrome-entry.cjs":
            raise SystemExit("HAP package.json main was not rewritten")
        for f in ("unified-chrome.cjs", "unified-chrome-preload.cjs", "unified-chrome-entry.cjs"):
            if app_prefix + f not in check.namelist():
                raise SystemExit(f"missing embedded file {f}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
