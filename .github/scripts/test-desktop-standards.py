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
    rule_cases = [
        ("unused zip depends_on", '  depends_on "zip"\n', {}, 1),
        ("unused zip build depends_on", '  depends_on "zip" => :build\n', {}, 1),
        ("zip invoked by system passes", '  depends_on "zip"\n', {"body": '  def install\n    system "zip", "-r", "a.zip", "b"\n  end\n'}, 0),
        ("zip invoked via shell_output passes", '  depends_on "zip" => [:build, :test]\n', {"body": '  def test\n    shell_output("zip -tq x.zip")\n  end\n'}, 0),
        ("zip extension in url is not a call", '  url "https://example.com/a-1.0.zip"\n  depends_on "zip"\n', {}, 1),
        ("quit-confirmation wired in main.cjs", '  # quit-confirmation.cjs\n', {"js": "require('./quit-confirmation.cjs')\n"}, 0),
        ("quit-confirmation only in stage.py and tests", '  # quit-confirmation.cjs\n',
         {"stage": "'quit-confirmation.cjs'\n", "test_js": "require('./quit-confirmation.cjs')\n"}, 1),
        ("quit-confirmation only in test file", '  # quit-confirmation.cjs\n', {"test_js": "quit-confirmation\n"}, 1),
        ("no quit-confirmation mention passes", "", {}, 0),
        ("untagged ohos-sdk-toolchains flagged", '  depends_on "ohos-sdk-toolchains"\n', {}, 1),
        ("untagged ohos-app flagged", '  depends_on "ohos-app"\n', {}, 1),
        ("qualified untagged ohos-app flagged", '  depends_on "social4hyq/core/ohos-app"\n', {}, 1),
        ("build-tagged ohos-sdk-toolchains passes", '  depends_on "ohos-sdk-toolchains" => :build\n', {}, 0),
        ("brewui exempt from runtime tool dep rule", '  depends_on "ohos-app"\n', {"formula_name": "brewui-desktop"}, 0),
        ("legacy truncated versionCode flagged",
         '  revision 4\n',
         {"body": '  def install\n    major, minor, patch = version.to_s.split(".").map(&:to_i)\n'
                  '    version_code = (format("%<major>02d%<minor>04d%<patch>05d",\n'
                  '                           major: major, minor: minor, patch: patch).to_i / 100) + 3\n  end\n'},
         1),
        ("v2 versionCode passes",
         '  revision 4\n',
         {"body": '  def install\n    major, minor, patch = version.to_s.split(".").map(&:to_i)\n'
                  '    code_revision = revision.to_i\n'
                  '    version_code = 10_000_000 + (major * 250_000_000) + (minor * 1_000_000) + (patch * 100) + code_revision\n  end\n'},
         0),
        ("v2 revision out of range flagged",
         '  revision 100\n',
         {"body": '  def install\n    major, minor, patch = version.to_s.split(".").map(&:to_i)\n'
                  '    code_revision = revision.to_i\n'
                  '    version_code = 10_000_000 + (major * 250_000_000) + (minor * 1_000_000) + (patch * 100) + code_revision\n  end\n'},
         1),
        ("hard-coded library minor version flagged", "",
         {"body": '  def install\n    cp "lib/libbz2.so.1.0.8", prefix\n  end\n'},
         1),
    ]
    for label, extra, opts, expect in rule_cases:
        opts = opts or {}
        root = tempfile.mkdtemp(prefix="desktop-standards-rules.")
        try:
            os.makedirs(os.path.join(root, "Formula/o"))
            os.makedirs(os.path.join(root, "Formula/t"))
            fname = opts.get("formula_name", "t-desktop")
            if fname != "t-desktop":
                os.makedirs(os.path.join(root, "Formula", fname[0]))
            app_dir = os.path.join(root, "Resources", fname, "app")
            os.makedirs(app_dir)
            os.makedirs(os.path.join(root, "Resources/t-desktop/tests"))
            clt_url, clt_sha = "https://example.com/clt.tar.gz", "1" * 64
            with open(os.path.join(root, "Formula/o/ohos-hap-clt.rb"), "w") as fh:
                fh.write(f'class OhosHapClt < Formula\n  url "{clt_url}"\n  sha256 "{clt_sha}"\nend\n')
            body = opts.get("body", '  def install\n  end\n')
            fdir = fname[0] if fname != "t-desktop" else "t"
            klass = "BrewuiDesktop" if fname == "brewui-desktop" else "TDesktop"
            with open(os.path.join(root, "Formula", fdir, f"{fname}.rb"), "w") as fh:
                fh.write(f'class {klass} < Formula\n  url "{RELEASE_ASSET}"\n  sha256 "{SHA}"\n{extra}{body}end\n')
            with open(os.path.join(app_dir, "main.cjs"), "w") as fh:
                fh.write(opts.get("js", ""))
            if "stage" in opts:
                with open(os.path.join(root, "Resources/t-desktop/stage.py"), "w") as fh:
                    fh.write(opts["stage"])
            if "test_js" in opts:
                with open(os.path.join(root, "Resources/t-desktop/tests/main.test.cjs"), "w") as fh:
                    fh.write(opts["test_js"])
            out = subprocess.run([sys.executable, SCRIPT, "--strict", "--changed", json.dumps([fname]), "--root", root],
                                 capture_output=True, text=True)
            got = [line for line in out.stdout.splitlines() if line.startswith("::error")]
            ok = out.returncode == (1 if expect else 0) and len(got) == expect
        finally:
            shutil.rmtree(root)
        if ok:
            passed += 1
        else:
            failed += 1
        print(("ok   - " if ok else "FAIL - "), label, f"({len(got)} finding(s), rc={out.returncode})")
    print(f"{passed} passed, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
