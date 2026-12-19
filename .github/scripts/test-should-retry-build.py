#!/usr/bin/env python3
"""Unit tests for should-retry-build.py."""

from __future__ import annotations

import importlib.util
from pathlib import Path
import sys
import unittest

SCRIPT_PATH = Path(__file__).resolve().with_name("should-retry-build.py")
SPEC = importlib.util.spec_from_file_location("should_retry_build", SCRIPT_PATH)
assert SPEC and SPEC.loader
srb = importlib.util.module_from_spec(SPEC)
sys.modules["should_retry_build"] = srb
SPEC.loader.exec_module(srb)


class TestShouldRetryBuild(unittest.TestCase):
    def test_retries_on_transient_atomgit_404(self) -> None:
        log = (
            "==> Downloading https://atomgit.com/social4hyq/homebrew-core/releases/download/foo/bar.tar.gz\n"
            "curl: (22) The requested URL returned error: 404\n"
            "Error: Failed to download resource \"foo\"\n"
        )
        self.assertTrue(srb.should_retry(log))

    def test_retries_on_curl_timeout(self) -> None:
        log = "curl: (28) Operation timed out after 30000 milliseconds\n"
        self.assertTrue(srb.should_retry(log))

    def test_skips_retry_on_ninja_cpp_compile_error(self) -> None:
        log = (
            "FAILED: [code=1] snow_shot/CMakeFiles/snow_shot.dir/foo.cpp.o\n"
            "foo.cpp:12:5: error: no member named 'bar' in 'Baz'\n"
        )
        self.assertFalse(srb.should_retry(log))

    def test_skips_retry_on_rustc_error(self) -> None:
        log = (
            "error[E0046]: not all trait items implemented, missing: `remove_where`\n"
            "error: could not compile `gpui-ohos` (lib) due to 1 previous error\n"
        )
        self.assertFalse(srb.should_retry(log))

    def test_skips_retry_on_patch_failure(self) -> None:
        log = "Hunk #1 FAILED at 62.\nError: Patch failed\n"
        self.assertFalse(srb.should_retry(log))

    def test_skips_retry_when_download_warn_precedes_compile_error(self) -> None:
        log = (
            "curl: (22) The requested URL returned error: 404\n"
            "Trying mirror...\n"
            "FAILED: [code=1] app.o\n"
            "fatal error: 'missing.h' file not found\n"
        )
        self.assertFalse(srb.should_retry(log))


if __name__ == "__main__":
    unittest.main()
