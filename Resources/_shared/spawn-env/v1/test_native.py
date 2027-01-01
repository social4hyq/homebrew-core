#!/usr/bin/env python3
"""Run the shared spawn-env test-vectors.json against native terminal helpers."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
VECTORS = json.loads((HERE / "test-vectors.json").read_text())
KEYS = ("HOME", "TMPDIR", "XDG_RUNTIME_DIR", "XDG_CONFIG_HOME", "LD_LIBRARY_PATH")


def run(binary, *args):
    proc = subprocess.run([str(binary), *args], capture_output=True, text=True)
    return proc.stdout.strip() if proc.returncode == 0 else ""


def expected_for(vector, binary):
    parent = vector.get("parent", {})
    options = vector.get("options", {})
    defaults = options.get("defaults", {})
    home = run(binary, "path", "HOME", parent.get("HOME", ""), "") or defaults.get("HOME", "")
    got = {}
    for name in ("HOME", "TMPDIR", "XDG_RUNTIME_DIR", "XDG_CONFIG_HOME"):
        value = parent.get(name, "")
        cleaned = run(binary, "path", name, value, home) if value else ""
        if not cleaned:
            cleaned = defaults.get(name, "")
        if cleaned:
            got[name] = cleaned
    libs = parent.get("LD_LIBRARY_PATH", "")
    if libs:
        cleaned = run(binary, "libs", libs, *options.get("bundleLibraryDirs", []))
        if cleaned:
            got["LD_LIBRARY_PATH"] = cleaned
    return got


def verify(label, binary):
    failures = 0
    for vector in VECTORS:
        got = expected_for(vector, binary)
        want = {key: vector.get("expected", {}).get(key) for key in KEYS if key in vector.get("expected", {})}
        actual = {key: got.get(key) for key in KEYS if key in got}
        if actual != want:
            failures += 1
            print(f"FAIL {label}: {vector['name']}\n  want={want}\n  got ={actual}")
        else:
            print(f"ok   - {label}: {vector['name']}")
    return failures


def main():
    work = Path(tempfile.mkdtemp(prefix="spawn-env-native-"))
    try:
        cc = os.environ.get("CC", "cc")
        c_binary = work / "ghostty-spawn-env"
        subprocess.run([
            cc, "-std=c99", "-Wall", "-Wextra", "-Werror",
            str(ROOT / "Resources/ghostty-desktop/tests/spawn-env-helper.c"),
            "-o", str(c_binary),
        ], check=True)
        rustc = os.environ.get("RUSTC", "rustc")
        rust_binary = work / "warp-spawn-env"
        subprocess.run([
            rustc, "--edition=2024", "-D", "warnings",
            str(ROOT / "Resources/warp-desktop/tests/spawn-env-helper.rs"),
            "-o", str(rust_binary),
        ], check=True)
        failures = verify("ghostty-c", c_binary) + verify("warp-rust", rust_binary)
        return 1 if failures else 0
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
