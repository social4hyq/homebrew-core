#!/usr/bin/env python3
"""Offline unit tests for autobump_custom.py rewriters against real tap formulae."""

from __future__ import annotations

from pathlib import Path
import re
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import autobump_custom as ac  # noqa: E402

REPO_ROOT = Path(__file__).resolve().parents[2]
DUMMY_SHA = "a" * 40
DUMMY_SHA256 = "b" * 64
DUMMY_SHA256_2 = "c" * 64


class TestAutobumpCustom(unittest.TestCase):
    def _read(self, rel: str) -> str:
        return (REPO_ROOT / rel).read_text(encoding="utf-8")

    def test_antigravity_cli(self) -> None:
        src = self._read("Formula/a/antigravity-cli.rb")
        url = "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.0-999/linux-arm/cli_linux_arm64.tar.gz"
        out = ac.rewrite_antigravity_cli(src, "1.6.0", url, DUMMY_SHA256)
        self.assertIn(f'  url "{url}"\n', out)
        self.assertIn('  version "1.6.0"\n', out)
        self.assertIn(f'  sha256 "{DUMMY_SHA256}"\n', out)
        self.assertIsNone(re.search(r"^  revision \d+$", out, re.M))

    def test_antigravity_desktop(self) -> None:
        src = self._read("Formula/a/antigravity-desktop.rb")
        url = "https://storage.googleapis.com/antigravity-public/antigravity-hub/2.42.0-999/linux-arm/Antigravity.tar.gz"
        out = ac.rewrite_antigravity_desktop(src, url, DUMMY_SHA256)
        self.assertIn(f'  url "{url}",\n', out)
        self.assertIn(f'  sha256 "{DUMMY_SHA256}"\n', out)
        self.assertIsNone(re.search(r"^  revision \d+$", out, re.M))

    def test_zed_desktop(self) -> None:
        src = self._read("Formula/z/zed-desktop.rb")
        url = f"https://github.com/zed-industries/zed/archive/{DUMMY_SHA}.tar.gz"
        out = ac.rewrite_zed_desktop(src, "1.33.0", url, DUMMY_SHA256)
        self.assertIn(f'  url "{url}"\n', out)
        self.assertIn('  version "1.33.0"\n', out)
        self.assertIn(f'  sha256 "{DUMMY_SHA256}"\n', out)
        self.assertIsNone(re.search(r"^  revision \d+$", out, re.M))

    def test_rscode_desktop(self) -> None:
        src = self._read("Formula/r/rscode-desktop.rb")
        url = "https://github.com/rokartur/rscode/archive/refs/tags/v1.152.0.1.tar.gz"
        vurl = "https://github.com/microsoft/vscode/archive/refs/tags/1.152.0.tar.gz"
        out = ac.rewrite_rscode_desktop(src, url, DUMMY_SHA256, vurl, DUMMY_SHA256_2)
        self.assertIn(f'  url "{url}"\n', out)
        self.assertIn(f'  sha256 "{DUMMY_SHA256}"\n', out)
        self.assertIn(f'    url "{vurl}"\n    sha256 "{DUMMY_SHA256_2}"\n', out)
        self.assertIsNone(re.search(r"^  revision \d+$", out, re.M))

    def test_avalonia_openharmony(self) -> None:
        src = self._read("Formula/a/avalonia-openharmony.rb")
        url = "https://github.com/AvaloniaUI/Avalonia/archive/refs/tags/12.3.0.tar.gz"
        skia_url = "https://api.nuget.org/v3-flatcontainer/skiasharp.nativeassets.linux/3.120.0/skiasharp.nativeassets.linux.3.120.0.nupkg"
        hb_url = "https://api.nuget.org/v3-flatcontainer/harfbuzzsharp.nativeassets.linux/8.4.0.0/harfbuzzsharp.nativeassets.linux.8.4.0.nupkg"
        out = ac.rewrite_avalonia_openharmony(
            src,
            url,
            DUMMY_SHA256,
            xamlx_rev=DUMMY_SHA,
            dbus_rev=DUMMY_SHA,
            skia_url_sha=(skia_url, DUMMY_SHA256_2),
            hb_url_sha=(hb_url, DUMMY_SHA256_2),
        )
        self.assertIn(f'  url "{url}"\n', out)
        self.assertIn(f'        revision: "{DUMMY_SHA}"', out)
        self.assertIn(f'    url "{skia_url}"\n    sha256 "{DUMMY_SHA256_2}"', out)
        self.assertIn(f'    url "{hb_url}"\n    sha256 "{DUMMY_SHA256_2}"', out)

    def test_ghostty_desktop_and_libghostty_vt(self) -> None:
        for rel, res in (
            ("Formula/g/ghostty-desktop.rb", "zig-libxev"),
            ("Formula/lib/libghostty-vt.rb", "pixels"),
        ):
            src = self._read(rel)
            url = "https://github.com/ghostty-org/ghostty/archive/refs/tags/v1.5.0.tar.gz"
            rurl = "https://deps.files.ghostty.org/updated-1.tar.gz"
            out = ac.rewrite_ghostty_formula(src, url, DUMMY_SHA256, {res: (rurl, DUMMY_SHA256_2)})
            self.assertIn(f'  url "{url}"\n', out)
            self.assertIn(f'  sha256 "{DUMMY_SHA256}"\n', out)
            self.assertIn(f'    url "{rurl}"\n    sha256 "{DUMMY_SHA256_2}"', out)
            self.assertIsNone(re.search(r"^  revision \d+$", out, re.M))

    def test_qt_ohos_sdk(self) -> None:
        src = self._read("Formula/q/qt-ohos-sdk.rb")
        out = ac.rewrite_qt_ohos_sdk(src, "6.13.0-beta1", DUMMY_SHA)
        self.assertIn('      tag:      "v6.13.0-beta1",', out)
        self.assertIn(f'      revision: "{DUMMY_SHA}"', out)

    def test_warp_desktop_and_tui(self) -> None:
        for rel in ("Formula/w/warp-desktop.rb", "Formula/w/warp-tui.rb"):
            src = self._read(rel)
            url = f"https://github.com/warpdotdev/warp/archive/{DUMMY_SHA}.tar.gz"
            burl = f"https://media.githubusercontent.com/media/warpdotdev/warp/{DUMMY_SHA}/crates/input_classifier/models/onnx/bert_tiny_v3.onnx"
            out = ac.rewrite_warp(src, "0.2026.12.18.dev-aaaaaaa", url, DUMMY_SHA256, burl, DUMMY_SHA256_2)
            self.assertIn(f'  url "{url}"\n', out)
            self.assertIn('  version "0.2026.12.18.dev-aaaaaaa"\n', out)
            self.assertIn(f'    url "{burl}"\n    sha256 "{DUMMY_SHA256_2}"', out)
            self.assertIsNone(re.search(r"^  revision \d+$", out, re.M))

    def test_dotnet_and_dotnet_at_11(self) -> None:
        src12 = self._read("Formula/d/dotnet.rb")
        out12, next_rev = ac.rewrite_dotnet(src12, DUMMY_SHA, DUMMY_SHA256, new_version=None)
        self.assertEqual(next_rev, 10)
        self.assertIn(f'  OHOS_SOURCE_REVISION = "{DUMMY_SHA}".freeze', out12)
        self.assertIn(f'      url "https://github.com/dotnet/dotnet/archive/{DUMMY_SHA}.tar.gz"', out12)
        self.assertIn(f'      sha256 "{DUMMY_SHA256}"', out12)
        self.assertIn("  revision 10\n", out12)

        src11 = self._read("Formula/d/dotnet@11.rb")
        out11, rev11 = ac.rewrite_dotnet(src11, DUMMY_SHA, DUMMY_SHA256, new_version="11.0.101")
        self.assertIsNone(rev11)
        self.assertIn(f'  OHOS_SOURCE_REVISION = "{DUMMY_SHA}".freeze', out11)
        self.assertIn('      version "11.0.101"\n', out11)
        self.assertIsNone(re.search(r"^  revision \d+$", out11, re.M))

    def test_parse_branch_formula(self) -> None:
        known = {
            "magpie",
            "magpie-desktop",
            "claude-code",
            "claude-code.latest",
            "claude-code-desktop",
            "dotnet",
            "dotnet@11",
            "t3-code-cli",
            "t3-code-desktop",
        }
        self.assertEqual(ac.parse_branch_formula("bump-magpie-0.1.6658", known), "magpie")
        self.assertEqual(ac.parse_branch_formula("bump-magpie-desktop-0.1.6658", known), "magpie-desktop")
        self.assertEqual(ac.parse_branch_formula("bump-claude-code.latest-2.1.352", known), "claude-code.latest")
        self.assertEqual(ac.parse_branch_formula("bump-dotnet@11-11.0.101", known), "dotnet@11")
        self.assertEqual(ac.parse_branch_formula("bump-t3-code-desktop-0.1.16", known), "t3-code-desktop")
        self.assertIsNone(ac.parse_branch_formula("feature-foo", known))

    def test_find_blocking_deps(self) -> None:
        import os

        orig_cwd = os.getcwd()
        os.chdir(REPO_ROOT)
        self.addCleanup(os.chdir, orig_cwd)
        known = ac.all_tap_formulae()
        self.assertEqual(ac.find_blocking_deps("genoffice-desktop", {"genoffice"}, [], known), ["genoffice"])
        self.assertEqual(
            ac.find_blocking_deps("t3-code-desktop", set(), ["bump-t3-code-cli-0.1.16"], known),
            ["t3-code-cli"],
        )
        self.assertEqual(
            ac.find_blocking_deps("magpie-desktop", set(), ["bump-magpie-0.1.6658"], known),
            ["magpie"],
        )
        self.assertEqual(
            ac.find_blocking_deps("magpie", set(), ["bump-magpie-desktop-0.1.6658"], known),
            [],
        )
        self.assertEqual(
            ac.find_blocking_deps("avalonia-openharmony", set(), ["bump-dotnet@11-11.0.101"], known),
            [],
        )

    def test_major_minor_bump_detection(self) -> None:
        self.assertTrue(ac.is_major_or_minor_bump("1.8.3", "1.9.0"))
        self.assertTrue(ac.is_major_or_minor_bump("1.9.0", "2.0.0"))
        self.assertTrue(ac.is_major_or_minor_bump("0.233.0", "0.234.0"))
        self.assertFalse(ac.is_major_or_minor_bump("1.9.0", "1.9.1"))
        self.assertFalse(ac.is_major_or_minor_bump("1.151.0.3", "1.151.0.4"))
        self.assertFalse(ac.is_major_or_minor_bump("20261218", "20261219"))

    def test_evaluate_bump_policy(self) -> None:
        import os

        orig_cwd = os.getcwd()
        os.chdir(REPO_ROOT)
        self.addCleanup(os.chdir, orig_cwd)
        heavy = ac.evaluate_bump_policy("snow-shot-desktop", "1.8.3", "1.9.0")
        self.assertIsNotNone(heavy)
        assert heavy is not None
        self.assertEqual(heavy["action"], "issue")
        self.assertGreaterEqual(int(heavy["patch_count"]), 30)

        self.assertIsNone(ac.evaluate_bump_policy("snow-shot-desktop", "1.9.0", "1.9.1"))
        self.assertIsNone(ac.evaluate_bump_policy("snow-shot-desktop", "1.8.3", "1.9.0", force=True))
        self.assertIsNone(ac.evaluate_bump_policy("magpie-desktop", "0.233.0", "0.234.0"))

    def test_rewrite_opencv_formula(self) -> None:
        opencv_text = (REPO_ROOT / "Formula/o/opencv.rb").read_text(encoding="utf-8")
        out = ac.rewrite_opencv_formula(
            opencv_text,
            "https://github.com/opencv/opencv/archive/refs/tags/5.2.0.tar.gz",
            "a" * 64,
            "https://github.com/opencv/opencv_contrib/archive/refs/tags/5.2.0.tar.gz",
            "b" * 64,
        )
        self.assertIn("opencv/archive/refs/tags/5.2.0.tar.gz", out)
        self.assertIn("opencv_contrib/archive/refs/tags/5.2.0.tar.gz", out)
        self.assertIn(f'sha256 "{"a" * 64}"', out)
        self.assertIn(f'sha256 "{"b" * 64}"', out)
        self.assertNotIn("\n  revision ", out)

        ss_text = (REPO_ROOT / "Formula/s/snow-shot-opencv.rb").read_text(encoding="utf-8")
        ss_out = ac.rewrite_opencv_formula(
            ss_text,
            "https://github.com/opencv/opencv/archive/refs/tags/4.15.0.tar.gz",
            "c" * 64,
            "https://github.com/opencv/opencv_contrib/archive/refs/tags/4.15.0.tar.gz",
            "d" * 64,
        )
        self.assertIn("opencv/archive/refs/tags/4.15.0.tar.gz", ss_out)
        self.assertIn("opencv_contrib/archive/refs/tags/4.15.0.tar.gz", ss_out)
        self.assertNotIn("\n  revision ", ss_out)

    def test_rewrite_genoffice_desktop_and_parse_bottle(self) -> None:
        go_text = (REPO_ROOT / "Formula/g/genoffice.rb").read_text(encoding="utf-8")
        parsed = ac.parse_formula_bottle("genoffice", go_text)
        self.assertIsNotNone(parsed)
        assert parsed is not None
        ver, burl, bsha = parsed
        self.assertTrue(ver)
        self.assertTrue(burl.endswith(".arm64_ohos.bottle.tar.gz"))
        self.assertEqual(len(bsha), 64)

        gd_text = (REPO_ROOT / "Formula/g/genoffice-desktop.rb").read_text(encoding="utf-8")
        out = ac.rewrite_genoffice_desktop(
            gd_text,
            "https://github.com/genspark-ai/genoffice/archive/refs/tags/v0.16.0.tar.gz",
            "e" * 64,
            burl,
            bsha,
        )
        self.assertIn("genoffice/archive/refs/tags/v0.16.0.tar.gz", out)
        self.assertIn(burl, out)
        self.assertNotIn("\n  revision ", out)

    def test_extract_and_rewrite_opencode_desktop(self) -> None:
        import io
        import tarfile

        buf = io.BytesIO()
        with tarfile.open(fileobj=buf, mode="w:gz") as tf:
            cargo = b'[workspace.dependencies]\nrune = { git = "https://github.com/anomalyco/rune", rev = "1234567890abcdef1234567890abcdef12345678" }\n'
            info = tarfile.TarInfo("opencode-2.8.0/packages/desktop/Cargo.toml")
            info.size = len(cargo)
            tf.addfile(info, io.BytesIO(cargo))
        rev = ac.extract_opencode_rune_rev(buf.getvalue())
        self.assertEqual(rev, "1234567890abcdef1234567890abcdef12345678")

        oc_text = (REPO_ROOT / "Formula/o/opencode-desktop.rb").read_text(encoding="utf-8")
        out = ac.rewrite_opencode_desktop(
            oc_text,
            "https://github.com/anomalyco/opencode/archive/refs/tags/v2.8.0.tar.gz",
            "1" * 64,
            f"https://github.com/anomalyco/rune/archive/{rev}.tar.gz",
            "2" * 64,
        )
        self.assertIn("opencode/archive/refs/tags/v2.8.0.tar.gz", out)
        self.assertIn(f"rune/archive/{rev}.tar.gz", out)
        self.assertNotIn("\n  revision ", out)


if __name__ == "__main__":
    unittest.main()
