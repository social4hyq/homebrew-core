#!/usr/bin/env python3
"""Offline unit tests for scripts/patch-queue.py."""

from __future__ import annotations

import importlib.util
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT_PATH = Path(__file__).resolve().with_name("patch-queue.py")
SPEC = importlib.util.spec_from_file_location("patch_queue", SCRIPT_PATH)
assert SPEC and SPEC.loader
pq = importlib.util.module_from_spec(SPEC)
sys.modules["patch_queue"] = pq
SPEC.loader.exec_module(pq)

CHECK_PATCH_CONTEXT = Path(__file__).resolve().parents[1] / ".github" / "scripts" / "check-patch-context.py"


class TestPatchQueue(unittest.TestCase):
    def test_normalize_converts_zero_context_to_u3(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "upstream"
            src.mkdir()
            header = src / "demo.h"
            header.write_text(
                "class Demo {\n"
                "  public:\n"
                "    void existingA();\n"
                "    void existingB();\n"
                "  private:\n"
                "    int m_a = 0;\n"
                "    int m_b = 1;\n"
                "};\n",
                encoding="utf-8",
            )

            patches = root / "patches"
            patches.mkdir()
            bad_patch = patches / "demo.h.patch"
            bad_patch.write_text(
                "OHOS: adapt demo.h for HarmonyOS.\n\n"
                "--- a/demo.h\n"
                "+++ b/demo.h\n"
                "@@ -6,0 +7,3 @@\n"
                "+#ifdef Q_OS_HARMONY\n"
                "+    int m_ohos = 0;\n"
                "+#endif\n",
                encoding="utf-8",
            )

            rc = pq.main(["normalize", "--source", str(src), "--patches", str(patches)])
            self.assertEqual(rc, 0)
            updated = bad_patch.read_text(encoding="utf-8")
            self.assertIn("OHOS: adapt demo.h for HarmonyOS.", updated)
            self.assertIn("     int m_a = 0;", updated)
            self.assertIn("+#ifdef Q_OS_HARMONY", updated)

            lint = subprocess.run([sys.executable, str(CHECK_PATCH_CONTEXT), str(bad_patch)], capture_output=True)
            self.assertEqual(lint.returncode, 0)

    def test_import_and_export_round_trip(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            src = root / "src"
            src.mkdir()
            (src / "main.cpp").write_text("int f() {\n    int x = 1;\n    return x;\n}\n", encoding="utf-8")

            patches_in = root / "patches-in"
            patches_in.mkdir()
            (patches_in / "main.cpp.patch").write_text(
                "OHOS: return 2 in f().\n\n"
                "--- a/main.cpp\n"
                "+++ b/main.cpp\n"
                "@@ -1,4 +1,4 @@\n"
                " int f() {\n"
                "-    int x = 1;\n"
                "+    int x = 2;\n"
                "     return x;\n"
                " }\n",
                encoding="utf-8",
            )

            wt = root / "worktree"
            self.assertEqual(pq.main(["import", "--source", str(src), "--patches", str(patches_in), "--worktree", str(wt)]), 0)
            patches_out = root / "patches-out"
            self.assertEqual(pq.main(["export", "--worktree", str(wt), "--out", str(patches_out)]), 0)
            exported = patches_out / "main.cpp.patch"
            self.assertTrue(exported.is_file())
            self.assertIn("+    int x = 2;", exported.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
