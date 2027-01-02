#!/usr/bin/env python3
"""Unit tests for .github/scripts/promote-bottle.sh."""

import hashlib
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).with_name("promote-bottle.sh")


class PromoteBottleTests(unittest.TestCase):
    def _make_bottle_fixture(self, tmpdir: Path, payload: bytes = b"fake-bottle"):
        tarball_name = "foo--1.2.3.arm64_ohos.bottle.tar.gz"
        tarball = tmpdir / tarball_name
        tarball.write_bytes(payload)
        sha = hashlib.sha256(payload).hexdigest()
        bottle_json = tmpdir / "foo--1.2.3.arm64_ohos.bottle.json"
        bottle_json.write_text(
            json.dumps(
                {
                    "foo": {
                        "formula": {"versions": {"stable": "1.2.3"}},
                        "bottle": {
                            "rebuild": 0,
                            "root_url": "https://github.com/social4hyq/homebrew-core/releases/download/foo-v1.2.3-ci9",
                            "tags": {
                                "arm64_ohos": {
                                    "cellar": ":any_skip_relocation",
                                    "filename": "foo-1.2.3.arm64_ohos.bottle.tar.gz",
                                    "local_filename": tarball_name,
                                    "sha256": sha,
                                }
                            },
                        },
                    }
                }
            ),
            encoding="utf-8",
        )
        return bottle_json, tarball

    def test_rewrite_root_url_updates_json_and_verifies_sha(self):
        with tempfile.TemporaryDirectory() as tmp:
            bottle_json, _ = self._make_bottle_fixture(Path(tmp))
            new_root = "https://atomgit.com/social4hyq/homebrew-core/releases/download/foo-v1.2.3-r2"
            res = subprocess.run(
                ["bash", str(SCRIPT), "rewrite-root-url", str(bottle_json), new_root],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            updated = json.loads(bottle_json.read_text(encoding="utf-8"))
            self.assertEqual(updated["foo"]["bottle"]["root_url"], new_root)

    def test_rewrite_root_url_rejects_sha_mismatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            bottle_json, tarball = self._make_bottle_fixture(Path(tmp), b"good")
            tarball.write_bytes(b"corrupted")
            new_root = "https://atomgit.com/social4hyq/homebrew-core/releases/download/foo-v1.2.3-r2"
            res = subprocess.run(
                ["bash", str(SCRIPT), "rewrite-root-url", str(bottle_json), new_root],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("sha256 mismatch", res.stderr)
            # Original JSON must remain untouched on failure.
            original = json.loads(bottle_json.read_text(encoding="utf-8"))
            self.assertIn("ci9", original["foo"]["bottle"]["root_url"])

    def test_rewrite_root_url_rejects_missing_tarball(self):
        with tempfile.TemporaryDirectory() as tmp:
            bottle_json, tarball = self._make_bottle_fixture(Path(tmp))
            tarball.unlink()
            new_root = "https://atomgit.com/social4hyq/homebrew-core/releases/download/foo-v1.2.3-r2"
            res = subprocess.run(
                ["bash", str(SCRIPT), "rewrite-root-url", str(bottle_json), new_root],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("missing", res.stderr)

    def test_bottle_version_supports_current_homebrew_json(self):
        cases = [
            ({"name": "foo", "pkg_version": "1.2.3_4"}, "1.2.3"),
            ({"name": "foo", "pkg_version": "1.2.3"}, "1.2.3"),
            ({"name": "foo", "versions": {"stable": "1.2.3"}}, "1.2.3"),
            ({"name": "foo", "pkg_version": "0.2026.12.13.dev-8bf2b55"}, "0.2026.12.13.dev-8bf2b55"),
        ]
        for metadata, expected in cases:
            with tempfile.TemporaryDirectory() as tmp:
                path = Path(tmp) / "foo.bottle.json"
                path.write_text(json.dumps({"foo": {"formula": metadata}}), encoding="utf-8")
                res = subprocess.run(
                    ["bash", "-c", f'source "{SCRIPT}" && bottle_version "{path}"'],
                    capture_output=True,
                    text=True,
                    check=False,
                )
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertEqual(res.stdout.strip(), expected)

    def test_stage_without_sha_emits_promoted_false(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "gh_output.txt"
            env = os.environ.copy()
            env.update(
                {
                    "FORMULA": "foo",
                    "PROMOTE_FROM_SHA": "",
                    "GITHUB_OUTPUT": str(out),
                }
            )
            res = subprocess.run(
                ["bash", str(SCRIPT), "stage"],
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertEqual(out.read_text(encoding="utf-8").strip(), "promoted=false")


if __name__ == "__main__":
    unittest.main()
