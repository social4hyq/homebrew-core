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
        archive.writestr("resources/resfile/resources/app/package.json",
                         json.dumps({"name": "testapp", "version": "1.2.3",
                                     "main": "./out/main/index.js"}))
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
    (spec_dir / "libpcre2-8.so.0").write_bytes(b"SO-BYTES")
    (spec_dir / "embedded/main.cjs").write_text("new main")
    (spec_dir / "embedded/backend.cjs").write_text("backend")
    (spec_dir / "tree/lib").mkdir(parents=True)
    (spec_dir / "tree/lib/run.js").write_text("run")
    (spec_dir / "tree/lib/skip.txt").write_text("skip")
    (spec_dir / "tree/link.js").symlink_to("lib/run.js")
    (spec_dir / "tree2").mkdir()
    (spec_dir / "tree2/helper.js").write_text("helper")
    (spec_dir / "overlay.json").write_text(json.dumps({
        "app": {"bundleName": "com.example.testapp", "versionCode": 10203,
                "versionName": "1.2.3", "minAPIVersion": 12},
        "module": {
            "name": "electron",
            "extractNativeLibs": False,
            "requestPermissions": [
                {"name": "ohos.permission.CUSTOM_SANDBOX"},
                {"name": "ohos.permission.READ_WRITE_USER_FILE"},
            ],
        },
    }))
    spec = {
        "schema_version": 1,
        "id": "TestApp",
        "bundle_id": "com.example.testapp",
        "module_overlay": "overlay.json",
        "main": "main.cjs",
        "cli": [{"path": "cli/opencode.bin", "name": "opencode.bin"}],
        "libs": [{"path": "libpcre2-8.so.0", "name": "libpcre2-8.so.0"}],
        "trees": [
            {"path": "tree", "target": "backend", "exclude": ["lib/skip.txt"]},
            {"path": "tree2", "target": "backend2", "root": "app"},
        ],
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
        check([p["name"] for p in module["module"].get("requestPermissions", [])]
              == ["ohos.permission.CUSTOM_SANDBOX", "ohos.permission.READ_WRITE_USER_FILE"],
              "module overlay permissions not applied")
        check([e["path"] for e in module["module"]["executableBinaryPaths"]]
              == ["libs/arm64-v8a/opencode.bin"], "executableBinaryPaths not declared")
        entry = archive.getinfo("libs/arm64-v8a/opencode.bin")
        check(entry.compress_type == zipfile.ZIP_STORED, "CLI must be stored, not deflated")
        check((entry.external_attr >> 16) & 0o777 == 0o755, "CLI must be 0755")
        check(archive.read("libs/arm64-v8a/opencode.bin") == b"CLI-BYTES", "CLI bytes changed")
        lib_entry = archive.getinfo("libs/arm64-v8a/libpcre2-8.so.0")
        check((lib_entry.external_attr >> 16) & 0o777 == 0o644, "shared library must be 0644")
        check(archive.read("libs/arm64-v8a/libpcre2-8.so.0") == b"SO-BYTES",
              "shared library bytes changed")
        check(archive.read("resources/resfile/resources/app/main.cjs") == b"new main",
              "main.cjs not replaced")
        check(archive.read("resources/resfile/resources/app/backend.cjs") == b"backend",
              "backend.cjs not injected")
        package = json.loads(archive.read("resources/resfile/resources/app/package.json"))
        check(package["main"] == "main.cjs", "spec main entry not applied to package.json")
        check(package["version"] == "1.2.3", "package.json rewrite dropped fields")
        check(archive.read("resources/resfile/resources/app/config.json") == b"{\"keep\":true}",
              "unrelated app file was not preserved")
        check(archive.read("libs/arm64-v8a/backend/lib/run.js") == b"run",
              "tree file not staged")
        check("libs/arm64-v8a/backend/lib/skip.txt" not in archive.namelist(),
              "excluded tree file was staged")
        check("libs/arm64-v8a/backend/link.js" not in archive.namelist(),
              "tree symlink was staged")
        check(archive.read("resources/resfile/resources/app/backend2/helper.js") == b"helper",
              "app-rooted tree not staged")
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


def test_overlay_mismatch(work):
    hap = work / "overlay.hap"
    make_hap(hap)
    overlay = work / "overlay-bad.json"
    overlay.write_text(json.dumps({
        "app": {"bundleName": "com.example.other", "versionName": "1.2.3"},
        "module": {"name": "electron"},
    }))
    spec = work / "overlay-bad-spec.json"
    spec.write_text(json.dumps({
        "schema_version": 1,
        "module_overlay": str(overlay),
    }))
    result = run("--hap", str(hap), "--spec", str(spec), "--out-dir", str(work / "overlay-out"))
    check(result.returncode != 0, "mismatched module overlay was accepted")
    check("module overlay bundle does not match HAP" in result.stderr,
          f"unexpected overlay error: {result.stderr}")


def test_bundle_mismatch(work):
    hap = work / "mismatch.hap"
    make_hap(hap, bundle="com.example.other")
    spec = work / "mismatch.json"
    spec.write_text(json.dumps({"schema_version": 1, "bundle_id": "com.example.testapp"}))
    result = run("--hap", str(hap), "--spec", str(spec), "--out-dir", str(work / "mismatch-out"))
    check(result.returncode != 0, "bundle mismatch was accepted")
    check("does not match HAP" in result.stderr, f"unexpected mismatch error: {result.stderr}")


def test_extensionless_libs_entries(work):
    """hap-sign-tool skips dotless libs entries, so staging must reject them."""
    hap = work / "dot.hap"
    make_hap(hap)
    spec_dir = work / "dotspec"
    spec_dir.mkdir()
    (spec_dir / "bash").write_bytes(b"BASH")
    spec = {"schema_version": 1, "cli": [{"path": "bash", "name": "bash"}]}
    (spec_dir / "app-package.json").write_text(json.dumps(spec))
    result = run("--hap", str(hap), "--spec", str(spec_dir / "app-package.json"),
                 "--out-dir", str(work / "dot-out"))
    check(result.returncode != 0, "extensionless CLI name was accepted")
    check("without a dot" in result.stderr, f"unexpected CLI dot-rule error: {result.stderr}")

    tree_spec_dir = work / "treespec"
    (tree_spec_dir / "tree").mkdir(parents=True)
    (tree_spec_dir / "tree/helper").write_bytes(b"EXEC")
    (tree_spec_dir / "app-package.json").write_text(json.dumps({
        "schema_version": 1,
        "trees": [{"path": "tree", "target": "backend"}],
    }))
    result = run("--hap", str(hap), "--spec", str(tree_spec_dir / "app-package.json"),
                 "--out-dir", str(work / "tree-out"))
    check(result.returncode != 0, "extensionless libs tree entry was accepted")
    check("without a dot" in result.stderr, f"unexpected tree dot-rule error: {result.stderr}")

    base = work / "dot-base.hap"
    make_hap(base)
    with zipfile.ZipFile(base, "a") as archive:
        archive.writestr("libs/arm64-v8a/helper", b"EXEC")
    plain = work / "plain-spec.json"
    plain.write_text(json.dumps({"schema_version": 1}))
    result = run("--hap", str(base), "--spec", str(plain),
                 "--out-dir", str(work / "dot-base-out"))
    check(result.returncode != 0, "extensionless base libs entry was accepted")
    check("cannot be code-signed" in result.stderr,
          f"unexpected base dot-rule error: {result.stderr}")


def test_main_entry_validation(work):
    hap = work / "main.hap"
    make_hap(hap)

    bad = work / "bad-main.json"
    bad.write_text(json.dumps({"schema_version": 1, "main": "../escape.cjs"}))
    result = run("--hap", str(hap), "--spec", str(bad), "--out-dir", str(work / "bad-main-out"))
    check(result.returncode != 0, "invalid main entry was accepted")
    check("invalid app main entry" in result.stderr, f"unexpected main error: {result.stderr}")

    missing = work / "mainless.hap"
    with zipfile.ZipFile(missing, "w") as archive:
        archive.writestr("module.json", json.dumps({
            "app": {"bundleName": "com.example.testapp", "versionCode": 1, "versionName": "1.0"},
            "module": {"name": "electron"},
        }))
        archive.writestr("libs/arm64-v8a/libelectron.so", b"ELFX")
    spec = work / "mainless.json"
    spec.write_text(json.dumps({"schema_version": 1, "main": "main.cjs"}))
    result = run("--hap", str(missing), "--spec", str(spec), "--out-dir", str(work / "mainless-out"))
    check(result.returncode != 0, "main without package.json was accepted")
    check("requires an app package.json" in result.stderr,
          f"unexpected package.json error: {result.stderr}")

    (work / "pkg.json").write_text("{}")
    conflict = work / "conflict-main.json"
    conflict.write_text(json.dumps({
        "schema_version": 1, "main": "main.cjs",
        "app_files": [{"source": "pkg.json", "target": "package.json"}],
    }))
    result = run("--hap", str(hap), "--spec", str(conflict),
                 "--out-dir", str(work / "conflict-main-out"))
    check(result.returncode != 0, "app_files package.json override was accepted with main")
    check("must not target package.json" in result.stderr,
          f"unexpected app_files conflict error: {result.stderr}")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        test_stage_and_wrap(work)
        test_overlay_mismatch(work)
        test_bundle_mismatch(work)
        test_extensionless_libs_entries(work)
        test_main_entry_validation(work)
    if failures:
        print(f"test-pack-app: {len(failures)} failure(s)")
        return 1
    print("test-pack-app: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
