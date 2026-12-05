#!/usr/bin/env python3
"""Tests for .github/scripts/pack_app.py (no brew/network)."""
import json
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PACKER = ROOT / ".github/scripts/pack_app.py"
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)
        print(f"FAIL: {message}")


def make_hap(path, bundle="com.example.testapp", version="1.2.3", code=10203):
    module = {
        "app": {"bundleName": bundle, "versionCode": code, "versionName": version, "minAPIVersion": 12},
        "module": {"name": "electron", "extractNativeLibs": False},
    }
    pack = {"summary": {"app": {"version": {"code": code, "name": version}}}}
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("module.json", json.dumps(module))
        archive.writestr("pack.info", json.dumps(pack))
        archive.writestr("resources/resfile/resources/app/main.cjs", "old main")
        archive.writestr("resources/resfile/resources/app/config.json", "{\"keep\":true}")
        archive.writestr("libs/arm64-v8a/libelectron.so", b"ELFX")


def run(*args):
    return subprocess.run([sys.executable, "-I", str(PACKER), *args],
                          capture_output=True, text=True)


def test_stage_and_wrap(work):
    hap = work / "base.hap"
    make_hap(hap)
    spec_dir = work / "spec"
    (spec_dir / "cli").mkdir(parents=True)
    (spec_dir / "embedded").mkdir()
    (spec_dir / "cli/opencode.bin").write_bytes(b"CLI-BYTES")
    (spec_dir / "embedded/main.cjs").write_text("new main")
    (spec_dir / "embedded/backend.cjs").write_text("backend")
    spec = {
        "schema_version": 1,
        "id": "TestApp",
        "bundle_id": "com.example.testapp",
        "cli": [{"path": "cli/opencode.bin", "name": "opencode.bin"}],
        "app_files": [
            {"source": "embedded/main.cjs", "target": "main.cjs"},
            {"source": "embedded/backend.cjs", "target": "backend.cjs"},
        ],
    }
    (spec_dir / "app-package.json").write_text(json.dumps(spec))
    out = work / "out"

    staged = run("--hap", str(hap), "--spec", str(spec_dir / "app-package.json"),
                 "--out-dir", str(out), "--version-code", "20004002")
    check(staged.returncode == 0, f"stage failed: {staged.stderr}")
    if staged.returncode:
        return
    report = json.loads(staged.stdout)
    unsigned = Path(report["unsigned_hap"])
    check(unsigned.is_file(), "stage did not report the unsigned HAP")
    check(report["version_code"] == 20004002, "version_code override not applied")

    with zipfile.ZipFile(unsigned) as archive:
        module = json.loads(archive.read("module.json"))
        pack = json.loads(archive.read("pack.info"))
        check(module["module"]["extractNativeLibs"] is True, "extractNativeLibs not forced")
        check([e["path"] for e in module["module"]["executableBinaryPaths"]]
              == ["libs/arm64-v8a/opencode.bin"], "executableBinaryPaths not declared")
        entry = archive.getinfo("libs/arm64-v8a/opencode.bin")
        check(entry.compress_type == zipfile.ZIP_STORED, "CLI must be stored, not deflated")
        check((entry.external_attr >> 16) & 0o777 == 0o755, "CLI must be 0755")
        check(archive.read("libs/arm64-v8a/opencode.bin") == b"CLI-BYTES", "CLI bytes changed")
        check(archive.read("resources/resfile/resources/app/main.cjs") == b"new main",
              "main.cjs not replaced")
        check(archive.read("resources/resfile/resources/app/backend.cjs") == b"backend",
              "backend.cjs not injected")
        check(archive.read("resources/resfile/resources/app/config.json") == b"{\"keep\":true}",
              "unrelated app file was not preserved")
        check(pack["summary"]["app"]["version"]["code"] == 20004002, "pack.info version not updated")

    wrapped = run("--hap", str(unsigned), "--spec", str(spec_dir / "app-package.json"),
                  "--out-dir", str(work / "wrapped"), "--wrap-only")
    check(wrapped.returncode == 0, f"wrap-only failed: {wrapped.stderr}")
    if wrapped.returncode:
        return
    wrap_report = json.loads(wrapped.stdout)
    app = Path(wrap_report["app"])
    check(app.is_file(), "wrap-only did not produce a .app")
    with zipfile.ZipFile(app) as archive:
        names = archive.namelist()
        inner = "Contents/com.example.testapp/com.example.testapp-signed.hap"
        check(names == [inner, "manifest.json"], f"unexpected .app members: {names}")
        manifest = json.loads(archive.read("manifest.json"))
        check(manifest["distributionType"] == "developer_id", "wrong distributionType")
        check(manifest["apps"][0]["bundleName"] == "com.example.testapp", "wrong manifest bundle")
        check(archive.read(inner) == unsigned.read_bytes(), ".app embedded HAP differs")


def test_bundle_mismatch(work):
    hap = work / "mismatch.hap"
    make_hap(hap, bundle="com.example.other")
    spec = work / "mismatch.json"
    spec.write_text(json.dumps({"schema_version": 1, "bundle_id": "com.example.testapp"}))
    result = run("--hap", str(hap), "--spec", str(spec), "--out-dir", str(work / "mismatch-out"))
    check(result.returncode != 0, "bundle mismatch was accepted")
    check("does not match HAP" in result.stderr, f"unexpected mismatch error: {result.stderr}")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        test_stage_and_wrap(work)
        test_bundle_mismatch(work)
    if failures:
        print(f"test-pack-app: {len(failures)} failure(s)")
        return 1
    print("test-pack-app: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
