#!/usr/bin/env python3
"""Reconcile desktop formula bottle versions with published .app assets.

Runs periodically to catch cases where a bottle was published to GitHub but
the .app upload in publish.sh did not complete (e.g. job cancelled mid-publish
or non-fatal upload warning). Only flags formulas past a grace period so
normal in-flight builds are never raced.

Usage:
  python3 -I .github/scripts/desktop_app_guard.py --repo owner/repo \
      --grace-minutes 30 [--dry-run]

Requires Python 3 stdlib. Uses GITHUB_TOKEN (or GH_TOKEN) for GitHub REST API.
"""
import argparse
import concurrent.futures
import datetime as dt
import json
import os
import pathlib
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ISSUE_LABEL = "app-package-missing"
ISSUE_TITLE_PREFIX = "Missing desktop .app package: "

PURE_MISSING = "missing"


def mirror_tag_from_bottle_tag(bottle_tag):
    m = re.match(r"^(.+-v.+)-r[0-9]+$", bottle_tag or "")
    return m.group(1) if m else None


def bottle_tag_from_formula(text):
    m = re.search(r'root_url "https://atomgit\.com/[^"]+/releases/download/([^"]+)"', text)
    if m:
        return m.group(1)
    m = re.search(r'releases/download/([^"\s]+)', text)
    return m.group(1) if m else None


def app_assets_complete(asset_names):
    names = asset_names or []
    has_meta = any(n.endswith(".app.json") for n in names)
    has_archive = any(n.endswith(".app") or n.endswith("-app.tar.xz") for n in names)
    return has_meta and has_archive


def parse_iso_ts(value):
    return dt.datetime.strptime(value[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=dt.timezone.utc)


def classify_release(release, now, grace_minutes):
    """Return (status, age_minutes_or_none): healthy | grace | missing | no_release."""
    if not release:
        return "no_release", None
    assets = [a.get("name", "") for a in (release.get("assets") or [])]
    if app_assets_complete(assets):
        return "healthy", None
    pub = release.get("published_at") or release.get("created_at")
    if not pub:
        return "grace", None
    age_min = max(0.0, (now - parse_iso_ts(pub)).total_seconds() / 60.0)
    if age_min < grace_minutes:
        return "grace", age_min
    return PURE_MISSING, age_min


def plan_action(status, has_open_issue, has_artifact, backfill_busy):
    """Pure decision for one formula given its classification and context."""
    if status == "healthy":
        return "close_issue" if has_open_issue else "none"
    if status != PURE_MISSING:
        return "none"
    if has_open_issue:
        # A human is already tracking this missing package (or a previous
        # auto-backfill could not resolve it); do not loop dispatches every 30m.
        return "skip_open_issue"
    if backfill_busy:
        return "skip_backfill_running"
    if has_artifact:
        return "dispatch_backfill"
    return "open_issue"


class GitHub:
    def __init__(self, repo, token):
        self.repo = repo
        self.token = token

    def request(self, method, path, body=None, allow_404=False):
        url = f"https://api.github.com/{path.lstrip('/')}"
        data = json.dumps(body).encode() if body is not None else None
        headers = {
            "Accept": "application/vnd.github+json",
            "User-Agent": "desktop-app-guard",
            "X-GitHub-Api-Version": "2022-11-28",
        }
        if self.token:
            headers["Authorization"] = f"Bearer {self.token}"
        last_err = None
        for attempt in range(4):
            try:
                req = urllib.request.Request(url, data=data, method=method, headers=headers)
                with urllib.request.urlopen(req, timeout=30) as resp:
                    raw = resp.read()
                    return json.loads(raw) if raw.strip() else {}
            except urllib.error.HTTPError as exc:
                if exc.code == 404 and allow_404:
                    return None
                if exc.code in (403, 429) or exc.code >= 500:
                    last_err = exc
                    time.sleep(2 * (attempt + 1))
                    continue
                raise RuntimeError(f"GitHub {method} {path} failed: HTTP {exc.code} {exc.read()[:300]!r}") from exc
            except (urllib.error.URLError, OSError) as exc:
                last_err = exc
                time.sleep(2 * (attempt + 1))
        raise RuntimeError(f"GitHub {method} {path} failed after retries: {last_err}")


def artifact_names_for(gh):
    names = []
    for page in range(1, 8):
        data = gh.request("GET", f"repos/{gh.repo}/actions/artifacts?per_page=100&page={page}") or {}
        items = data.get("artifacts") or []
        names.extend(a.get("name", "") for a in items if not a.get("expired"))
        if len(items) < 100:
            break
    return names


def ensure_label(gh):
    existing = gh.request("GET", f"repos/{gh.repo}/labels/{ISSUE_LABEL}", allow_404=True)
    if existing is None:
        gh.request("POST", f"repos/{gh.repo}/labels", body={
            "name": ISSUE_LABEL, "color": "d93f0b",
            "description": "Published bottle is missing its desktop .app package/sidecar",
        })


def open_guard_issues(gh):
    items = gh.request("GET", f"repos/{gh.repo}/issues?state=open&labels={ISSUE_LABEL}&per_page=100") or []
    result = {}
    for it in items:
        if "pull_request" in it:
            continue
        title = it.get("title", "")
        if title.startswith(ISSUE_TITLE_PREFIX):
            rest = title[len(ISSUE_TITLE_PREFIX):]
            formula = rest.split(" ", 1)[0]
            result[formula] = it
    return result


def append_step_summary(lines):
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a", encoding="utf-8") as f:
            f.write("\n".join(lines) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", default="social4hyq/homebrew-core")
    parser.add_argument("--grace-minutes", type=int, default=30)
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()

    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""
    gh = GitHub(args.repo, token)
    now = dt.datetime.now(dt.timezone.utc)

    root = pathlib.Path(".").resolve()
    formula_files = sorted(root.glob("Formula/*/*-desktop.rb"))

    def inspect(path):
        text = path.read_text(encoding="utf-8")
        btag = bottle_tag_from_formula(text)
        mtag = mirror_tag_from_bottle_tag(btag or "")
        if not mtag:
            return path.stem, (None, "untracked", None, [])
        rel = gh.request("GET", f"repos/{gh.repo}/releases/tags/{mtag}", allow_404=True)
        status, age = classify_release(rel, now, args.grace_minutes)
        assets = [a.get("name", "") for a in ((rel or {}).get("assets") or [])]
        return path.stem, (mtag, status, age, assets)

    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
        results = dict(ex.map(inspect, formula_files))

    running_ids = []
    for status_q in ("in_progress", "queued"):
        data = gh.request("GET", f"repos/{gh.repo}/actions/workflows/desktop-app-backfill.yml/runs?status={status_q}&per_page=10") or {}
        running_ids.extend(r.get("id") for r in (data.get("workflow_runs") or []))
    backfill_busy = bool(running_ids)

    needs_artifact_check = any(
        st == PURE_MISSING
        for (_, st, _, _) in results.values()
    )
    all_artifact_names = artifact_names_for(gh) if needs_artifact_check else []

    issues = open_guard_issues(gh)
    summary = [
        f"### desktop-app-backfill-guard (grace {args.grace_minutes}m, dry_run={args.dry_run})",
    ]

    if not args.dry_run:
        ensure_label(gh)

    for name, (mtag, status, age, assets) in sorted(results.items()):
        if name in {"orca-desktop", "rscode-desktop"} and status != "healthy":
            summary.append(f"- {name} ({mtag}): {status}; awaiting device-approved candidate promotion")
            continue
        has_issue = name in issues
        has_art = any(n.startswith(f"app-{name}-run") for n in all_artifact_names) if status == PURE_MISSING else False
        action = plan_action(status, has_issue, has_art, backfill_busy)
        detail = f"{status} age={age:.1f}m" if age is not None else status
        summary.append(f"- {name} ({mtag}): {detail} -> {action}")

        if args.dry_run or action == "none":
            continue
        if action == "close_issue":
            issue = issues[name]
            gh.request("POST", f"repos/{gh.repo}/issues/{issue['number']}/comments", body={
                "body": f"`{name}` ({mtag}) now has its `.app` archive and sidecar on the release; closing automatically."
            })
            gh.request("PATCH", f"repos/{gh.repo}/issues/{issue['number']}", body={"state": "closed"})
        elif action == "dispatch_backfill":
            gh.request("POST", f"repos/{gh.repo}/actions/workflows/desktop-app-backfill.yml/dispatches", body={
                "ref": "main", "inputs": {"formula": name}
            })
        elif action == "open_issue":
            body = (
                f"`{name}` bottle mirror release `{mtag}` was published over {args.grace_minutes:.0f} minutes ago, "
                f"but still has no `.app` archive + `.app.json` sidecar assets, and no non-expired "
                f"`app-{name}-run*` build artifact was found for automatic backfill.\n\n"
                f"This usually means source build never produced a desktop package (or artifacts expired). "
                f"Rebuild and publish the `.app` via CI / `desktop-app-backfill.yml`, then close this issue."
            )
            if has_issue:
                issue = issues[name]
                if issue.get("title") != f"{ISSUE_TITLE_PREFIX}{name} {mtag}":
                    gh.request("PATCH", f"repos/{gh.repo}/issues/{issue['number']}", body={
                        "title": f"{ISSUE_TITLE_PREFIX}{name} {mtag}", "body": body
                    })
            else:
                gh.request("POST", f"repos/{gh.repo}/issues", body={
                    "title": f"{ISSUE_TITLE_PREFIX}{name} {mtag}", "body": body, "labels": [ISSUE_LABEL]
                })

    for line in summary:
        print(line)
    append_step_summary(summary)


if __name__ == "__main__":
    main()
