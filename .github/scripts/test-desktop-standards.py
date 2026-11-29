#!/usr/bin/env python3
# Regression test for the version derivation and the pin comparison in
# check-desktop-standards.py. Both read the stable url, which this tap writes
# in several shapes, and a wrong match fails quietly: it reports no version,
# or lets a stale vendor url through.
import json
import os
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SCRIPT = os.path.join(ROOT, ".github", "scripts", "check-desktop-standards.py")
RELEASE_ASSET = "https://github.com/o/r/releases/download/v1.15.1/obsidian-1.15.1.asar.gz"
SHA = "3f6808c14204063349d5a7a59b9f2f637958063fa85eeebe767e13e06d314c0f"

# url -> version a formula with that url takes when it has no explicit `version`.
# The Electron release zip is reported twice: as the url, and for deriving no version.
URLS = [
    ("https://github.com/x/y/archive/refs/tags/v0.13.886.tar.gz", "0.13.886"),
    ("https://github.com/x/y/archive/refs/tags/v1.0_snow-shot.tar.gz", "1.0"),
    (RELEASE_ASSET, "1.15.1"),
    ("https://github.com/o/r/releases/download/v1.15.1/obsidian-1.15.1-arm64.tar.gz", "1.15.1"),
    ("https://github.com/u/b/releases/download/v4.4.0/bruno_4.4.0_arm64_linux.deb", "4.4.0"),
    ("https://github.com/u/b/releases/download/v1.2.3/other-9.9.9.deb", None),
    ("https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip", None),
    ("https://storage.googleapis.com/a/2.34.0-588/linux-arm/Antigravity.tar.gz", "2.34.0"),
    ("https://downloads.claude.ai/apt/stable/pool/main/c/claude_6.28899.6_arm64.deb", None),
    ("https://x/v1.2.3/thing-1.2.3.tar.gz", None),
]

# The Electron release zip is reported both as the url and for deriving no version.
ELECTRON_URL = "https://gitcode.com/CPF-Electron/Electron/releases/download/v40.0.1/v40.0.1.20261028.2-release.zip"

# vendor.json -> findings expected for a formula that pins it.
PINS = [
    ({"version": "1.15.1", "url": RELEASE_ASSET, "sha256": SHA}, 0),
    ({"version": "1.15.1", "url": URLS[3][0], "sha256": SHA}, 1),
    ({"version": "1.15.1", "url": RELEASE_ASSET, "sha256": "0" * 64}, 1),
    ({"version": "1.15.0", "url": RELEASE_ASSET, "sha256": SHA}, 1),
    ({"version": "1.15.1"}, 0),
    ({"version": "1.15.0"}, 1),
]


def findings(url, pin):
    """Run the check over a scratch tap holding one formula that pins `pin`."""
    root = tempfile.mkdtemp(prefix="desktop-standards-test.")
    try:
        os.makedirs(os.path.join(root, "Formula/t"))
        os.makedirs(os.path.join(root, "Resources/t-desktop"))
        with open(os.path.join(root, "Formula/t/t-desktop.rb"), "w") as fh:
            fh.write(f'class TDesktop < Formula\n  url "{url}"\n  sha256 "{SHA}"\n\n'
                     '  VERSION_PINS = %w[\n    Resources/t-desktop/vendor.json\n  ].freeze\nend\n')
        with open(os.path.join(root, "Resources/t-desktop/vendor.json"), "w") as fh:
            json.dump(pin, fh)
        out = subprocess.run([sys.executable, SCRIPT, "--root", root], capture_output=True, text=True)
        if out.returncode not in (0, 1):
            print(out.stderr)
        return [line for line in out.stdout.splitlines() if line.startswith("::")]
    finally:
        shutil.rmtree(root)


def main():
    passed = failed = 0
    # An Electron release zip is reported as the url as well.
    cases = [(url.split("/")[2] + " " + str(want), findings(url, {"version": want}),
              0 if want else 2 if "CPF-Electron" in url else 1)
             for url, want in URLS]
    cases += [(str(sorted(str(value) for value in pin.values())), findings(RELEASE_ASSET, pin), expect)
              for pin, expect in PINS]
    for label, got, expect in cases:
        ok = len(got) == expect
        if ok:
            passed += 1
        else:
            failed += 1
        print(("ok   - " if ok else "FAIL - "), label, f"({len(got)} finding(s))")
        for line in got if not ok else []:
            print("        ", line)
    print(f"{passed} passed, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
