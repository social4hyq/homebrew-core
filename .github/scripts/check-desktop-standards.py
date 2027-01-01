#!/usr/bin/env python3
"""Checks for *-desktop formulae that existing formulae do not pass yet.

Warn-only unless --strict is given. Hard checks live in check-hap-formulae.py.

  1. The stable url is the upstream app, not the electron-ohos release zip.
  2. Every `resource "command-line-tools"` matches the ohos-hap-clt formula.
  3. Files listed in a formula's `VERSION_PINS = %w[...]` carry its version, and a
     pinned `url`/`sha256` match the formula's own.
  4. `depends_on "zip"` is only declared when the formula invokes the zip binary.
  5. A formula packing `quit-confirmation.cjs` has a non-test JS/TS reference to it.
"""
import argparse
import json
import os
import re
import sys
import subprocess

ELECTRON_URL = re.compile(r"/CPF-Electron/Electron/releases/download/")
STABLE_URL = re.compile(r'^  url "([^"]+?)"', re.M)
EXPLICIT_VERSION = re.compile(r'^  version "([^"]+)"', re.M)
STABLE_SHA256 = re.compile(r'^  sha256 "([0-9a-f]{64})"', re.M)
CLT_BLOCK = re.compile(r'resource "command-line-tools" do\s*(.*?)\n\s*end', re.S)
CLT_URL = re.compile(r'url "([^"]+)"')
CLT_SHA = re.compile(r'sha256 "([0-9a-f]{64})"')
VERSION_PINS_BLOCK = re.compile(r"VERSION_PINS\s*=\s*%w\[(.*?)\]\.freeze", re.S)

strict = False
findings = []


def report(path, message):
    findings.append(message)
    print(f"{'::error' if strict else '::warning'} file={path}::{message}")


def read(root, rel):
    with open(os.path.join(root, rel), encoding="utf-8") as fh:
        return fh.read()


def desktop_formulas(root):
    out = {}
    base = os.path.join(root, "Formula")
    for letter in sorted(os.listdir(base)):
        for f in sorted(os.listdir(os.path.join(base, letter))):
            if f.endswith("-desktop.rb"):
                out[f[:-3]] = os.path.join("Formula", letter, f)
    return out


def formula_version(text):
    m = EXPLICIT_VERSION.search(text)
    if m:
        return m.group(1)
    m = STABLE_URL.search(text)
    if not m:
        return None
    url = m.group(1)
    m = re.search(r"/refs/tags/(?:dsh-)?v?([0-9][^/]*)\.tar\.gz", url)
    if m:
        return m.group(1).removesuffix("_snow-shot")
    # releases/download/v<ver>/<file>-<ver><suffix>: the file name must carry the tag's version.
    m = re.search(r"/releases/download/v([0-9][0-9.]*)/[^\s\"]*?[-_.]([0-9][0-9.]*[0-9])", url)
    if m and m.group(1) == m.group(2):
        return m.group(1)
    # <path>/<ver>-<build>/<file>: the version names a directory, the rest of
    # the segment is a build number.
    m = re.search(r"/v?(\d+\.\d+\.\d+)-\d+/", url)
    if m:
        return m.group(1)
    return None


def check_version_source(name, rel, text):
    m = STABLE_URL.search(text)
    if m and ELECTRON_URL.search(m.group(1)):
        report(rel, f"{name}: stable url is the electron-ohos release zip")


ZIP_DEP = re.compile(r'^  depends_on "zip"(?: => [^\n]+)?$', re.M)
ZIP_CALL = re.compile(r'(?:system|shell_output|safe_popen_read)\s*\(?\s*["\']zip(?:["\']|\s)')
JS_EXTS = (".cjs", ".js", ".mjs", ".ts")


def check_zip_dependency(rel, text):
    if ZIP_DEP.search(text) and not ZIP_CALL.search(text):
        report(rel, 'declares depends_on "zip" but never invokes the zip binary')


def check_quit_confirmation_ref(name, rel, text, root):
    if "quit-confirmation.cjs" not in text:
        return
    for current, dirs, files in os.walk(os.path.join(root, "Resources", name)):
        dirs[:] = [d for d in dirs if d not in ("test", "tests")]
        for fname in files:
            if not fname.endswith(JS_EXTS) or ".test." in fname:
                continue
            with open(os.path.join(current, fname), encoding="utf-8", errors="ignore") as fh:
                if "quit-confirmation" in fh.read():
                    return
    report(rel, f"{name}: packs quit-confirmation.cjs but no non-test JS/TS file references it")


RUNTIME_TOOL_DEP = re.compile(r'^\s*depends_on "(?:social4hyq/core/)?(?:ohos-app|ohos-sdk-toolchains)"\s*$', re.M)


def check_runtime_tool_deps(name, rel, text):
    if name == "brewui-desktop":
        return
    for m in RUNTIME_TOOL_DEP.finditer(text):
        dep = re.search(r'"([^"]+)"', m.group(0)).group(1)
        report(rel, f'{name}: untagged runtime depends_on "{dep}" (scope to :build or remove)')


def check_clt(root, formulae):
    pins = {}
    for name, rel in formulae.items():
        m = CLT_BLOCK.search(read(root, rel))
        if m:
            url, sha = CLT_URL.search(m.group(1)), CLT_SHA.search(m.group(1))
            pins[name] = (url.group(1) if url else None, sha.group(1) if sha else None)
    clt = read(root, "Formula/o/ohos-hap-clt.rb")
    url, sha = STABLE_URL.search(clt), re.search(r'^  sha256 "([0-9a-f]{64})"', clt, re.M)
    want = (url.group(1), sha.group(1))
    for name, pin in sorted(pins.items()):
        if pin != want:
            report(formulae[name], f"{name}: command-line-tools pin differs from ohos-hap-clt")


def check_version_pins(name, rel, text, root):
    m = VERSION_PINS_BLOCK.search(text)
    if not m:
        return
    version = formula_version(text)
    if not version:
        report(rel, f"{name}: has VERSION_PINS but no version can be determined from the formula")
        return
    for path in m.group(1).split():
        full = os.path.join(root, path)
        if not path.startswith(f"Resources/{name}/") or not os.path.isfile(full):
            report(rel, f"{path} is listed in VERSION_PINS but does not exist under Resources/{name}/")
            continue
        with open(full, encoding="utf-8") as fh:
            data = json.load(fh)
        entries = data if isinstance(data, list) else [data]
        entries = [entry for entry in entries if isinstance(entry, dict)]
        found = [entry.get("version") for entry in entries]
        if not found or found != [version] * len(found):
            report(rel, f"{path} carries version {found} but the formula is {version}")
        for field, pattern in (("url", STABLE_URL), ("sha256", STABLE_SHA256)):
            want = pattern.search(text)
            pinned = [entry.get(field) for entry in entries if field in entry]
            if want and pinned and pinned != [want.group(1)] * len(pinned):
                report(rel, f"{path} {field} does not match the formula")



VERSION_CODE_V2 = "version_code = 10_000_000 + (major * 250_000_000) + (minor * 1_000_000) + (patch * 100) + code_revision"
VERSION_CODE_STYLES = [
    ("version_code = 10_000_000 + (major * 250_000_000) + (minor * 1_000_000) + (patch * 100) + code_revision",
     lambda major, minor, patch, revision: 10_000_000 + major * 250_000_000 + minor * 1_000_000 + patch * 100 + revision,
     8, 249, 9_999),
    ("version_code = (major * 50_000_000) + (minor * 1_000_000) + (patch * 100) + code_revision",
     lambda major, minor, patch, revision: major * 50_000_000 + minor * 1_000_000 + patch * 100 + revision,
     39, 99, 9_999),
    ("version_code = (major * 1_000_000_000) + (minor * 1_000_000) + (patch_num * 100) + code_revision",
     lambda major, minor, patch, revision: major * 1_000_000_000 + minor * 1_000_000 + patch * 100 + revision,
     1, 999, 99_999),
    ("version_code = (major * 1_000_000_000) + (minor * 100_000) + (patch * 100) + code_revision",
     lambda major, minor, patch, revision: major * 1_000_000_000 + minor * 100_000 + patch * 100 + revision,
     1, 9_999, 999),
]

def check_cli_pair(root, name, rel, text):
    cli = name.removesuffix("-desktop")
    if not re.search(rf'depends_on "(?:social4hyq/core/)?{re.escape(cli)}"(?:\s|$)', text):
        return
    cli_path = os.path.join(root, "Formula", cli[0], cli + ".rb")
    if not os.path.isfile(cli_path):
        return
    with open(cli_path, encoding="utf-8") as source:
        cli_version = formula_version(source.read())
    pair = (formula_version(text), cli_version)
    if pair[0] != pair[1]:
        report(rel, f"{name} version {pair[0]} differs from paired CLI {cli} version {pair[1]}")


def check_library_paths(root, name, rel, text):
    spec = os.path.join(root, "Resources", name, "app-package.json")
    if os.path.isfile(spec):
        with open(spec, encoding="utf-8") as source:
            paths = [entry.get("path", "") for entry in json.load(source).get("libs", [])]
    else:
        paths = []
    paths += re.findall(r"""["'](lib/[^"']+[.]so(?:[.][0-9]+)+)["']""", text)
    for path in sorted(set(paths)):
        if re.search(r"[.]so[.]\d+[.]\d+[.]\d+(?:$|[.])", path):
            report(rel, f"use a SONAME symlink for {path} instead of the version-specific file")


def code_for_formula(text):
    version = formula_version(text) or ""
    match = re.match(r"^[v]?(\d+)[.](\d+)[.](\d+)(?:$|[.\-+_])", version)
    if not match:
        return None
    major, minor, patch = map(int, match.groups())
    m = re.search(r"^  revision (\d+)$", text, re.MULTILINE)
    revision = int(m[1]) if m else 0
    for marker, compute, max_major, max_minor, max_patch in VERSION_CODE_STYLES:
        if marker in text:
            if (major > max_major or minor > max_minor or patch > max_patch
                    or revision > 99):
                return None
            code = compute(major, minor, patch, revision)
            return code if 1 <= code <= (2 ** 31) - 1 else None
    legacy = re.search(r"[.]to_i / 100\)(?:[ \t]*[+][ \t]*(revision(?:[.]to_i)?|\d+))?", text)
    if legacy:
        extra = legacy[1] or "0"
        return (major * 1_000_000_000 + minor * 100_000 + patch) // 100 + (
            revision if extra.startswith("revision") else int(extra)
        )
    return None


def check_version_code(root, rel, text, base):
    current = code_for_formula(text)
    if any(style[0] in text for style in VERSION_CODE_STYLES) and current is None:
        report(rel, "versionCode components exceed the allocated version or revision slots")
    if ".to_i / 100" in text:
        report(rel, "replace the truncated versionCode encoding that drops the patch tail and revision")
    if not base:
        return
    result = subprocess.run(["git", "show", f"{base}:{rel}"], cwd=root, text=True, capture_output=True)
    if result.returncode:
        return
    old_version = formula_version(result.stdout)
    new_version = formula_version(text)
    previous = code_for_formula(result.stdout)
    if previous is None or current is None:
        return
    if current < previous or (current == previous and old_version != new_version):
        report(rel, f"versionCode {current} must advance from {previous} on a new upstream release")



def main():
    global strict
    ap = argparse.ArgumentParser()
    ap.add_argument("--strict", action="store_true")
    ap.add_argument("--base", help="Git base commit for versionCode monotonicity checks")
    ap.add_argument("--changed", help="JSON list of formula names (default: all)")
    ap.add_argument("--root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))
    args = ap.parse_args()
    strict = args.strict
    root = os.path.abspath(args.root)

    formulae = desktop_formulas(root)
    wanted = set(json.loads(args.changed)) if args.changed else set(formulae)
    for name in sorted(wanted & set(formulae)):
        text = read(root, formulae[name])
        check_version_source(name, formulae[name], text)
        check_version_pins(name, formulae[name], text, root)
        check_zip_dependency(formulae[name], text)
        check_quit_confirmation_ref(name, formulae[name], text, root)
        check_runtime_tool_deps(name, formulae[name], text)
        check_cli_pair(root, name, formulae[name], text)
        check_library_paths(root, name, formulae[name], text)
        check_version_code(root, formulae[name], text, args.base)
    check_clt(root, formulae)

    print(f"check-desktop-standards: {len(wanted & set(formulae))} formula(e) checked, {len(findings)} finding(s)")
    return 1 if strict and findings else 0


if __name__ == "__main__":
    sys.exit(main())
