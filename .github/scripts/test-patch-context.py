#!/usr/bin/env python3
"""Unit tests for check-patch-context.py."""

from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
import unittest

SCRIPT_PATH = Path(__file__).resolve().with_name("check-patch-context.py")
SPEC = importlib.util.spec_from_file_location("check_patch_context", SCRIPT_PATH)
assert SPEC and SPEC.loader
cpc = importlib.util.module_from_spec(SPEC)
sys.modules["check_patch_context"] = cpc
SPEC.loader.exec_module(cpc)


class TestCheckPatchContext(unittest.TestCase):
    def test_valid_u3_patch(self) -> None:
        patch = (
            "--- a/foo.cpp\n"
            "+++ b/foo.cpp\n"
            "@@ -10,6 +10,7 @@\n"
            " int a = 1;\n"
            " int b = 2;\n"
            " int c = 3;\n"
            "+int d = 4;\n"
            " return 0;\n"
            " }\n"
        )
        self.assertEqual(cpc.check_patch_text(patch, "a.patch"), [])

    def test_rejects_zero_context_insertion(self) -> None:
        patch = (
            "--- a/foo.h\n"
            "+++ b/foo.h\n"
            "@@ -62,0 +68,3 @@\n"
            "+#ifdef Q_OS_HARMONY\n"
            "+    int x;\n"
            "+#endif\n"
        )
        issues = cpc.check_patch_text(patch, "bad.patch")
        self.assertEqual(len(issues), 1)
        self.assertIn("0-context hunk", issues[0].message)

    def test_rejects_zero_context_deletion(self) -> None:
        patch = (
            "--- a/foo.cpp\n"
            "+++ b/foo.cpp\n"
            "@@ -42,2 +41,0 @@\n"
            "-    oldLine1();\n"
            "-    oldLine2();\n"
        )
        issues = cpc.check_patch_text(patch, "bad-del.patch")
        self.assertEqual(len(issues), 1)

    def test_allows_new_and_deleted_files(self) -> None:
        new_file = (
            "--- /dev/null\n"
            "+++ b/new.cpp\n"
            "@@ -0,0 +1,2 @@\n"
            "+int f() { return 1; }\n"
            "+// end\n"
        )
        del_file = (
            "--- a/old.cpp\n"
            "+++ /dev/null\n"
            "@@ -1,2 +0,0 @@\n"
            "-int f() { return 1; }\n"
            "-// end\n"
        )
        self.assertEqual(cpc.check_patch_text(new_file, "new.patch"), [])
        self.assertEqual(cpc.check_patch_text(del_file, "del.patch"), [])

    def test_allows_single_hunk_full_file_replacement(self) -> None:
        patch = (
            "--- a/node/index.js\n"
            "+++ b/node/index.js\n"
            "@@ -1,3 +1 @@\n"
            "-line1\n"
            "-line2\n"
            "-line3\n"
            "+module.exports = require('../wasm/wasm-node.cjs')\n"
        )
        self.assertEqual(cpc.check_patch_text(patch, "full.patch"), [])

    def test_rejects_conflict_markers(self) -> None:
        patch = (
            "--- a/window.cpp\n"
            "+++ b/window.cpp\n"
            "@@ -10,6 +10,9 @@\n"
            " ctx1\n"
            " ctx2\n"
            "+||||||| old_base.cpp\n"
            "+foo();\n"
            "+=======\n"
            " ctx3\n"
        )
        issues = cpc.check_patch_text(patch, "conflict.patch")
        self.assertEqual(len(issues), 2)
        self.assertTrue(all("conflict marker" in i.message for i in issues))


if __name__ == "__main__":
    unittest.main()
