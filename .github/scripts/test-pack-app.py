#!/usr/bin/env python3
"""Tests for pack_app.py and pack-app.sh (no brew, network or real signer)."""
import base64
import gzip
import hashlib
import json
import os
import re
import shutil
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
        "module": {"name": "electron", "extractNativeLibs": False,
                   "requestPermissions": [{"name": "ohos.permission.INTERNET"}]},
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
    check(unsigned.name == "TestApp-1.2.3-embedded-unsigned.hap", "unexpected unsigned HAP name")
    check(report["unsigned_sha256"] == hashlib.sha256(unsigned.read_bytes()).hexdigest(),
          "unsigned HAP SHA-256 differs from the report")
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

    signed = work / "signed.hap"
    shutil.copyfile(unsigned, signed)
    with zipfile.ZipFile(signed, "a") as archive:
        archive.comment = b"fake signed HAP fixture"
    wrapped = run("--hap", str(signed), "--spec", str(spec_dir / "app-package.json"),
                  "--out-dir", str(work / "wrapped"), "--wrap-only")
    check(wrapped.returncode == 0, f"wrap-only failed: {wrapped.stderr}")
    if wrapped.returncode:
        return
    wrap_report = json.loads(wrapped.stdout)
    app = Path(wrap_report["app"])
    check(app.is_file(), "wrap-only did not produce a .app")
    check(app.name == "TestApp-1.2.3.app", "unexpected .app name")
    check(wrap_report["app_sha256"] == hashlib.sha256(app.read_bytes()).hexdigest(),
          ".app SHA-256 differs from the report")
    with zipfile.ZipFile(app) as archive:
        names = archive.namelist()
        inner = "Contents/com_example_testapp/electron-default.hap"
        check(names == [inner, "manifest.json"], f"unexpected .app members: {names}")
        manifest = json.loads(archive.read("manifest.json"))
        check(manifest["distributionType"] == "developer_id", "wrong distributionType")
        check(manifest["apps"][0]["bundleName"] == "com.example.testapp", "wrong manifest bundle")
        check(manifest["apps"][0]["path"] == "Contents/com_example_testapp", "wrong manifest path")
        check(manifest["apps"][0]["coreApp"] is True, "wrong manifest coreApp")
        embedded = archive.read(inner)
        check(embedded == signed.read_bytes(), ".app embedded HAP differs")
        check(wrap_report["signed_sha256"] == hashlib.sha256(embedded).hexdigest(),
              ".app embedded HAP SHA-256 differs from the report")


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


def test_ci_signing_secret(work):
    scripts = work / ".github/scripts"
    scripts.mkdir(parents=True)
    for name in ("pack_app.py", "lib.sh"):
        shutil.copyfile(PACKER.with_name(name), scripts / name)
    script = scripts / "pack-app.sh"
    fake = b"FAKE"
    fake_digest = hashlib.sha256(fake).hexdigest()
    # Pin the stub's bytes in the sandbox copy so the checksum step still runs.
    source, count = re.subn(r'^SIGNER_JAR_SHA256="[0-9a-f]{64}"$',
                            f'SIGNER_JAR_SHA256="{fake_digest}"',
                            PACKER.with_name(script.name).read_text(), flags=re.M)
    check(count == 1, "could not set the expected fake signer digest")
    if count != 1:
        return
    script.write_text(source)

    base = work / "base.hap"
    make_hap(base)
    spec_dir = work / "Resources/test-desktop"
    spec_dir.mkdir(parents=True)
    (spec_dir / "app-package.json").write_text(json.dumps({
        "schema_version": 1, "id": "TestApp", "base_hap": "base.hap",
        "sideload_permissions": ["ohos.permission.INTERNET"],
    }))
    bin_dir = work / "bin"
    bin_dir.mkdir()
    stub = bin_dir / "stub"
    stub.write_text(f"#!{sys.executable}\n" + '''
import os
from pathlib import Path
import shutil
import sys
import zipfile

tool = Path(sys.argv[0]).name
args = sys.argv[1:]
if tool == "docker" and args[0] == "exec":
    if args[2] == "bash":
        print("/fake/keg")
    else:
        assert args[2:] == ["test", "-f", "/fake/keg/base.hap"]
elif tool == "docker" and args[0] == "cp":
    shutil.copyfile(os.environ["FAKE_BASE_HAP"], args[-1])
elif tool == "curl":
    Path(args[args.index("--output") + 1]).write_bytes(b"FAKE")
elif tool == "java" and args[2] == "sign-app":
    assert args[args.index("-keyAlias") + 1] == "FAKE"
    sign_code = args[args.index("-signCode") + 1]
    if sign_code == "1":
        with zipfile.ZipFile(args[args.index("-inFile") + 1]) as archive:
            module = __import__("json").loads(archive.read("module.json"))
        assert [p["name"] for p in module["module"]["requestPermissions"]] == [
            "ohos.permission.INTERNET"]
    else:
        assert sign_code == "0", "outer .app must use signing mode 0"
    for flag in ("-keystoreFile", "-appCertFile", "-profileFile"):
        assert Path(args[args.index(flag) + 1]).read_bytes() == b"FAKE"
    signed = args[args.index("-outFile") + 1]
    shutil.copyfile(args[args.index("-inFile") + 1], signed)
    with zipfile.ZipFile(signed, "a") as archive:
        archive.comment = b"fake signed HAP"
elif tool == "java" and args[2] == "verify-app":
    with zipfile.ZipFile(args[args.index("-inFile") + 1]) as archive:
        assert archive.comment == b"fake signed HAP"
else:
    sys.exit(1)
''')
    stub.chmod(0o700)
    for name in ("docker", "curl", "java"):
        (bin_dir / name).symlink_to(stub)

    fake_b64 = base64.b64encode(fake).decode("ascii")
    plain = json.dumps({"other-desktop": {}, "test-desktop": {
        "keystore_b64": fake_b64, "cert_b64": fake_b64, "profile_b64": fake_b64,
        "keystore_password": fake.decode("ascii"), "key_alias": fake.decode("ascii"),
    }})
    cases = (
        ("plain JSON", plain, None),
        ("gzip+base64 JSON", base64.b64encode(gzip.compress(plain.encode())).decode(), None),
        ("wrong compressed structure", base64.b64encode(gzip.compress(b"[]")).decode(),
         "must contain a JSON object"),
        ("invalid JSON", "{FAKE", "must be valid JSON or gzip+base64 JSON"),
    )
    for index, (name, secret, expected_error) in enumerate(cases):
        run_dir = work / str(index)
        run_dir.mkdir()
        output = run_dir / "github-output"
        result = subprocess.run(["bash", str(script)], cwd=run_dir, capture_output=True, text=True,
                                env={"PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
                                     "GITHUB_WORKSPACE": str(work), "FORMULA": "test-desktop",
                                     "GITHUB_OUTPUT": str(output), "FAKE_BASE_HAP": str(base),
                                     "APP_SIGN_MATERIAL_JSON": secret})
        check(not (run_dir / "app-work/sign").exists(), f"{name} left a signing directory")
        check(secret not in result.stdout and secret not in result.stderr,
              f"{name} exposed the secret in script output")
        check(fake_b64 not in result.stdout and fake_b64 not in result.stderr,
              f"{name} exposed decoded signing material in script output")
        if expected_error:
            check(result.returncode != 0 and expected_error in result.stderr,
                  f"{name} did not report the expected validation error")
            continue
        check(result.returncode == 0, f"{name} signing run failed (exit {result.returncode})")
        if result.returncode:
            continue
        check(dict(line.split("=", 1) for line in output.read_text().splitlines()) == {
            "packaged": "true", "signed": "true",
            "unsigned_hap": "TestApp-1.2.3-embedded-unsigned.hap", "app": "TestApp-1.2.3.app",
        }, f"{name} reported unexpected CI outputs")
        out = run_dir / "app-out"
        check({path.name for path in out.iterdir()} == {
            "TestApp-1.2.3-embedded-unsigned.hap", "TestApp-1.2.3.app", "report.json",
        }, f"{name} produced unexpected upload files")
        report = (out / "report.json").read_text()
        check(secret not in report and fake_b64 not in report,
              f"{name} exposed signing material in the upload report")


def test_icon_sync(work):
    hap = work / "icon-base.hap"
    with zipfile.ZipFile(hap, "w") as archive:
        archive.writestr("module.json", json.dumps({
            "app": {"bundleName": "com.example.iconapp", "versionCode": 1, "versionName": "1.0.0"},
            "module": {"name": "electron", "requestPermissions": [{"name": "ohos.permission.INTERNET"}]},
        }))
        archive.writestr("libs/arm64-v8a/libelectron.so", b"ELFX")
        archive.writestr("resources/base/media/app_icon.png", b"REAL_APP_ICON")
        archive.writestr("resources/base/media/icon.png", b"GENERIC_ELECTRON_ICON")
    spec = work / "icon-spec.json"
    spec.write_text(json.dumps({"schema_version": 1, "id": "IconApp", "bundle_id": "com.example.iconapp"}))
    out_dir = work / "icon-out"
    result = run("--hap", str(hap), "--spec", str(spec), "--out-dir", str(out_dir))
    check(result.returncode == 0, f"icon sync staging failed: {result.stderr}")
    if result.returncode:
        return
    with zipfile.ZipFile(out_dir / "IconApp-1.0.0-embedded-unsigned.hap") as archive:
        check(archive.read("resources/base/media/icon.png") == b"REAL_APP_ICON",
              "pack_app.py did not sync app_icon.png to icon.png")


def test_pack_script_elf_validation(work):
    scripts = work / ".github/scripts"
    scripts.mkdir(parents=True)
    for name in ("pack_app.py", "lib.sh", "pack-app.sh"):
        shutil.copyfile(PACKER.with_name(name), scripts / name)
    base = work / "elf-base.hap"
    make_hap(base)
    spec_dir = work / "Resources/test-desktop"
    (spec_dir / "bin").mkdir(parents=True)
    (spec_dir / "lib").mkdir(parents=True)
    (spec_dir / "bin/hello").write_bytes(b"\x7fELF" + b"0" * 60)
    (spec_dir / "lib/libfoo.so.1").write_bytes(b"\x7fELF" + b"0" * 60)
    (spec_dir / "app-package.json").write_text(json.dumps({
        "schema_version": 1, "id": "TestApp", "base_hap": "base.hap",
        "cli": [{"path": "bin/hello", "name": "hello.bin", "needed": ["libc.so"]}],
        "libs": [{"path": "lib/libfoo.so.1", "name": "libfoo.so.1", "needed": ["libc.so"]}],
    }))
    bin_dir = work / "elf-bin"
    bin_dir.mkdir()
    docker = bin_dir / "docker"
    docker.write_text(f"#!{sys.executable}\n" + """
import os, shutil, sys
args = sys.argv[1:]
if args[0] == "exec" and args[2] == "bash":
    print("/fake/keg")
elif args[0] == "exec":
    assert args[2:] == ["test", "-f", "/fake/keg/base.hap"], args
elif args[0] == "cp":
    shutil.copyfile(os.environ["FAKE_BASE_HAP"], args[-1])
else:
    sys.exit(1)
""")
    docker.chmod(0o700)
    readelf = bin_dir / "readelf"
    readelf.write_text(f"#!{sys.executable}\n" + """
import os, sys
path = sys.argv[-1]
soname = os.environ.get("FAKE_SONAME", "libfoo.so.1" if path.endswith("libfoo.so.1") else "")
print("Dynamic section at offset 0x0 contains 2 entries:")
print("  0x0000000000000001 (NEEDED) Shared library: [libc.so]")
if soname:
    print(f"  0x000000000000000e (SONAME) Library soname: [{soname}]")
""")
    readelf.chmod(0o700)
    run_dir = work / "elf-run"
    run_dir.mkdir()
    output = run_dir / "github-output"
    env = {
        "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
        "GITHUB_WORKSPACE": str(work), "FORMULA": "test-desktop",
        "GITHUB_OUTPUT": str(output), "FAKE_BASE_HAP": str(base),
    }
    result = subprocess.run(["bash", str(scripts / "pack-app.sh")], cwd=run_dir,
                            capture_output=True, text=True, env=env)
    check(result.returncode == 0, f"ELF-validated staging failed: {result.stderr}")
    if result.returncode:
        return
    check("signed=false" in output.read_text(), "unsigned staging did not report signed=false")

    spec = json.loads((spec_dir / "app-package.json").read_text())
    spec["cli"][0]["needed"] = ["libmissing.so"]
    (spec_dir / "app-package.json").write_text(json.dumps(spec))
    result = subprocess.run(["bash", str(scripts / "pack-app.sh")], cwd=run_dir,
                            capture_output=True, text=True, env=env)
    combined = result.stdout + result.stderr
    check(result.returncode != 0 and "missing DT_NEEDED entry libmissing.so" in combined,
          f"missing DT_NEEDED was not rejected: {combined}")

    spec["cli"][0]["needed"] = ["libc.so"]
    (spec_dir / "app-package.json").write_text(json.dumps(spec))
    result = subprocess.run(["bash", str(scripts / "pack-app.sh")], cwd=run_dir,
                            capture_output=True, text=True, env={**env, "FAKE_SONAME": "libwrong.so.1"})
    combined = result.stdout + result.stderr
    check(result.returncode != 0 and "has SONAME 'libwrong.so.1'" in combined,
          f"wrong SONAME was not rejected: {combined}")


def main():
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        test_stage_and_wrap(work)
        test_overlay_mismatch(work)
        test_bundle_mismatch(work)
        test_extensionless_libs_entries(work)
        test_main_entry_validation(work)
        test_icon_sync(work)
        test_ci_signing_secret(work / "ci")
        test_pack_script_elf_validation(work / "elf")
    if failures:
        print(f"test-pack-app: {len(failures)} failure(s)")
        return 1
    print("test-pack-app: ok")
    return 0


if __name__ == "__main__":
    sys.exit(main())
