#!/usr/bin/env python3
"""Assemble the SpaceX/xAI Grok Build Electron payload into a stock CPF-Electron HAP shell."""

import argparse
import base64
import hashlib
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

BUNDLE_NAME = "com.social4hyq.grokbuild"
APP_DISPLAY_NAME = "Grok Build"
BASE_PERMISSIONS = [
    {"name": "ohos.permission.INTERNET"},
    {"name": "ohos.permission.GET_NETWORK_INFO"},
]
SKIP_DIR_NAMES = {
    "linux-x64",
    "darwin-arm64",
    "darwin-x64",
    "win32-x64",
    "helpers",
    "ripgrep-linux-arm64",
    ".git",
    ".DS_Store",
}
SKIP_SUFFIXES = (".map", ".bak", ".orig", ".node", ".so", ".tsbuildinfo")


def loads_json5(text: str):
    tokens = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c.isspace():
            i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "/":
            while i < n and text[i] != "\n":
                i += 1
            continue
        if c == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
            continue
        if c in ('"', "'"):
            q = c
            j = i + 1
            buf = []
            while j < n:
                ch = text[j]
                if ch == "\\":
                    buf.append(text[j : j + 2])
                    j += 2
                    continue
                if ch == q:
                    break
                buf.append(ch)
                j += 1
            content = "".join(buf)
            if q == "'":
                content = content.replace("\\'", "'").replace('"', '\\"')
                content = re.sub(r'\\(?!["\\/bfnrtu])', r"\\\\", content)
            tokens.append('"' + content + '"')
            i = j + 1
            continue
        m = re.match(r"[A-Za-z_$][A-Za-z0-9_$]*", text[i:])
        if m:
            word = m.group(0)
            k = i + m.end()
            while k < n and text[k].isspace():
                k += 1
            if word in ("true", "false", "null"):
                tokens.append(word)
            elif k < n and text[k] == ":":
                tokens.append('"' + word + '"')
            else:
                tokens.append(word)
            i += m.end()
            continue
        tokens.append(c)
        i += 1
    s = re.sub(r",\s*([}\]])", r"\1", "".join(tokens))
    return json.loads(s)


def write_json(path: Path, data):
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def find_squashfs_offset(appimage: Path) -> int:
    with appimage.open("rb") as f:
        head = f.read(8 * 1024 * 1024)
    offset = head.find(b"hsqs")
    if offset < 0:
        raise RuntimeError(f"Could not find squashfs magic in {appimage}")
    return offset


def ignored_names(_directory, names):
    skipped = []
    for name in names:
        if name in SKIP_DIR_NAMES or name.endswith(SKIP_SUFFIXES) or ".so." in name:
            skipped.append(name)
    return skipped


def copy_filtered(src: Path, dst: Path):
    if not src.is_dir():
        return
    shutil.copytree(src, dst, dirs_exist_ok=True, ignore=ignored_names, symlinks=False)


def strip_elfs(root: Path):
    removed = []
    for p in sorted(root.rglob("*")):
        if p.is_file() and not p.is_symlink():
            with p.open("rb") as f:
                if f.read(4) == b"\x7fELF":
                    removed.append(str(p.relative_to(root)))
                    p.unlink()
    return removed


def replace_once(text: str, old: str, new: str, label: str) -> str:
    if text.count(old) != 1:
        raise RuntimeError(f"{label}: expected 1 match for {old!r}, got {text.count(old)}")
    return text.replace(old, new, 1)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--shell", type=Path, required=True)
    parser.add_argument("--appimage", type=Path, required=True)
    parser.add_argument("--unsquashfs", required=True)
    parser.add_argument("--bootstrap", type=Path, required=True)
    parser.add_argument("--native-dir", type=Path, required=True)
    parser.add_argument("--libcxx", type=Path, required=True)
    parser.add_argument("--version", required=True)
    parser.add_argument("--version-code", type=int, required=True)
    parser.add_argument("--revision", type=int, required=True)
    args = parser.parse_args()

    shell = args.shell
    app = shell / "web_engine/src/main/resources/resfile/resources/app"
    if app.exists():
        shutil.rmtree(app)
    app.mkdir(parents=True)

    offset = find_squashfs_offset(args.appimage)
    print(f"Extracting AppImage squashfs at offset {offset}")

    icon_src = None
    with tempfile.TemporaryDirectory(prefix="grok-stage-", dir=shell.parent) as tmp:
        stage = Path(tmp) / "root"
        subprocess.run(
            [
                args.unsquashfs,
                "-f",
                "-o",
                str(offset),
                "-no-xattrs",
                "-d",
                str(stage),
                str(args.appimage),
                "usr/share/cursor/resources/app",
                "usr/share/pixmaps",
            ],
            check=True,
        )
        src_app = stage / "usr/share/cursor/resources/app"
        if not (src_app / "product.json").is_file():
            raise FileNotFoundError(f"Missing product.json in extracted {src_app}")

        copy_filtered(src_app, app)
        shutil.copy2(args.bootstrap, app / "grok-ohos-main.mjs")

        candidate_icon = stage / "usr/share/pixmaps/co.anysphere.cursor.png"
        if not candidate_icon.is_file():
            candidate_icon = src_app / "resources/linux/code.png"
        if candidate_icon.is_file():
            icon_src = Path(tmp) / "app_icon.png"
            shutil.copy2(candidate_icon, icon_src)

        removed_elfs = strip_elfs(app)
        print(f"Stripped Linux ELF binaries from app payload: {removed_elfs}")

        # Copy OHOS musl native runtime & addons into electron/libs/arm64-v8a so hvigor signs them cleanly.
        cxx_dst = shell / "electron/libs/arm64-v8a/libc++_shared.so"
        cxx_dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(args.libcxx, cxx_dst)

        for native_file in sorted(args.native_dir.rglob("*.node")):
            rel = native_file.relative_to(args.native_dir)
            dst = shell / "electron/libs/arm64-v8a/node_modules" / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(native_file, dst)
            dst.chmod(0o755)

        # Update product.json branding to match macOS (Grok Build) and disable AppImage self-updater.
        product = json.loads((app / "product.json").read_text(encoding="utf-8"))
        package = json.loads((app / "package.json").read_text(encoding="utf-8"))
        product["nameShort"] = APP_DISPLAY_NAME
        product["nameLong"] = APP_DISPLAY_NAME
        product["nameDisplay"] = APP_DISPLAY_NAME
        product["version"] = args.version
        product["ohosRevision"] = args.revision
        product.pop("updateUrl", None)
        product.pop("backupUpdateUrl", None)
        for key in list(product.get("checksums", {})):
            target = app / "out" / key
            if target.is_file():
                digest = hashlib.sha256(target.read_bytes()).digest()
                product["checksums"][key] = base64.b64encode(digest).decode().rstrip("=")
        write_json(app / "product.json", product)

        package["name"] = "grok-build"
        package["version"] = args.version
        package["main"] = "./grok-ohos-main.mjs"
        write_json(app / "package.json", package)

        # Update AppScope metadata and icon (keep stock CPF-Electron Index.ets / EntryAbility.ets untouched).
        app_json_path = shell / "AppScope/app.json5"
        app_json = loads_json5(app_json_path.read_text(encoding="utf-8"))
        app_json["app"].update({
            "bundleName": BUNDLE_NAME,
            "vendor": "social4hyq",
            "versionCode": args.version_code,
            "versionName": args.version,
            "icon": "$media:app_icon",
            "label": "$string:app_name",
        })
        write_json(app_json_path, app_json)

        if icon_src and icon_src.is_file():
            for name in ("app_icon.png", "icon.png"):
                icon_dst = shell / "AppScope/resources/base/media" / name
                if icon_dst.exists():
                    shutil.copy2(icon_src, icon_dst)

    # Localize launcher labels across all string.json files so launcher never shows "Electron".
    string_files = (
        list(shell.glob("AppScope/resources/*/element/string.json"))
        + list(shell.glob("electron/src/main/resources/*/element/string.json"))
        + list(shell.glob("web_engine/src/main/resources/*/element/string.json"))
    )
    for string_file in string_files:
        data = json.loads(string_file.read_text(encoding="utf-8"))
        for entry in data.setdefault("string", []):
            if entry.get("name") in ("app_name", "EntryAbility_label"):
                entry["value"] = APP_DISPLAY_NAME
        write_json(string_file, data)

    profile_path = shell / "build-profile.json5"
    profile = loads_json5(profile_path.read_text(encoding="utf-8"))
    for prod in profile["app"]["products"]:
        prod.pop("signingConfig", None)
        prod["compatibleSdkVersion"] = "6.0.0(20)"
    profile["app"].pop("signingConfigs", None)
    write_json(profile_path, profile)

    for module_name in ("electron", "web_engine", "account_quick_login"):
        bp = shell / module_name / "build-profile.json5"
        if not bp.is_file():
            continue
        bd = loads_json5(bp.read_text(encoding="utf-8"))
        bo = bd.get("buildOption")
        if isinstance(bo, dict):
            bo.setdefault("arkOptions", {}).setdefault("obfuscation", {}).setdefault("ruleOptions", {})["enable"] = False
        for opt in bd.get("buildOptionSet", []):
            if isinstance(opt, dict):
                opt.setdefault("arkOptions", {}).setdefault("obfuscation", {}).setdefault("ruleOptions", {})["enable"] = False
        write_json(bp, bd)

    module_path = shell / "electron/src/main/module.json5"
    mod = loads_json5(module_path.read_text(encoding="utf-8"))["module"]
    mod["extractNativeLibs"] = True
    mod.pop("hnpPackages", None)
    metadata = mod.setdefault("metadata", [])
    for item in metadata:
        if item.get("name") == "electron_exec_path_ohos":
            item["value"] = "/data/storage/el1/bundle/libs/arm64/electron"
            break
    else:
        metadata.append({"name": "electron_exec_path_ohos", "value": "/data/storage/el1/bundle/libs/arm64/electron"})
    mod["requestPermissions"] = BASE_PERMISSIONS
    write_json(module_path, {"module": mod})

    web_mod_path = shell / "web_engine/src/main/module.json5"
    web_mod = loads_json5(web_mod_path.read_text(encoding="utf-8"))
    web_mod["module"]["requestPermissions"] = BASE_PERMISSIONS
    write_json(web_mod_path, web_mod)

    # Remove default --inspect flag from CmdArgsHelper so startup stays clean.
    cmd_args_path = shell / "web_engine/src/main/ets/utils/CmdArgsHelper.ets"
    ca_text = cmd_args_path.read_text(encoding="utf-8")
    ca_text = replace_once(
        ca_text,
        '    "--inspect",\n',
        "",
        "remove default Node inspector flag from CmdArgsHelper DEFAULT_ARGS",
    )
    cmd_args_path.write_text(ca_text, encoding="utf-8")


if __name__ == "__main__":
    main()
