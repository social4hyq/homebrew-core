#!/usr/bin/env python3
"""Classify a failed `brew install --build-bottle` log to decide whether retry is worthwhile.

Exits 0 ONLY when the failure looks like a transient download/network/CDN error
AND no deterministic compile/patch/configure failure occurred.
Exits 1 otherwise so deterministic build errors fail fast instead of burning another build pass.
"""

from __future__ import annotations

from pathlib import Path
import re
import sys

DETERMINISTIC_RE = re.compile(
    r"|".join([
        r"FAILED:\s+\[code=",
        r"error\[E\d+\]:",
        r"error:\s+could not compile\b",
        r"\bPatch failed\b",
        r"\bHunk #\d+ FAILED\b",
        r"\bCMake Error\b",
        r"\bfatal error:",
        r"\berror:\s+no member named\b",
        r"\berror:\s+use of undeclared identifier\b",
        r"\berror:\s+out-of-line definition of\b",
        r"\bundefined symbol:",
        r"\bold: error: undefined symbol\b",
        r"\bFormula did not build cleanly\b",
    ])
)

TRANSIENT_RE = re.compile(
    r"|".join([
        r"The requested URL returned error:\s*(404|408|429|5\d\d)\b",
        r"\bDownload failed:",
        r"\bFailed to download resource\b",
        r"\bcurl:\s*\(\d+\)",
        r"\bConnection reset by peer\b",
        r"\bTemporary failure in name resolution\b",
        r"\bTLS connect error\b",
        r"\bOperation timed out\b",
        r"\bEmpty reply from server\b",
        r"atomgit\.com[^\n]*\b(404|5\d\d)\b",
    ]),
    re.IGNORECASE,
)


def should_retry(log_text: str) -> bool:
    """Return True iff the tail of log_text indicates a transient network error without build failure."""
    tail = "\n".join(log_text.splitlines()[-500:])
    if DETERMINISTIC_RE.search(tail):
        return False
    return bool(TRANSIENT_RE.search(tail))


def main(argv: list[str] | None = None) -> int:
    args = argv if argv is not None else sys.argv[1:]
    if len(args) != 1:
        print("usage: should-retry-build.py <build.log>", file=sys.stderr)
        return 1
    log_path = Path(args[0])
    if not log_path.is_file():
        return 1
    text = log_path.read_text(encoding="utf-8", errors="replace")
    return 0 if should_retry(text) else 1


if __name__ == "__main__":
    raise SystemExit(main())
