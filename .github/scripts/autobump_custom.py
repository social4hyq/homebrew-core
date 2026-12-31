#!/usr/bin/env python3
"""Custom discovery and formula-rewriting helpers for autobump.sh.

Subcommands:
  discover --allowlist "<space-sep>" [--only "<formula>"]
      Prints "<formula>\\t<latest>" lines for formulae whose upstream versions
      cannot be tracked cleanly by `brew livecheck`.

  update <formula> <latest>
      Rewrites the formula file in-place for <latest> and prints JSON metadata:
      {"branch", "title", "commit_msg", "pr_body", "version", "formula_path"}.
      Exits 0 on success, 2 on graceful skip (reason on stderr), 1 on error.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import urllib.error
import urllib.request

CUSTOM_DISCOVER = frozenset({
    "qt-ohos-sdk",
    "warp-desktop",
    "warp-tui",
    "dotnet",
    "dotnet@11",
})

CUSTOM_UPDATE = frozenset({
    "antigravity-cli",
    "antigravity-desktop",
    "zed-desktop",
    "rscode-desktop",
    "avalonia-openharmony",
    "ghostty-desktop",
    "libghostty-vt",
    "qt-ohos-sdk",
    "warp-desktop",
    "warp-tui",
    "dotnet",
    "dotnet@11",
    "opencv",
    "snow-shot-opencv",
    "genoffice-desktop",
    "opencode-desktop",
})

ANTIGRAVITY_CLI_MANIFEST = (
    "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_arm64.json"
)
ANTIGRAVITY_DESKTOP_DOWNLOAD = "https://antigravity.google/download/linux"

USER_AGENT = "social4hyq-homebrew-core-autobump/1.0"


class SkipBump(Exception):
    """Raised when a candidate should be skipped gracefully (exit 2)."""


class BumpError(Exception):
    """Raised when a candidate fails with an error (exit 1)."""


def formula_path_for(formula: str) -> Path:
    """Return the Formula/<subdir>/<formula>.rb path relative to repo root."""
    subdir = "lib" if formula.startswith("lib") else formula[0]
    path = Path("Formula") / subdir / f"{formula}.rb"
    if not path.is_file():
        matches = sorted(Path("Formula").glob(f"*/{formula}.rb"))
        if not matches:
            raise BumpError(f"{formula}: formula file not found")
        path = matches[0]
    return path


def http_get_bytes(url: str, *, headers: dict[str, str] | None = None, timeout: int = 60) -> bytes:
    """Fetch URL content as bytes."""
    req_headers = {"User-Agent": USER_AGENT}
    if headers:
        req_headers.update(headers)
    req = urllib.request.Request(url, headers=req_headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.read()
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise BumpError(f"HTTP GET failed for {url}: {exc}") from exc


def http_get_text(url: str, *, headers: dict[str, str] | None = None, timeout: int = 60) -> str:
    """Fetch URL content decoded as UTF-8 text."""
    return http_get_bytes(url, headers=headers, timeout=timeout).decode("utf-8", errors="replace")


def download_sha256(url: str, *, timeout: int = 300) -> tuple[str, bytes]:
    """Download URL and return (hex_sha256, content_bytes)."""
    data = http_get_bytes(url, timeout=timeout)
    return hashlib.sha256(data).hexdigest(), data


def github_headers() -> dict[str, str]:
    """Return GitHub API headers with GITHUB_TOKEN if available."""
    headers = {"Accept": "application/vnd.github+json"}
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("HOMEBREW_GITHUB_API_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    return headers


def git_ls_remote(repo_url: str, *refs: str) -> list[tuple[str, str]]:
    """Run `git ls-remote` and return [(sha, refname), ...]."""
    cmd = ["git", "ls-remote", repo_url, *refs]
    try:
        out = subprocess.check_output(cmd, text=True, stderr=subprocess.PIPE, timeout=60)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
        raise BumpError(f"git ls-remote failed for {repo_url}: {exc}") from exc
    result: list[tuple[str, str]] = []
    for line in out.splitlines():
        parts = line.split("\t", 1)
        if len(parts) == 2:
            result.append((parts[0].strip(), parts[1].strip()))
    return result


def resolve_tag_sha(repo_url: str, tag: str) -> str:
    """Resolve a git tag to its commit SHA, preferring peeled annotated tags."""
    pairs = git_ls_remote(repo_url, f"refs/tags/{tag}^{{}}", f"refs/tags/{tag}")
    for sha, ref in pairs:
        if ref.endswith("^{}"):
            return sha
    for sha, ref in pairs:
        if ref == f"refs/tags/{tag}":
            return sha
    raise BumpError(f"tag {tag} not found in {repo_url}")


def last_non_bottle_commit_age_days(formula_path: Path) -> float:
    """Return days since the last human (non-bottle) commit touching formula_path."""
    cmd = ["git", "log", "-n", "20", "--format=%ct\t%s", "--", str(formula_path)]
    try:
        out = subprocess.check_output(cmd, text=True, stderr=subprocess.DEVNULL, timeout=15)
    except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
        return 999.0
    bottle_re = re.compile(r"^[^:\s]+: (add|update) .+ bottle\.$")
    now = datetime.now(timezone.utc).timestamp()
    for line in out.splitlines():
        ts_str, _, subj = line.partition("\t")
        if not bottle_re.match(subj.strip()):
            return max(0.0, (now - float(ts_str)) / 86400.0)
    return 999.0


# ---------------------------------------------------------------------------
# Discovery for CUSTOM_DISCOVER formulae
# ---------------------------------------------------------------------------


def _parse_qt_version(ver: str) -> tuple[tuple[int, ...], int, int]:
    """Sort key for qt-ohos-sdk versions: (numeric_parts, is_release, pre_num)."""
    m = re.match(r"^(\d+(?:\.\d+)*)(?:-(alpha|beta|rc)(\d*))?$", ver)
    if not m:
        return ((0,), 0, 0)
    nums = tuple(int(x) for x in m.group(1).split("."))
    pre_kind = m.group(2)
    if pre_kind is None:
        return (nums, 3, 0)
    rank = {"alpha": 0, "beta": 1, "rc": 2}[pre_kind]
    pre_num = int(m.group(3)) if m.group(3) else 0
    return (nums, rank, pre_num)


def discover_qt_ohos_sdk() -> str | None:
    path = formula_path_for("qt-ohos-sdk")
    text = path.read_text(encoding="utf-8")
    m_cur = re.search(r'^\s+tag:\s+"v?([^"]+)"', text, re.M)
    if not m_cur:
        return None
    current = m_cur.group(1)
    pairs = git_ls_remote("https://gitcode.com/ohos-qt/qt-harmonyos-src.git", "--tags")
    candidates: list[str] = []
    for _, ref in pairs:
        if ref.endswith("^{}") or not ref.startswith("refs/tags/"):
            continue
        tag = ref.removeprefix("refs/tags/")
        m = re.match(r"^v?(\d+\.\d+\.\d+(?:-(?:alpha|beta|rc)\d*)?)$", tag)
        if m:
            candidates.append(m.group(1))
    if not candidates:
        return None
    latest = max(candidates, key=_parse_qt_version)
    if _parse_qt_version(latest) > _parse_qt_version(current):
        return latest
    return None


def discover_warp(formula: str, *, force: bool) -> str | None:
    path = formula_path_for(formula)
    text = path.read_text(encoding="utf-8")
    m_cur = re.search(r"https://github\.com/warpdotdev/warp/archive/([0-9a-f]{40})\.tar\.gz", text)
    if not m_cur:
        return None
    current_sha = m_cur.group(1)
    pairs = git_ls_remote("https://github.com/warpdotdev/warp.git", "refs/heads/main")
    if not pairs:
        return None
    head_sha = pairs[0][0]
    if head_sha == current_sha:
        return None
    if not force and last_non_bottle_commit_age_days(path) < 7.0:
        return None
    return head_sha


def discover_dotnet_at_11() -> str | None:
    path = formula_path_for("dotnet@11")
    text = path.read_text(encoding="utf-8")
    m_cur = re.search(r'^\s+version\s+"([^"]+)"', text, re.M)
    if not m_cur:
        return None
    current = tuple(int(x) for x in m_cur.group(1).split("."))
    pairs = git_ls_remote("https://github.com/dotnet/dotnet.git", "--tags", "refs/tags/v11.0.1*")
    versions: list[str] = []
    for _, ref in pairs:
        if ref.endswith("^{}") or not ref.startswith("refs/tags/"):
            continue
        tag = ref.removeprefix("refs/tags/")
        m = re.match(r"^v(11\.0\.1\d\d)$", tag)
        if m:
            versions.append(m.group(1))
    if not versions:
        return None
    latest = max(versions, key=lambda v: tuple(int(x) for x in v.split(".")))
    if tuple(int(x) for x in latest.split(".")) > current:
        return latest
    return None


def discover_dotnet(*, force: bool) -> str | None:
    path = formula_path_for("dotnet")
    text = path.read_text(encoding="utf-8")
    m_cur = re.search(r'OHOS_SOURCE_REVISION\s*=\s*"([0-9a-f]{40})"', text)
    if not m_cur:
        return None
    current_sha = m_cur.group(1)
    pairs = git_ls_remote("https://github.com/dotnet/dotnet.git", "refs/heads/main")
    if not pairs:
        return None
    head_sha = pairs[0][0]
    if head_sha == current_sha:
        return None
    if not force and last_non_bottle_commit_age_days(path) < 7.0:
        return None
    return head_sha


def cmd_discover(allowlist: list[str], only: str) -> int:
    force = bool(only)
    for formula in allowlist:
        if formula not in CUSTOM_DISCOVER:
            continue
        if only and formula != only:
            continue
        try:
            if formula == "qt-ohos-sdk":
                latest = discover_qt_ohos_sdk()
            elif formula in ("warp-desktop", "warp-tui"):
                latest = discover_warp(formula, force=force)
            elif formula == "dotnet@11":
                latest = discover_dotnet_at_11()
            elif formula == "dotnet":
                latest = discover_dotnet(force=force)
            else:
                latest = None
        except BumpError as exc:
            print(f"::warning::{formula} custom discover failed: {exc}", file=sys.stderr)
            continue
        if latest:
            print(f"{formula}\t{latest}")
    return 0


# ---------------------------------------------------------------------------
# Pure formula-text rewriters (tested offline in test_autobump_custom.py)
# ---------------------------------------------------------------------------


def _drop_revision_stanza(text: str) -> str:
    return re.sub(r"^  revision \d+\n", "", text, count=1, flags=re.M)


def _increment_revision_stanza(text: str) -> tuple[str, int]:
    m = re.search(r"^  revision (\d+)$", text, re.M)
    if m:
        next_rev = int(m.group(1)) + 1
        updated = text[: m.start(1)] + str(next_rev) + text[m.end(1) :]
        return updated, next_rev
    m_lic = re.search(r'^  license [^\n]+\n', text, re.M)
    if not m_lic:
        raise BumpError("could not find license line to insert revision")
    updated = text[: m_lic.end()] + "  revision 1\n" + text[m_lic.end() :]
    return updated, 1


def _replace_resource_url_sha(text: str, resource_name: str, new_url: str, new_sha: str) -> str:
    pattern = re.compile(
        r'([ ]+resource "' + re.escape(resource_name) + r'" do\n'
        r'[ ]+url )"[^"]+"(\n'
        r'[ ]+sha256 )"[^"]+"',
        re.M,
    )
    if not pattern.search(text):
        raise BumpError(f'resource "{resource_name}" url/sha256 block not found')
    return pattern.sub(rf'\g<1>"{new_url}"\g<2>"{new_sha}"', text, count=1)


def _replace_resource_revision(text: str, resource_name: str, new_rev: str) -> str:
    pattern = re.compile(
        r'(  resource "' + re.escape(resource_name) + r'" do\n'
        r'    url "[^"]+",\n'
        r'        revision: )"[^"]+"',
        re.M,
    )
    if not pattern.search(text):
        raise BumpError(f'resource "{resource_name}" revision block not found')
    return pattern.sub(rf'\g<1>"{new_rev}"', text, count=1)


def _replace_top_url_sha(text: str, new_url: str, new_sha: str) -> str:
    text, n_url = re.subn(r'^(  url )"[^"]+"', rf'\g<1>"{new_url}"', text, count=1, flags=re.M)
    if n_url != 1:
        raise BumpError("top-level url stanza not found")
    text, n_sha = re.subn(r'^(  sha256 )"[0-9a-f]{64}"', rf'\g<1>"{new_sha}"', text, count=1, flags=re.M)
    if n_sha != 1:
        raise BumpError("top-level sha256 stanza not found")
    return text


def rewrite_antigravity_cli(text: str, new_version: str, new_url: str, new_sha: str) -> str:
    url_re = re.compile(
        r'^  url "[^"]+" \\\n'
        r'      "[^"]+"$',
        re.M,
    )
    if url_re.search(text):
        text = url_re.sub(f'  url "{new_url}"', text, count=1)
    else:
        text, n_url = re.subn(r'^  url "[^"]+"$', f'  url "{new_url}"', text, count=1, flags=re.M)
        if n_url != 1:
            raise BumpError("antigravity-cli url stanza not found")
    text, n_ver = re.subn(r'^  version "[^"]+"$', f'  version "{new_version}"', text, count=1, flags=re.M)
    if n_ver != 1:
        raise BumpError("antigravity-cli version stanza not found")
    text, n_sha = re.subn(r'^  sha256 "[0-9a-f]{64}"$', f'  sha256 "{new_sha}"', text, count=1, flags=re.M)
    if n_sha != 1:
        raise BumpError("antigravity-cli sha256 stanza not found")
    return _drop_revision_stanza(text)


def rewrite_antigravity_desktop(text: str, new_url: str, new_sha: str) -> str:
    text, n_url = re.subn(r'^  url "[^"]+",$', f'  url "{new_url}",', text, count=1, flags=re.M)
    if n_url != 1:
        raise BumpError("antigravity-desktop url stanza not found")
    text, n_sha = re.subn(r'^  sha256 "[0-9a-f]{64}"$', f'  sha256 "{new_sha}"', text, count=1, flags=re.M)
    if n_sha != 1:
        raise BumpError("antigravity-desktop sha256 stanza not found")
    return _drop_revision_stanza(text)


def rewrite_zed_desktop(text: str, new_version: str, new_url: str, new_sha: str) -> str:
    text = _replace_top_url_sha(text, new_url, new_sha)
    text, n_ver = re.subn(r'^  version "[^"]+"$', f'  version "{new_version}"', text, count=1, flags=re.M)
    if n_ver != 1:
        raise BumpError("zed-desktop version stanza not found")
    return _drop_revision_stanza(text)


def rewrite_rscode_desktop(
    text: str,
    new_url: str,
    new_sha: str,
    vscode_url: str | None = None,
    vscode_sha: str | None = None,
) -> str:
    text = _replace_top_url_sha(text, new_url, new_sha)
    if vscode_url and vscode_sha:
        text = _replace_resource_url_sha(text, "vscode", vscode_url, vscode_sha)
    return _drop_revision_stanza(text)


def rewrite_avalonia_openharmony(
    text: str,
    new_url: str,
    new_sha: str,
    *,
    xamlx_rev: str | None = None,
    dbus_rev: str | None = None,
    skia_url_sha: tuple[str, str] | None = None,
    hb_url_sha: tuple[str, str] | None = None,
) -> str:
    text = _replace_top_url_sha(text, new_url, new_sha)
    if xamlx_rev:
        text = _replace_resource_revision(text, "xamlx", xamlx_rev)
    if dbus_rev:
        text = _replace_resource_revision(text, "avalonia-dbus", dbus_rev)
    if skia_url_sha:
        text = _replace_resource_url_sha(text, "skiasharp-native", skia_url_sha[0], skia_url_sha[1])
    if hb_url_sha:
        text = _replace_resource_url_sha(text, "harfbuzzsharp-native", hb_url_sha[0], hb_url_sha[1])
    return _drop_revision_stanza(text)


def rewrite_ghostty_formula(
    text: str,
    new_url: str,
    new_sha: str,
    resource_updates: dict[str, tuple[str, str]],
) -> str:
    text = _replace_top_url_sha(text, new_url, new_sha)
    for rname, (rurl, rsha) in resource_updates.items():
        text = _replace_resource_url_sha(text, rname, rurl, rsha)
    return _drop_revision_stanza(text)


def rewrite_qt_ohos_sdk(text: str, new_version: str, new_sha: str) -> str:
    text, n_tag = re.subn(r'^(      tag:\s+)"[^"]+"', rf'\g<1>"v{new_version}"', text, count=1, flags=re.M)
    if n_tag != 1:
        raise BumpError("qt-ohos-sdk tag stanza not found")
    text, n_rev = re.subn(r'^(      revision:\s+)"[0-9a-f]{40}"', rf'\g<1>"{new_sha}"', text, count=1, flags=re.M)
    if n_rev != 1:
        raise BumpError("qt-ohos-sdk revision stanza not found")
    return _drop_revision_stanza(text)


def rewrite_warp(
    text: str,
    new_version: str,
    new_url: str,
    new_sha: str,
    bert_url: str,
    bert_sha: str,
) -> str:
    text = _replace_top_url_sha(text, new_url, new_sha)
    text, n_ver = re.subn(r'^  version "[^"]+"$', f'  version "{new_version}"', text, count=1, flags=re.M)
    if n_ver != 1:
        raise BumpError("warp version stanza not found")
    text = _replace_resource_url_sha(text, "bert-tiny-v3", bert_url, bert_sha)
    return _drop_revision_stanza(text)


def rewrite_dotnet(
    text: str,
    new_sha: str,
    tarball_sha256: str,
    *,
    new_version: str | None = None,
) -> tuple[str, int | None]:
    text, n_const = re.subn(
        r'^(  OHOS_SOURCE_REVISION = )"[0-9a-f]{40}"',
        rf'\g<1>"{new_sha}"',
        text,
        count=1,
        flags=re.M,
    )
    if n_const != 1:
        raise BumpError("OHOS_SOURCE_REVISION constant not found")
    new_url = f"https://github.com/dotnet/dotnet/archive/{new_sha}.tar.gz"
    text, n_url = re.subn(
        r'^(      url )"https://github\.com/dotnet/dotnet/archive/[0-9a-f]{40}\.tar\.gz"',
        rf'\g<1>"{new_url}"',
        text,
        count=1,
        flags=re.M,
    )
    if n_url != 1:
        raise BumpError("dotnet OHOS url stanza not found")
    text, n_sha = re.subn(
        r'^(      sha256 )"[0-9a-f]{64}"',
        rf'\g<1>"{tarball_sha256}"',
        text,
        count=1,
        flags=re.M,
    )
    if n_sha != 1:
        raise BumpError("dotnet OHOS sha256 stanza not found")
    if new_version is not None:
        text, n_ver = re.subn(
            r'^(      version )"[^"]+"',
            rf'\g<1>"{new_version}"',
            text,
            count=1,
            flags=re.M,
        )
        if n_ver != 1:
            raise BumpError("dotnet@11 OHOS version stanza not found")
        return _drop_revision_stanza(text), None
    return _increment_revision_stanza(text)


# ---------------------------------------------------------------------------
# Per-formula update handlers (fetch upstream metadata + rewrite file)
# ---------------------------------------------------------------------------


def _extract_ghostty_zon_deps(tar_bytes: bytes) -> dict[str, list[str]]:
    """Parse build.zig.zon and pkg/*/build.zig.zon from a ghostty tarball."""
    dep_urls: dict[str, list[str]] = {}
    zon_entries: list[tuple[str, str]] = []
    with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode="r:gz") as tf:
        for member in tf.getmembers():
            if not member.isfile():
                continue
            parts = member.name.split("/", 1)
            rel = parts[1] if len(parts) == 2 else parts[0]
            if rel == "build.zig.zon" or (rel.startswith("pkg/") and rel.endswith("/build.zig.zon")):
                fobj = tf.extractfile(member)
                if fobj is not None:
                    zon_entries.append((rel, fobj.read().decode("utf-8", errors="replace")))

    # Deterministic order: root build.zig.zon first, then pkg/* sorted.
    zon_entries.sort(key=lambda item: (0 if item[0] == "build.zig.zon" else 1, item[0]))
    dep_re = re.compile(r"\.([A-Za-z0-9_]+)\s*=\s*\.\{([^{}]*)\}", re.S)
    url_re = re.compile(r'\.url\s*=\s*"([^"]+)"')
    for _, content in zon_entries:
        for m in dep_re.finditer(content):
            key = m.group(1)
            u_m = url_re.search(m.group(2))
            if u_m:
                dep_urls.setdefault(key, []).append(u_m.group(1))
    return dep_urls


def _match_ghostty_resource_url(res_name: str, old_url: str, dep_urls: dict[str, list[str]]) -> str:
    """Match a ghostty-desktop / libghostty-vt resource to its URL in build.zig.zon."""
    base = res_name.removeprefix("zig-")
    idx = 0
    m_idx = re.match(r"^(.*)-(\d+)$", base)
    if m_idx:
        base = m_idx.group(1)
        idx = int(m_idx.group(2)) - 1
    norm = base.replace("-", "_")

    candidates = dep_urls.get(norm)
    if not candidates:
        aliases = {
            "bindings": "dear_bindings",
            "aro": "arocc",
            "jetbrains_mono": "jetbrains_mono",
        }
        if norm in aliases:
            candidates = dep_urls.get(aliases[norm])

    if candidates and 0 <= idx < len(candidates):
        return candidates[idx]

    # Fallback: match by URL host/prefix when dep key was renamed or differs.
    all_urls = [u for urls in dep_urls.values() for u in urls]
    if old_url in all_urls:
        return old_url
    m_prefix = re.match(r"^(https://deps\.files\.ghostty\.org/[A-Za-z0-9_]+)-", old_url)
    if m_prefix:
        prefix = m_prefix.group(1) + "-"
        prefix_matches = [u for u in all_urls if u.startswith(prefix)]
        if len(prefix_matches) == 1:
            return prefix_matches[0]
    m_gh = re.match(r"^(https://(?:github\.com|codeberg\.org)/[^/]+/[^/]+/)", old_url)
    if m_gh:
        prefix = m_gh.group(1)
        gh_matches = [u for u in all_urls if u.startswith(prefix)]
        if len(gh_matches) == 1:
            return gh_matches[0]

    raise SkipBump(f"could not match ghostty resource '{res_name}' ({old_url}) in build.zig.zon")


def update_antigravity_cli(path: Path, latest: str) -> dict[str, str]:
    manifest = json.loads(http_get_text(ANTIGRAVITY_CLI_MANIFEST))
    if manifest.get("version") != latest or not manifest.get("url"):
        raise SkipBump(f"manifest version {manifest.get('version')!r} != expected {latest!r}")
    new_url = manifest["url"]
    new_sha, _ = download_sha256(new_url)
    updated = rewrite_antigravity_cli(path.read_text(encoding="utf-8"), latest, new_url, new_sha)
    path.write_text(updated, encoding="utf-8")
    return {
        "branch": f"bump-antigravity-cli-{latest}",
        "title": f"antigravity-cli {latest}",
        "commit_msg": f"antigravity-cli: update to {latest}",
        "pr_body": f"Automated version bump (antigravity-cli {latest}) from upstream manifest.",
        "version": latest,
        "formula_path": str(path),
    }


def update_antigravity_desktop(path: Path, latest: str) -> dict[str, str]:
    html = http_get_text(ANTIGRAVITY_DESKTOP_DOWNLOAD)
    pattern = re.compile(
        r"https://storage\.googleapis\.com/antigravity-public/antigravity-hub/"
        + re.escape(latest)
        + r"-\d+/linux-arm/Antigravity\.tar\.gz"
    )
    m = pattern.search(html)
    if not m:
        raise SkipBump(f"could not find download URL for {latest} on {ANTIGRAVITY_DESKTOP_DOWNLOAD}")
    new_url = m.group(0)
    new_sha, _ = download_sha256(new_url)
    updated = rewrite_antigravity_desktop(path.read_text(encoding="utf-8"), new_url, new_sha)
    path.write_text(updated, encoding="utf-8")
    return {
        "branch": f"bump-antigravity-desktop-{latest}",
        "title": f"antigravity-desktop {latest}",
        "commit_msg": f"antigravity-desktop: update to {latest}",
        "pr_body": f"Automated version bump (antigravity-desktop {latest}) with VERSION_PINS synced.",
        "version": latest,
        "formula_path": str(path),
    }


def update_zed_desktop(path: Path, latest: str) -> dict[str, str]:
    sha = resolve_tag_sha("https://github.com/zed-industries/zed.git", f"v{latest}")
    new_url = f"https://github.com/zed-industries/zed/archive/{sha}.tar.gz"
    new_sha, _ = download_sha256(new_url)
    updated = rewrite_zed_desktop(path.read_text(encoding="utf-8"), latest, new_url, new_sha)
    path.write_text(updated, encoding="utf-8")
    return {
        "branch": f"bump-zed-desktop-{latest}",
        "title": f"zed-desktop {latest}",
        "commit_msg": f"zed-desktop: update to {latest}",
        "pr_body": f"Automated version bump (zed-desktop {latest}, commit {sha[:12]}).",
        "version": latest,
        "formula_path": str(path),
    }


def update_rscode_desktop(path: Path, latest: str) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    new_url = f"https://github.com/rokartur/rscode/archive/refs/tags/v{latest}.tar.gz"
    new_sha, _ = download_sha256(new_url)

    vscode_ver = ".".join(latest.split(".")[:3])
    vscode_url = f"https://github.com/microsoft/vscode/archive/refs/tags/{vscode_ver}.tar.gz"
    cur_vscode = re.search(r'resource "vscode" do\n\s+url "([^"]+)"', text)
    new_vscode_url: str | None = None
    new_vscode_sha: str | None = None
    if cur_vscode and cur_vscode.group(1) != vscode_url:
        new_vscode_url = vscode_url
        new_vscode_sha, _ = download_sha256(vscode_url)

    updated = rewrite_rscode_desktop(text, new_url, new_sha, new_vscode_url, new_vscode_sha)
    path.write_text(updated, encoding="utf-8")
    return {
        "branch": f"bump-rscode-desktop-{latest}",
        "title": f"rscode-desktop {latest}",
        "commit_msg": f"rscode-desktop: update to {latest}",
        "pr_body": f"Automated version bump (rscode-desktop {latest}).",
        "version": latest,
        "formula_path": str(path),
    }


def update_avalonia_openharmony(path: Path, latest: str) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    new_url = f"https://github.com/AvaloniaUI/Avalonia/archive/refs/tags/{latest}.tar.gz"
    new_sha, _ = download_sha256(new_url)

    tree = json.loads(
        http_get_text(
            f"https://api.github.com/repos/AvaloniaUI/Avalonia/git/trees/{latest}?recursive=1",
            headers=github_headers(),
        )
    )
    submodules = {e["path"]: e["sha"] for e in tree.get("tree", []) if e.get("mode") == "160000"}
    xamlx_rev = submodules.get("external/XamlX")
    dbus_rev = submodules.get("external/Avalonia.DBus")
    if not xamlx_rev or not dbus_rev:
        raise SkipBump(f"missing Avalonia submodule pins in tree {latest}")

    props = http_get_text(f"https://raw.githubusercontent.com/AvaloniaUI/Avalonia/refs/tags/{latest}/Directory.Packages.props")
    m_skia = re.search(r'<PackageVersion\s+Include="SkiaSharp\.NativeAssets\.Linux"\s+Version="([^"]+)"', props)
    m_hb = re.search(r'<PackageVersion\s+Include="HarfBuzzSharp\.NativeAssets\.Linux"\s+Version="([^"]+)"', props)
    if not m_skia or not m_hb:
        raise SkipBump(f"missing SkiaSharp/HarfBuzzSharp versions in Directory.Packages.props for {latest}")

    skia_ver, hb_ver = m_skia.group(1), m_hb.group(1)
    skia_url = f"https://api.nuget.org/v3-flatcontainer/skiasharp.nativeassets.linux/{skia_ver}/skiasharp.nativeassets.linux.{skia_ver}.nupkg"
    hb_url = f"https://api.nuget.org/v3-flatcontainer/harfbuzzsharp.nativeassets.linux/{hb_ver}/harfbuzzsharp.nativeassets.linux.{hb_ver}.nupkg"

    skia_upd = None
    if skia_url not in text:
        skia_sha, _ = download_sha256(skia_url)
        skia_upd = (skia_url, skia_sha)

    hb_upd = None
    if hb_url not in text:
        hb_sha, _ = download_sha256(hb_url)
        hb_upd = (hb_url, hb_sha)

    updated = rewrite_avalonia_openharmony(
        text,
        new_url,
        new_sha,
        xamlx_rev=xamlx_rev,
        dbus_rev=dbus_rev,
        skia_url_sha=skia_upd,
        hb_url_sha=hb_upd,
    )
    path.write_text(updated, encoding="utf-8")
    return {
        "branch": f"bump-avalonia-openharmony-{latest}",
        "title": f"avalonia-openharmony {latest}",
        "commit_msg": f"avalonia-openharmony: update to {latest}",
        "pr_body": f"Automated version bump (avalonia-openharmony {latest}) with submodules and NuGet native assets synced.",
        "version": latest,
        "formula_path": str(path),
    }


def update_ghostty(formula: str, path: Path, latest: str) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    new_url = f"https://github.com/ghostty-org/ghostty/archive/refs/tags/v{latest}.tar.gz"
    new_sha, tar_bytes = download_sha256(new_url)
    dep_urls = _extract_ghostty_zon_deps(tar_bytes)

    res_updates: dict[str, tuple[str, str]] = {}
    for m in re.finditer(r'  resource "([^"]+)" do\n    url "([^"]+)"\n    sha256 "([0-9a-f]{64})"', text):
        rname, old_rurl, old_rsha = m.group(1), m.group(2), m.group(3)
        if rname == "command-line-tools":
            continue
        new_rurl = _match_ghostty_resource_url(rname, old_rurl, dep_urls)
        if new_rurl != old_rurl:
            new_rsha, _ = download_sha256(new_rurl)
            res_updates[rname] = (new_rurl, new_rsha)

    updated = rewrite_ghostty_formula(text, new_url, new_sha, res_updates)
    path.write_text(updated, encoding="utf-8")
    return {
        "branch": f"bump-{formula}-{latest}",
        "title": f"{formula} {latest}",
        "commit_msg": f"{formula}: update to {latest}",
        "pr_body": f"Automated version bump ({formula} {latest}) with build.zig.zon resources synced.",
        "version": latest,
        "formula_path": str(path),
    }


def update_qt_ohos_sdk(path: Path, latest: str) -> dict[str, str]:
    sha = resolve_tag_sha("https://gitcode.com/ohos-qt/qt-harmonyos-src.git", f"v{latest}")
    updated = rewrite_qt_ohos_sdk(path.read_text(encoding="utf-8"), latest, sha)
    path.write_text(updated, encoding="utf-8")
    return {
        "branch": f"bump-qt-ohos-sdk-{latest}",
        "title": f"qt-ohos-sdk {latest}",
        "commit_msg": f"qt-ohos-sdk: update to {latest}",
        "pr_body": f"Automated version bump (qt-ohos-sdk {latest}, commit {sha[:12]}).",
        "version": latest,
        "formula_path": str(path),
    }


def update_warp(formula: str, path: Path, latest_sha: str) -> dict[str, str]:
    commit_info = json.loads(
        http_get_text(f"https://api.github.com/repos/warpdotdev/warp/commits/{latest_sha}", headers=github_headers())
    )
    date_str = commit_info["commit"]["committer"]["date"][:10]  # YYYY-MM-DD
    yyyy, mm, dd = date_str.split("-")
    new_version = f"0.{yyyy}.{mm}.{dd}.dev-{latest_sha[:7]}"
    new_url = f"https://github.com/warpdotdev/warp/archive/{latest_sha}.tar.gz"
    new_sha, _ = download_sha256(new_url)
    bert_url = f"https://media.githubusercontent.com/media/warpdotdev/warp/{latest_sha}/crates/input_classifier/models/onnx/bert_tiny_v3.onnx"
    bert_sha, _ = download_sha256(bert_url)

    updated = rewrite_warp(path.read_text(encoding="utf-8"), new_version, new_url, new_sha, bert_url, bert_sha)
    path.write_text(updated, encoding="utf-8")
    return {
        "branch": f"bump-{formula}-{new_version}",
        "title": f"{formula} {new_version}",
        "commit_msg": f"{formula}: update to {new_version}",
        "pr_body": f"Automated weekly commit bump ({formula} {new_version}, commit {latest_sha[:12]}).",
        "version": new_version,
        "formula_path": str(path),
    }


def update_dotnet_at_11(path: Path, latest: str) -> dict[str, str]:
    sha = resolve_tag_sha("https://github.com/dotnet/dotnet.git", f"v{latest}")
    tar_sha, _ = download_sha256(f"https://github.com/dotnet/dotnet/archive/{sha}.tar.gz")
    updated, _ = rewrite_dotnet(path.read_text(encoding="utf-8"), sha, tar_sha, new_version=latest)
    path.write_text(updated, encoding="utf-8")
    return {
        "branch": f"bump-dotnet@11-{latest}",
        "title": f"dotnet@11 {latest}",
        "commit_msg": f"dotnet@11: update to {latest}",
        "pr_body": f"Automated version bump (dotnet@11 {latest}, commit {sha[:12]}).",
        "version": latest,
        "formula_path": str(path),
    }


def update_dotnet(path: Path, latest_sha: str) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    m_ver = re.search(r'^      version "([^"]+)"', text, re.M)
    base_ver = m_ver.group(1) if m_ver else "12.0.100-alpha"
    tar_sha, _ = download_sha256(f"https://github.com/dotnet/dotnet/archive/{latest_sha}.tar.gz")
    updated, next_rev = rewrite_dotnet(text, latest_sha, tar_sha, new_version=None)
    path.write_text(updated, encoding="utf-8")
    eff_ver = f"{base_ver}_{next_rev}"
    return {
        "branch": f"bump-dotnet-{eff_ver}",
        "title": f"dotnet {eff_ver}",
        "commit_msg": f"dotnet: update to {latest_sha[:12]}",
        "pr_body": f"Automated weekly commit bump (dotnet {eff_ver}, commit {latest_sha[:12]}).",
        "version": eff_ver,
        "formula_path": str(path),
    }


def rewrite_opencv_formula(
    text: str,
    new_url: str,
    new_sha: str,
    contrib_url: str,
    contrib_sha: str,
) -> str:
    stable_re = re.compile(
        r'(^  stable do\n    url )"[^"]+"(\n    sha256 )"[0-9a-f]{64}"',
        re.M,
    )
    if stable_re.search(text):
        text = stable_re.sub(rf'\g<1>"{new_url}"\g<2>"{new_sha}"', text, count=1)
    else:
        text = _replace_top_url_sha(text, new_url, new_sha)
    text = _replace_resource_url_sha(text, "contrib", contrib_url, contrib_sha)
    return _drop_revision_stanza(text)


def parse_formula_bottle(formula_name: str, formula_text: str) -> tuple[str, str, str] | None:
    """Return (version, bottle_url, bottle_sha256) from a formula's bottle block."""
    m_url = re.search(r'^  url "([^"]+)"', formula_text, re.M)
    m_ver = re.search(r'^  version "([^"]+)"', formula_text, re.M)
    ver = m_ver.group(1) if m_ver else ""
    if not ver and m_url:
        m_num = re.search(r"(\d+(?:\.\d+)+)", m_url.group(1).rsplit("/", 1)[-1])
        if m_num:
            ver = m_num.group(1)
    m_rev = re.search(r'^  revision (\d+)', formula_text, re.M)
    rev_suffix = f"_{m_rev.group(1)}" if m_rev else ""
    m_root = re.search(r'^\s+root_url "([^"]+)"', formula_text, re.M)
    m_sha = re.search(r'^\s+sha256 .*arm64_ohos:\s*"([0-9a-f]{64})"', formula_text, re.M)
    if not (ver and m_root and m_sha):
        return None
    bottle_url = f"{m_root.group(1).rstrip('/')}/{formula_name}-{ver}{rev_suffix}.arm64_ohos.bottle.tar.gz"
    return ver, bottle_url, m_sha.group(1)


def rewrite_genoffice_desktop(
    text: str,
    new_url: str,
    new_sha: str,
    sidecar_url: str,
    sidecar_sha: str,
) -> str:
    text = _replace_top_url_sha(text, new_url, new_sha)
    text = _replace_resource_url_sha(text, "genoffice-sidecar", sidecar_url, sidecar_sha)
    return _drop_revision_stanza(text)


def extract_opencode_rune_rev(tar_bytes: bytes) -> str | None:
    """Read the pinned anomalyco/rune commit SHA from opencode's packages/desktop/Cargo.toml."""
    with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode="r:*") as tf:
        for member in tf.getmembers():
            if member.isfile() and member.name.endswith("packages/desktop/Cargo.toml"):
                f = tf.extractfile(member)
                if f is None:
                    continue
                cargo = f.read().decode("utf-8", errors="replace")
                m = re.search(
                    r'git\s*=\s*"https://github\.com/anomalyco/rune(?:\.git)?"[^\n}]*rev\s*=\s*"([0-9a-f]{7,40})"',
                    cargo,
                )
                if m:
                    return m.group(1)
    return None


def rewrite_opencode_desktop(
    text: str,
    new_url: str,
    new_sha: str,
    rune_url: str | None = None,
    rune_sha: str | None = None,
) -> str:
    text = _replace_top_url_sha(text, new_url, new_sha)
    if rune_url and rune_sha:
        text = _replace_resource_url_sha(text, "rune", rune_url, rune_sha)
    return _drop_revision_stanza(text)


def update_opencv(formula: str, path: Path, latest: str) -> dict[str, str]:
    new_url = f"https://github.com/opencv/opencv/archive/refs/tags/{latest}.tar.gz"
    contrib_url = f"https://github.com/opencv/opencv_contrib/archive/refs/tags/{latest}.tar.gz"
    new_sha, _ = download_sha256(new_url)
    contrib_sha, _ = download_sha256(contrib_url)
    updated = rewrite_opencv_formula(path.read_text(encoding="utf-8"), new_url, new_sha, contrib_url, contrib_sha)
    path.write_text(updated, encoding="utf-8")
    return {
        "branch": f"bump-{formula}-{latest}",
        "title": f"{formula} {latest}",
        "commit_msg": f"{formula}: update to {latest}",
        "pr_body": f"Automated version bump ({formula} {latest}, syncing opencv_contrib {latest}).",
        "version": latest,
        "formula_path": str(path),
    }


def update_genoffice_desktop(path: Path, latest: str) -> dict[str, str]:
    sidecar_path = formula_path_for("genoffice")
    bottle = parse_formula_bottle("genoffice", sidecar_path.read_text(encoding="utf-8"))
    if bottle is None or bottle[0] != latest:
        cur = bottle[0] if bottle else "unknown"
        raise SkipBump(f"genoffice bottle is at {cur}; waiting for {latest} before bumping genoffice-desktop")
    _, sidecar_url, sidecar_sha = bottle
    new_url = f"https://github.com/genspark-ai/genoffice/archive/refs/tags/v{latest}.tar.gz"
    new_sha, _ = download_sha256(new_url)
    updated = rewrite_genoffice_desktop(path.read_text(encoding="utf-8"), new_url, new_sha, sidecar_url, sidecar_sha)
    path.write_text(updated, encoding="utf-8")
    return {
        "branch": f"bump-genoffice-desktop-{latest}",
        "title": f"genoffice-desktop {latest}",
        "commit_msg": f"genoffice-desktop: update to {latest}",
        "pr_body": f"Automated version bump (genoffice-desktop {latest}, syncing genoffice-sidecar bottle).",
        "version": latest,
        "formula_path": str(path),
    }


def update_opencode_desktop(path: Path, latest: str) -> dict[str, str]:
    new_url = f"https://github.com/anomalyco/opencode/archive/refs/tags/v{latest}.tar.gz"
    new_sha, tar_bytes = download_sha256(new_url)
    text = path.read_text(encoding="utf-8")
    rune_url = None
    rune_sha = None
    rune_rev = extract_opencode_rune_rev(tar_bytes)
    if rune_rev:
        m_cur = re.search(r'resource "rune" do\n\s+url "https://github\.com/anomalyco/rune/archive/([0-9a-f]+)\.tar\.gz"', text)
        if not m_cur or m_cur.group(1) != rune_rev:
            rune_url = f"https://github.com/anomalyco/rune/archive/{rune_rev}.tar.gz"
            rune_sha, _ = download_sha256(rune_url)
    updated = rewrite_opencode_desktop(text, new_url, new_sha, rune_url, rune_sha)
    path.write_text(updated, encoding="utf-8")
    note = f", syncing rune {rune_rev[:12]}" if rune_url and rune_rev else ""
    return {
        "branch": f"bump-opencode-desktop-{latest}",
        "title": f"opencode-desktop {latest}",
        "commit_msg": f"opencode-desktop: update to {latest}",
        "pr_body": f"Automated version bump (opencode-desktop {latest}{note}).",
        "version": latest,
        "formula_path": str(path),
    }


def cmd_update(formula: str, latest: str) -> int:
    path = formula_path_for(formula)
    if formula == "antigravity-cli":
        meta = update_antigravity_cli(path, latest)
    elif formula == "antigravity-desktop":
        meta = update_antigravity_desktop(path, latest)
    elif formula == "zed-desktop":
        meta = update_zed_desktop(path, latest)
    elif formula == "rscode-desktop":
        meta = update_rscode_desktop(path, latest)
    elif formula == "avalonia-openharmony":
        meta = update_avalonia_openharmony(path, latest)
    elif formula in ("ghostty-desktop", "libghostty-vt"):
        meta = update_ghostty(formula, path, latest)
    elif formula == "qt-ohos-sdk":
        meta = update_qt_ohos_sdk(path, latest)
    elif formula in ("warp-desktop", "warp-tui"):
        meta = update_warp(formula, path, latest)
    elif formula == "dotnet@11":
        meta = update_dotnet_at_11(path, latest)
    elif formula == "dotnet":
        meta = update_dotnet(path, latest)
    elif formula in ("opencv", "snow-shot-opencv"):
        meta = update_opencv(formula, path, latest)
    elif formula == "genoffice-desktop":
        meta = update_genoffice_desktop(path, latest)
    elif formula == "opencode-desktop":
        meta = update_opencode_desktop(path, latest)
    else:
        raise BumpError(f"unsupported custom formula: {formula}")
    print(json.dumps(meta))
    return 0


def all_tap_formulae() -> set[str]:
    """Return all formula names under Formula/*/*.rb."""
    return {p.stem for p in Path("Formula").glob("*/*.rb")}


def parse_branch_formula(branch: str, known_formulae: set[str]) -> str | None:
    """Resolve exact formula name from a `bump-<formula>-<version>` branch."""
    if not branch.startswith("bump-"):
        return None
    rest = branch.removeprefix("bump-")
    matches = [name for name in known_formulae if rest.startswith(f"{name}-")]
    return max(matches, key=len) if matches else None


def tap_dependencies(formula: str, known_formulae: set[str]) -> list[str]:
    """Return sorted tap formula names that `formula` depends on (including embedded bottle resources)."""
    text = formula_path_for(formula).read_text(encoding="utf-8")
    deps: set[str] = set()
    for m in re.finditer(r'^\s*depends_on\s+"(?:social4hyq/core/)?([^"]+)"', text, re.M):
        dep = m.group(1)
        if dep != formula and dep in known_formulae:
            deps.add(dep)
    for m in re.finditer(
        r'https://atomgit\.com/social4hyq/homebrew-core/releases/download/([^/\s"]+?)-v\d',
        text,
    ):
        dep = m.group(1)
        if dep != formula and dep in known_formulae:
            deps.add(dep)
    return sorted(deps)


def find_blocking_deps(
    formula: str,
    candidates: set[str],
    open_branches: list[str],
    known_formulae: set[str],
) -> list[str]:
    """Return tap dependencies of `formula` that are pending in candidates or open PRs."""
    open_formulae = {
        f for branch in open_branches if (f := parse_branch_formula(branch, known_formulae)) is not None
    }
    pending = candidates | open_formulae
    return [dep for dep in tap_dependencies(formula, known_formulae) if dep in pending]


HEAVY_PATCH_THRESHOLD = 30


def patch_count_for(formula: str, patches_root: Path | None = None) -> int:
    """Return the number of .patch files maintained for `formula`."""
    patch_dir = (patches_root or Path("Patches")) / formula
    if not patch_dir.is_dir():
        return 0
    return sum(1 for _ in patch_dir.rglob("*.patch"))


def _leading_major_minor(version: str) -> tuple[int, int] | None:
    m = re.match(r"^v?(\d+)\.(\d+)(?:\.\d+)*", version.strip())
    if not m:
        return None
    return int(m.group(1)), int(m.group(2))


def is_major_or_minor_bump(current: str, latest: str) -> bool:
    """Return True when major or minor version changes (not a patch-level bump)."""
    cur_mm = _leading_major_minor(current)
    lat_mm = _leading_major_minor(latest)
    if cur_mm is None or lat_mm is None:
        return False
    return lat_mm != cur_mm


def current_version_for(formula: str) -> str:
    """Best-effort current formula version from top-level `version` or `url` stanza."""
    text = formula_path_for(formula).read_text(encoding="utf-8")
    m_ver = re.search(r'^  version "([^"]+)"', text, re.M)
    if m_ver:
        return m_ver.group(1)
    m_url = re.search(r'^  url "([^"]+)"', text, re.M)
    if m_url:
        m_num = re.search(r"(\d+(?:\.\d+)+)", m_url.group(1).rsplit("/", 1)[-1])
        if m_num:
            return m_num.group(1)
    return ""


def evaluate_bump_policy(
    formula: str,
    current: str,
    latest: str,
    *,
    threshold: int = HEAVY_PATCH_THRESHOLD,
    force: bool = False,
    patches_root: Path | None = None,
) -> dict[str, object] | None:
    """Return issue metadata when a heavy-patch formula hits a major/minor bump, else None."""
    if force:
        return None
    count = patch_count_for(formula, patches_root=patches_root)
    if count < threshold or not is_major_or_minor_bump(current, latest):
        return None
    return {
        "action": "issue",
        "patch_count": count,
        "current": current,
        "latest": latest,
    }


def cmd_check_bump_policy(
    formula: str,
    current: str,
    latest: str,
    *,
    threshold: int = HEAVY_PATCH_THRESHOLD,
    force: bool = False,
) -> int:
    resolved_current = current or current_version_for(formula)
    decision = evaluate_bump_policy(
        formula,
        resolved_current,
        latest,
        threshold=threshold,
        force=force,
    )
    if decision is not None:
        print(json.dumps(decision))
        return 3
    return 0


def cmd_check_deps(formula: str, candidates: list[str], open_branches: list[str]) -> int:
    known = all_tap_formulae()
    blocking = find_blocking_deps(formula, set(candidates), open_branches, known)
    if blocking:
        print(",".join(blocking))
        return 2
    return 0


def cmd_superseded_prs(formula: str, new_pr_number: int, open_prs_json: str) -> int:
    known = all_tap_formulae()
    prs = json.loads(open_prs_json or "[]")
    for pr in prs:
        num = int(pr["number"])
        if num == new_pr_number:
            continue
        if parse_branch_formula(pr.get("headRefName", ""), known) == formula:
            print(num)
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Custom autobump discovery and update helper.")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_disc = sub.add_parser("discover")
    p_disc.add_argument("--allowlist", required=True)
    p_disc.add_argument("--only", default="")

    p_upd = sub.add_parser("update")
    p_upd.add_argument("formula")
    p_upd.add_argument("latest")

    p_deps = sub.add_parser("check-deps")
    p_deps.add_argument("formula")
    p_deps.add_argument("--candidates", default="")
    p_deps.add_argument("--open-branches", default="")

    p_pol = sub.add_parser("check-bump-policy")
    p_pol.add_argument("formula")
    p_pol.add_argument("current")
    p_pol.add_argument("latest")
    p_pol.add_argument("--threshold", type=int, default=HEAVY_PATCH_THRESHOLD)
    p_pol.add_argument("--force", action="store_true")

    p_sup = sub.add_parser("superseded-prs")
    p_sup.add_argument("formula")
    p_sup.add_argument("new_pr_number", type=int)
    p_sup.add_argument("--open-prs-json", required=True)

    args = parser.parse_args()
    try:
        if args.cmd == "discover":
            return cmd_discover(args.allowlist.split(), args.only)
        if args.cmd == "check-deps":
            return cmd_check_deps(args.formula, args.candidates.split(), args.open_branches.split())
        if args.cmd == "check-bump-policy":
            return cmd_check_bump_policy(
                args.formula,
                args.current,
                args.latest,
                threshold=args.threshold,
                force=args.force,
            )
        if args.cmd == "superseded-prs":
            return cmd_superseded_prs(args.formula, args.new_pr_number, args.open_prs_json)
        return cmd_update(args.formula, args.latest)
    except SkipBump as exc:
        print(str(exc), file=sys.stderr)
        return 2
    except BumpError as exc:
        print(str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
