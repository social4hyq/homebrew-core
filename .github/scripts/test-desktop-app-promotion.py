"""Exercise candidate selection without signing or calling either release host."""
import argparse
import hashlib
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile

module_spec = importlib.util.spec_from_file_location(
    "publish_candidate", Path(__file__).with_name("backfill_desktop_apps.py"),
)
promotion = importlib.util.module_from_spec(module_spec)
module_spec.loader.exec_module(promotion)


class CandidateTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)
        self.contents = b"bytes from the accepted outer installer"
        self.digest = hashlib.sha256(self.contents).hexdigest()
        self.args = argparse.Namespace(
            repo="owner/repo", formula="orca-desktop", candidate_id=42, accepted_sha256=self.digest,
        )
        self.artifact = {"id": 42, "name": "candidate-app-orca-desktop-run13", "expired": False}

    def candidate(self, contents=None):
        def download(_artifact, _token, _repo, destination):
            with ZipFile(destination, "w") as archive:
                archive.writestr("Orca.app", self.contents if contents is None else contents)
                archive.writestr("source-commit", "a" * 40)
                archive.writestr("report.json", json.dumps({"version_name": "1.4.329", "app_sha256": self.digest}))

        with (
            patch.object(promotion, "github_json", return_value=self.artifact),
            patch.object(promotion, "download_artifact", side_effect=download),
            patch.object(promotion, "verify_candidate_source") as verify,
        ):
            result = promotion.approved_candidate(self.args, self.directory, "", self.directory, "1.4.329")
            verify.assert_called_once_with(self.directory, "orca-desktop", "a" * 40)
            return result

    def test_returns_the_original_accepted_bytes(self):
        self.assertEqual(self.candidate().read_bytes(), self.contents)

    def test_rejects_a_normal_app_artifact(self):
        self.artifact["name"] = "app-orca-desktop-run13"
        with self.assertRaisesRegex(SystemExit, "not a current candidate"):
            self.candidate()

    def test_refuses_changed_bytes_even_if_the_report_matches(self):
        with self.assertRaisesRegex(SystemExit, "bytes do not match"):
            self.candidate(b"changed payload")

    def test_refuses_overwriting_another_payload_with_the_same_version_code(self):
        old = {"sha256": "previous", "version_code": 1}
        with self.assertRaisesRegex(SystemExit, "higher versionCode"):
            promotion.check_candidate_version(old, {"sha256": "different", "version_code": 1})
        promotion.check_candidate_version(old, {"sha256": "different", "version_code": 2})
        promotion.check_candidate_version(old, old)


if __name__ == "__main__":
    unittest.main()
