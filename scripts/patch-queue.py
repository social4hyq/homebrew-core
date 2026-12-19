#!/usr/bin/env python3
"""Patch-queue management and one-pass compile verification for heavily patched formulae.

Subcommands:
  import    Extract upstream source into a fresh git repo and apply *.patch onto `ohos-patches`.
  rebase    Advance `upstream` to a new tarball/dir and rebase `ohos-patches` onto it.
  export    Export `upstream..HEAD` per-file unified diffs (-U3) back to a Patches directory.
  normalize Regenerate any 0-context .patch files with -U3 against upstream source and verify --fuzz=0.
  check-build Run `ninja -k 0` so all compile errors surface in a single pass.
"""

from __future__ import annotations

import argparse
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import tempfile

REPO_ROOT = Path(__file__).resolve().parents[1]
CHECK_PATCH_CONTEXT = REPO_ROOT / ".github" / "scripts" / "check-patch-context.py"


def _run(cmd: list[str], *, cwd: Path | None = None, check: bool = True) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, cwd=cwd, text=True, capture_output=True, check=check)


def _populate_from_source(source: Path, dest: Path, *, strip_components: int = 1) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    if source.is_dir():
        for entry in source.iterdir():
            if entry.name == ".git":
                continue
            target = dest / entry.name
            if entry.is_dir():
                shutil.copytree(entry, target, symlinks=True)
            else:
                shutil.copy2(entry, target)
        return

    with tarfile.open(source) as tf:
        for member in tf.getmembers():
            parts = Path(member.name).parts
            if len(parts) <= strip_components:
                continue
            rel = Path(*parts[strip_components:])
            if rel.is_absolute() or ".." in rel.parts:
                raise ValueError(f"unsafe archive path: {member.name}")
            target = dest / rel
            if member.isdir():
                target.mkdir(parents=True, exist_ok=True)
            elif member.issym():
                target.parent.mkdir(parents=True, exist_ok=True)
                if target.exists() or target.is_symlink():
                    target.unlink()
                target.symlink_to(member.linkname)
            elif member.isreg():
                target.parent.mkdir(parents=True, exist_ok=True)
                src_f = tf.extractfile(member)
                assert src_f is not None
                with src_f, open(target, "wb") as out_f:
                    shutil.copyfileobj(src_f, out_f)
                target.chmod(member.mode & 0o777)


def _patch_header_comment(patch_path: Path) -> str:
    """Return leading comment lines before diff/--- header."""
    lines = patch_path.read_text(encoding="utf-8", errors="replace").splitlines()
    header: list[str] = []
    for line in lines:
        if line.startswith(("diff ", "--- ", "Index: ")):
            break
        header.append(line)
    while header and not header[-1].strip():
        header.pop()
    return "\n".join(header)


def _patch_targets(patch_path: Path) -> list[str]:
    targets: list[str] = []
    for line in patch_path.read_text(encoding="utf-8", errors="replace").splitlines():
        if line.startswith(("+++ ", "--- ")):
            raw = line[4:].split("\t", 1)[0].strip()
            if raw == "/dev/null":
                continue
            if line.startswith("--- ") and raw.startswith("a/"):
                raw = raw[2:]
            elif line.startswith("+++ ") and raw.startswith("b/"):
                raw = raw[2:]
            if raw not in targets:
                targets.append(raw)
    return targets


def _init_git_repo(worktree: Path) -> None:
    _run(["git", "init", "-b", "upstream", str(worktree)])
    _run(["git", "config", "user.name", "patch-queue"], cwd=worktree)
    _run(["git", "config", "user.email", "patch-queue@local"], cwd=worktree)


def cmd_import(args: argparse.Namespace) -> int:
    worktree = Path(args.worktree).resolve()
    source = Path(args.source).resolve()
    patches_dir = Path(args.patches).resolve()
    if worktree.exists() and any(worktree.iterdir()):
        raise RuntimeError(f"worktree directory already exists and is non-empty: {worktree}")

    _populate_from_source(source, worktree, strip_components=args.strip_components)
    _init_git_repo(worktree)
    _run(["git", "add", "-A"], cwd=worktree)
    _run(["git", "commit", "-q", "-m", "upstream: base import"], cwd=worktree)
    _run(["git", "checkout", "-q", "-b", "ohos-patches"], cwd=worktree)

    patch_files = sorted(patches_dir.glob("*.patch"))
    for patch_file in patch_files:
        res = subprocess.run(
            ["patch", "-p1", "--fuzz=0", "-i", str(patch_file)],
            cwd=worktree,
            text=True,
            capture_output=True,
        )
        if res.returncode != 0:
            raise RuntimeError(
                f"patch {patch_file.name} failed to apply cleanly with --fuzz=0:\n{res.stdout}\n{res.stderr}"
            )
        _run(["git", "add", "-A"], cwd=worktree)
        status = _run(["git", "status", "--porcelain"], cwd=worktree).stdout.strip()
        if not status:
            continue
        header = _patch_header_comment(patch_file)
        msg = f"{patch_file.name}\n\n{header}" if header else patch_file.name
        _run(["git", "commit", "-q", "-m", msg], cwd=worktree)

    print(f"Imported {len(patch_files)} patch(es) onto branch ohos-patches in {worktree}")
    return 0


def cmd_rebase(args: argparse.Namespace) -> int:
    worktree = Path(args.worktree).resolve()
    new_source = Path(args.new_source).resolve()
    _run(["git", "checkout", "-q", "upstream"], cwd=worktree)
    for entry in list(worktree.iterdir()):
        if entry.name == ".git":
            continue
        if entry.is_dir() and not entry.is_symlink():
            shutil.rmtree(entry)
        else:
            entry.unlink()
    _populate_from_source(new_source, worktree, strip_components=args.strip_components)
    _run(["git", "add", "-A"], cwd=worktree)
    _run(["git", "commit", "-q", "--allow-empty", "-m", f"upstream: {new_source.name}"], cwd=worktree)

    res = subprocess.run(
        ["git", "rebase", "upstream", "ohos-patches"],
        cwd=worktree,
        text=True,
        capture_output=True,
    )
    if res.returncode != 0:
        print(res.stdout, file=sys.stderr)
        print(res.stderr, file=sys.stderr)
        print(
            f"Rebase stopped with conflicts in {worktree}. Resolve conflicts, run `git rebase --continue`, then `patch-queue.py export`.",
            file=sys.stderr,
        )
        return 1
    print(f"Rebased ohos-patches cleanly onto {new_source.name} in {worktree}")
    return 0


def _sanitize_patch_name(rel_path: str) -> str:
    return rel_path.replace("/", "_") + ".patch"


def cmd_export(args: argparse.Namespace) -> int:
    worktree = Path(args.worktree).resolve()
    out_dir = Path(args.out).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)
    changed = _run(["git", "diff", "--name-only", f"{args.base}..HEAD"], cwd=worktree).stdout.splitlines()

    written: list[Path] = []
    for rel in changed:
        diff_res = _run(["git", "diff", "-U3", "--no-color", f"{args.base}..HEAD", "--", rel], cwd=worktree)
        out_path = out_dir / _sanitize_patch_name(rel)
        existing_header = _patch_header_comment(out_path) if out_path.is_file() else f"OHOS: adapt {rel}."
        body = diff_res.stdout
        content = f"{existing_header}\n\n{body}" if existing_header else body
        out_path.write_text(content, encoding="utf-8")
        written.append(out_path)

    if written:
        lint = subprocess.run(
            [sys.executable, str(CHECK_PATCH_CONTEXT), *[str(p) for p in written]],
            text=True,
            capture_output=True,
        )
        if lint.returncode != 0:
            print(lint.stderr, file=sys.stderr)
            return 1
    print(f"Exported {len(written)} patch(es) with -U3 to {out_dir}")
    return 0


def cmd_normalize(args: argparse.Namespace) -> int:
    source = Path(args.source).resolve()
    patches_dir = Path(args.patches).resolve()
    patch_files = sorted(patches_dir.glob("*.patch"))

    bad_files: set[Path] = set()
    for p in patch_files:
        res = subprocess.run([sys.executable, str(CHECK_PATCH_CONTEXT), str(p)], capture_output=True, text=True)
        if res.returncode != 0:
            bad_files.add(p)

    if not bad_files:
        print(f"normalize: all {len(patch_files)} patch(es) in {patches_dir} already have context.")
        return 0

    with tempfile.TemporaryDirectory() as tmp:
        src_dir = Path(tmp) / "src"
        _populate_from_source(source, src_dir, strip_components=args.strip_components)

        for patch_file in patch_files:
            if patch_file not in bad_files:
                res = subprocess.run(
                    ["patch", "-p1", "--fuzz=0", "-i", str(patch_file)],
                    cwd=src_dir,
                    capture_output=True,
                    text=True,
                )
                if res.returncode != 0:
                    raise RuntimeError(
                        f"{patch_file.name} failed to apply:\n{res.stdout}\n{res.stderr}"
                    )
                continue

            # Snapshot pre-patch targets so we regenerate `-U3` cleanly against this exact state.
            targets = _patch_targets(patch_file)
            before_dir = Path(tmp) / "before"
            if before_dir.exists():
                shutil.rmtree(before_dir)
            for rel in targets:
                src_target = src_dir / rel
                dst_before = before_dir / rel
                if src_target.exists():
                    dst_before.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(src_target, dst_before)

            res = subprocess.run(
                ["patch", "-p1", "-i", str(patch_file)],
                cwd=src_dir,
                capture_output=True,
                text=True,
            )
            if res.returncode != 0:
                raise RuntimeError(
                    f"{patch_file.name} failed to apply during normalization:\n{res.stdout}\n{res.stderr}"
                )

            header = _patch_header_comment(patch_file)
            diff_chunks: list[str] = []
            for rel in targets:
                a_path = before_dir / rel
                b_path = src_dir / rel
                if a_path.is_file() and b_path.is_file():
                    d = subprocess.run(
                        ["diff", "-u", "--label", f"a/{rel}", "--label", f"b/{rel}", str(a_path), str(b_path)],
                        capture_output=True,
                        text=True,
                    )
                    if d.returncode not in (0, 1):
                        raise RuntimeError(f"diff -u failed for {rel}: {d.stderr}")
                    if d.stdout:
                        diff_chunks.append(d.stdout)
                elif not a_path.is_file() and b_path.is_file():
                    d = subprocess.run(
                        ["diff", "-u", "--label", "/dev/null", "--label", f"b/{rel}", "/dev/null", str(b_path)],
                        capture_output=True,
                        text=True,
                    )
                    diff_chunks.append(d.stdout)
                elif a_path.is_file() and not b_path.is_file():
                    d = subprocess.run(
                        ["diff", "-u", "--label", f"a/{rel}", "--label", "/dev/null", str(a_path), "/dev/null"],
                        capture_output=True,
                        text=True,
                    )
                    diff_chunks.append(d.stdout)

            new_body = "".join(diff_chunks)
            new_text = f"{header}\n\n{new_body}" if header else new_body
            patch_file.write_text(new_text, encoding="utf-8")

        # Re-verify every patch from a fresh extract with --fuzz=0 + context check.
        verify_dir = Path(tmp) / "verify"
        _populate_from_source(source, verify_dir, strip_components=args.strip_components)
        for patch_file in patch_files:
            res = subprocess.run(
                ["patch", "-p1", "--fuzz=0", "-i", str(patch_file)],
                cwd=verify_dir,
                capture_output=True,
                text=True,
            )
            if res.returncode != 0:
                raise RuntimeError(
                    f"verification --fuzz=0 failed for {patch_file.name}:\n{res.stdout}\n{res.stderr}"
                )

    lint = subprocess.run(
        [sys.executable, str(CHECK_PATCH_CONTEXT), *[str(p) for p in sorted(bad_files)]],
        capture_output=True,
        text=True,
    )
    if lint.returncode != 0:
        raise RuntimeError(f"context check failed after normalization:\n{lint.stderr}")
    print(f"Normalized {len(bad_files)} patch(es) to -U3 and verified all {len(patch_files)} patches with --fuzz=0")
    return 0


def cmd_check_build(args: argparse.Namespace) -> int:
    cmd = ["ninja", "-C", args.build_dir, "-k", "0"]
    if args.targets:
        cmd.extend(args.targets)
    return subprocess.run(cmd).returncode


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Patch-queue workflow helper for OHOS formulae.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_imp = sub.add_parser("import")
    p_imp.add_argument("--source", required=True)
    p_imp.add_argument("--patches", required=True)
    p_imp.add_argument("--worktree", required=True)
    p_imp.add_argument("--strip-components", type=int, default=1)

    p_reb = sub.add_parser("rebase")
    p_reb.add_argument("--worktree", required=True)
    p_reb.add_argument("--new-source", required=True)
    p_reb.add_argument("--strip-components", type=int, default=1)

    p_exp = sub.add_parser("export")
    p_exp.add_argument("--worktree", required=True)
    p_exp.add_argument("--out", required=True)
    p_exp.add_argument("--base", default="upstream")

    p_norm = sub.add_parser("normalize")
    p_norm.add_argument("--source", required=True)
    p_norm.add_argument("--patches", required=True)
    p_norm.add_argument("--strip-components", type=int, default=1)

    p_chk = sub.add_parser("check-build")
    p_chk.add_argument("--build-dir", required=True)
    p_chk.add_argument("targets", nargs="*")

    args = parser.parse_args(argv)
    if args.cmd == "import":
        return cmd_import(args)
    if args.cmd == "rebase":
        return cmd_rebase(args)
    if args.cmd == "export":
        return cmd_export(args)
    if args.cmd == "normalize":
        return cmd_normalize(args)
    return cmd_check_build(args)


if __name__ == "__main__":
    raise SystemExit(main())
