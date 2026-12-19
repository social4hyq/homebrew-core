#!/usr/bin/env python3
"""Validate unified-diff context hygiene and conflict-marker cleanliness for Patches/**/*.patch."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from pathlib import Path
import re
import subprocess
import sys

HUNK_RE = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")
CONFLICT_LINE_RE = re.compile(r"^\+(<{7}|={7}|>{7}|\|{7})(?: .*)?$")


@dataclass(frozen=True)
class PatchIssue:
    path: str
    line_no: int
    message: str


def _parse_count(raw: str | None) -> int:
    return 1 if raw is None else int(raw)


def _check_hunk(
    *,
    path: str,
    header_line_no: int,
    old_start: int,
    old_count: int,
    new_start: int,
    new_count: int,
    has_context: bool,
    has_minus: bool,
    hunks_in_file: int,
    is_new_file: bool,
    is_deleted_file: bool,
    header: str,
) -> PatchIssue | None:
    if is_new_file or (old_start == 0 and old_count == 0):
        return None
    if is_deleted_file or (new_start == 0 and new_count == 0):
        return None
    if has_context:
        return None
    # Full-file replacement (single hunk starting at line 1 deleting original lines)
    if old_start == 1 and old_count > 0 and has_minus and hunks_in_file == 1:
        return None
    return PatchIssue(
        path=path,
        line_no=header_line_no,
        message=f"0-context hunk {header!r} (regenerate with diff -U3 so patch cannot drift silently)",
    )


def check_patch_text(text: str, path: str) -> list[PatchIssue]:
    """Return a list of hygiene issues found in a single .patch file's contents."""
    issues: list[PatchIssue] = []
    lines = text.splitlines()

    # Pre-split into file sections so single-hunk full-file replacement can be detected accurately.
    file_sections: list[list[tuple[int, str]]] = []
    current_section: list[tuple[int, str]] = []
    for idx, line in enumerate(lines, start=1):
        if CONFLICT_LINE_RE.match(line):
            issues.append(
                PatchIssue(
                    path=path,
                    line_no=idx,
                    message=f"unresolved merge conflict marker in added line: {line!r}",
                )
            )
        if line.startswith("diff --git ") or (
            line.startswith("--- ") and (not current_section or any(l.startswith("@@ ") for _, l in current_section))
        ):
            if current_section:
                file_sections.append(current_section)
            current_section = [(idx, line)]
        else:
            current_section.append((idx, line))
    if current_section:
        file_sections.append(current_section)

    for section in file_sections:
        is_new_file = any(line.startswith("--- /dev/null") for _, line in section)
        is_deleted_file = any(line.startswith("+++ /dev/null") for _, line in section)

        hunks: list[tuple[int, int, int, int, int, bool, bool, str]] = []
        active: dict[str, object] | None = None

        for line_no, line in section:
            m = HUNK_RE.match(line)
            if m:
                if active is not None:
                    hunks.append(
                        (
                            int(active["line_no"]),
                            int(active["old_start"]),
                            int(active["old_count"]),
                            int(active["new_start"]),
                            int(active["new_count"]),
                            bool(active["has_context"]),
                            bool(active["has_minus"]),
                            str(active["header"]),
                        )
                    )
                active = {
                    "line_no": line_no,
                    "old_start": int(m.group(1)),
                    "old_count": _parse_count(m.group(2)),
                    "new_start": int(m.group(3)),
                    "new_count": _parse_count(m.group(4)),
                    "has_context": False,
                    "has_minus": False,
                    "header": line.split("@@", 2)[1].strip(),
                }
                continue

            if active is None:
                continue

            if line.startswith("--- ") or line.startswith("+++ ") or line.startswith("diff "):
                hunks.append(
                    (
                        int(active["line_no"]),
                        int(active["old_start"]),
                        int(active["old_count"]),
                        int(active["new_start"]),
                        int(active["new_count"]),
                        bool(active["has_context"]),
                        bool(active["has_minus"]),
                        str(active["header"]),
                    )
                )
                active = None
                continue

            if line.startswith(" "):
                active["has_context"] = True
            elif line.startswith("-"):
                active["has_minus"] = True

        if active is not None:
            hunks.append(
                (
                    int(active["line_no"]),
                    int(active["old_start"]),
                    int(active["old_count"]),
                    int(active["new_start"]),
                    int(active["new_count"]),
                    bool(active["has_context"]),
                    bool(active["has_minus"]),
                    str(active["header"]),
                )
            )

        hunks_in_file = len(hunks)
        for header_line_no, old_start, old_count, new_start, new_count, has_context, has_minus, header in hunks:
            issue = _check_hunk(
                path=path,
                header_line_no=header_line_no,
                old_start=old_start,
                old_count=old_count,
                new_start=new_start,
                new_count=new_count,
                has_context=has_context,
                has_minus=has_minus,
                hunks_in_file=hunks_in_file,
                is_new_file=is_new_file,
                is_deleted_file=is_deleted_file,
                header=f"@@ {header} @@",
            )
            if issue is not None:
                issues.append(issue)

    return issues


def changed_patches(base: str, head: str) -> list[Path]:
    """Return added/modified .patch files under Patches/ between merge-base(base, head) and head."""
    try:
        merge_base = subprocess.check_output(
            ["git", "merge-base", base, head], text=True, stderr=subprocess.PIPE
        ).strip()
    except subprocess.CalledProcessError:
        merge_base = f"{head}^"
    out = subprocess.check_output(
        ["git", "diff", "--name-only", "--diff-filter=AM", f"{merge_base}..{head}", "--", "Patches/"],
        text=True,
    )
    return [Path(line) for line in out.splitlines() if line.endswith(".patch") and Path(line).is_file()]


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Lint Patches/**/*.patch for 0-context hunks and conflict markers.")
    parser.add_argument("--all", action="store_true", help="Check all Patches/**/*.patch files")
    parser.add_argument("--base", default="", help="Base SHA for git diff mode")
    parser.add_argument("--head", default="", help="Head SHA for git diff mode")
    parser.add_argument("paths", nargs="*", help="Explicit patch files or directories to check")
    args = parser.parse_args(argv)

    targets: list[Path] = []
    if args.all:
        targets = sorted(Path("Patches").rglob("*.patch"))
    elif args.base and args.head:
        targets = changed_patches(args.base, args.head)
    elif args.paths:
        for raw in args.paths:
            p = Path(raw)
            if p.is_dir():
                targets.extend(sorted(p.rglob("*.patch")))
            elif p.is_file():
                targets.append(p)
    else:
        parser.error("specify --all, --base/--head, or explicit patch paths")

    all_issues: list[PatchIssue] = []
    for p in targets:
        text = p.read_text(encoding="utf-8", errors="replace")
        all_issues.extend(check_patch_text(text, str(p)))

    if all_issues:
        for issue in all_issues:
            print(f"::error file={issue.path},line={issue.line_no}::{issue.path}:{issue.line_no}: {issue.message}", file=sys.stderr)
        print(f"Found {len(all_issues)} patch hygiene issue(s) across {len(targets)} file(s).", file=sys.stderr)
        return 1

    print(f"check-patch-context: {len(targets)} patch file(s) OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
