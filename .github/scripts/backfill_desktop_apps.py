#!/usr/bin/env python3
"""Backfill desktop `.app` release assets and sidecar metadata.

Normally publish.sh uploads the archive and metadata sidecar on every release.
This one-off/manual maintenance script fills in older releases:

- if the GitHub version release already has a `.app.tar.xz`, download it,
  upload it to the formula's current AtomGit bottle release, and write the
  `<formula>-<version>.app.json` sidecar on GitHub;
- otherwise download the latest `app-<formula>-run*` workflow artifact,
  repackage it under the canonical formula filename, and upload archive +
  sidecar to GitHub plus the archive to AtomGit.

Requires GH_TOKEN/GITHUB_TOKEN with contents:write and actions:read, plus
ATOMGIT_TOKEN for AtomGit uploads.
"""
import argparse
import datetime
import hashlib
import importlib.util
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("desktop_apps", HERE / "desktop_apps.py")
desktop_apps = importlib.util.module_from_spec(spec)
spec.loader.exec_module(desktop_apps)

ATOMGIT_API = "https://atomgit.com/api/v5/repos/social4hyq/homebrew-core"


def gh_headers(token, accept="application/vnd.github+json"):
    return {
        "Accept": accept,
        "Authorization": f"Bearer {token}" if token else "",
        "User-Agent": "harmonybrew-desktop-backfill",
        "X-GitHub-Api-Version": "2022-11-28",
    }


def github_json(url, token):
    request = urllib.request.Request(url, headers=gh_headers(token))
    with urllib.request.urlopen(request, timeout=60) as response:
        return json.loads(response.read())


def github_download(url, token, destination):
    request = urllib.request.Request(url, headers=gh_headers(token, "application/octet-stream"))
    with urllib.request.urlopen(request, timeout=600) as response, Path(destination).open("wb") as out:
        shutil.copyfileobj(response, out)


def atomgit_release(tag, token):
    request = urllib.request.Request(
        f"{ATOMGIT_API}/releases/tags/{tag}",
        headers={"Authorization": f"Bearer {token}", "User-Agent": "harmonybrew-desktop-backfill"},
    )
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.loads(response.read())
    except urllib.error.HTTPError as error:
        if error.code == 404:
            return None
        raise


def formula_info(root, formula):
    path = root / "Formula" / formula[:1] / f"{formula}.rb"
    text = path.read_text()
    match = re.search(
        r'root_url\s+"https://atomgit\.com/social4hyq/homebrew-core/releases/download/([^"]+)"',
        text,
    )
    if not match:
        raise SystemExit(f"{formula}: cannot find bottle root_url in {path}")
    atomgit_tag = match.group(1)
    prefix = f"{formula}-v"
    if not atomgit_tag.startswith(prefix):
        raise SystemExit(f"{formula}: unexpected bottle tag {atomgit_tag}")
    version = re.sub(r"-r\d+$", "", atomgit_tag[len(prefix):])
    spec_path = root / "Resources" / formula / "app-package.json"
    package_spec = json.loads(spec_path.read_text())
    return atomgit_tag, f"{formula}-v{version}", version, package_spec


def find_artifact(formula, token, repo):
    matches = []
    page = 1
    while True:
        data = github_json(
            f"https://api.github.com/repos/{repo}/actions/artifacts?per_page=100&page={page}",
            token,
        )
        artifacts = data.get("artifacts") or []
        for artifact in artifacts:
            if artifact.get("expired"):
                continue
            name = artifact.get("name", "")
            if name.startswith(f"app-{formula}-run"):
                matches.append(artifact)
        if len(artifacts) < 100:
            break
        page += 1
    if not matches:
        raise SystemExit(f"{formula}: no non-expired app-<formula>-run artifact found")
    matches.sort(key=lambda item: (item.get("created_at") or "", item.get("id") or 0), reverse=True)
    return matches[0]


def download_artifact(artifact, token, repo, destination):
    env = dict(os.environ, GH_TOKEN=token)
    with Path(destination).open("wb") as out:
        subprocess.run(
            ["gh", "api", f"/repos/{repo}/actions/artifacts/{artifact['id']}/zip"],
            stdout=out,
            check=True,
            env=env,
        )


def upload_github(repo, tag, files, token):
    cmd = ["gh", "release", "upload", tag, *[str(path) for path in files],
           "--clobber", "-R", repo]
    env = dict(os.environ, GH_TOKEN=token)
    subprocess.run(cmd, check=True, env=env)


def upload_atomgit(root, tag, path, filename, token):
    env = dict(os.environ, ATOMGIT_TOKEN=token)
    # reuse the hardened hedged uploader from publish.sh
    script = (
        f'source "{root}/.github/scripts/atomgit-upload.sh"\n'
        f'atomgit_upload_asset "$1" "$2" "$3"\n'
    )
    subprocess.run(
        ["bash", "-c", script, "atomgit-upload", tag, str(path), filename],
        check=True,
        env=env,
    )


def update_release_notes(repo, tag, metadata, token):
    env = dict(os.environ, GH_TOKEN=token)
    current = subprocess.run(
        ["gh", "release", "view", tag, "-R", repo, "--json", "body", "-q", ".body"],
        check=True, capture_output=True, text=True, env=env,
    ).stdout
    start = "<!-- harmonybrew-desktop-app:start -->"
    end = "<!-- harmonybrew-desktop-app:end -->"
    if start in current and end in current:
        pre = current.split(start, 1)[0].rstrip()
        post = current.split(end, 1)[1].lstrip("\n")
        rest = "\n\n".join(part for part in (pre, post) if part)
    else:
        rest = current.strip()
    block = "\n".join([
        start,
        "## 桌面应用安装包",
        "",
        f"- 应用：{metadata.get('name') or metadata.get('formula')}",
        f"- 文件：`{metadata.get('file')}`（{metadata.get('size')} 字节）",
        f"- SHA-256：`{metadata.get('sha256')}`",
        "- 安装：下载并解压 `.app.tar.xz`，双击其中的 `.app` 按系统提示完成侧载安装。",
        f"- AtomGit 下载：{metadata.get('atomgit_url') or '（未上传）'}",
        f"- GitHub 镜像：{metadata.get('github_url') or '（未上传）'}",
        end,
    ])
    subprocess.run(
        ["gh", "release", "edit", tag, "-R", repo, "--notes", (rest + "\n\n" if rest else "") + block],
        check=True, capture_output=True, text=True, env=env,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--formula", required=True)
    parser.add_argument("--repo", default=desktop_apps.REPO)
    parser.add_argument("--root", default=".")
    parser.add_argument("--dry-run", action="store_true")
    args = parser.parse_args()
    root = Path(args.root).resolve()
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""
    atomgit_token = os.environ.get("ATOMGIT_TOKEN") or ""
    if not token:
        raise SystemExit("GH_TOKEN/GITHUB_TOKEN is required")
    if not atomgit_token and not args.dry_run:
        raise SystemExit("ATOMGIT_TOKEN is required")

    atomgit_tag, mirror_tag, expected_version, package_spec = formula_info(root, args.formula)
    print(f"== {args.formula}: version={expected_version} mirror={mirror_tag} atomgit={atomgit_tag} ==")
    try:
        release = github_json(
            f"https://api.github.com/repos/{args.repo}/releases/tags/{mirror_tag}", token)
    except urllib.error.HTTPError as error:
        if error.code != 404:
            raise
        # Older releases (e.g. opencode 2.4.5) predate the version-scoped
        # GitHub mirror tag and only exist under the AtomGit -rN tag.
        release = None
        print(f"GitHub mirror release {mirror_tag} not found; will create it")
    assets = (release or {}).get("assets") or []
    existing_app = next(
        (asset for asset in assets
         if asset.get("name", "").endswith(".app.tar.xz")),
        None,
    )
    metadata_asset_name = f"{args.formula}-{expected_version}.app.json"

    out_dir = Path(tempfile.mkdtemp(prefix=f"desktop-backfill-{args.formula}-"))
    try:
        if existing_app:
            source_name = existing_app["name"]
            print(f"reusing GitHub release asset {source_name} ({existing_app.get('size')} bytes)")
            local_source = out_dir / source_name
            github_download(
                f"https://api.github.com/repos/{args.repo}/releases/assets/{existing_app['id']}",
                token, local_source,
            )
            size = local_source.stat().st_size
            digest = desktop_apps.sha256_file(local_source)
            if existing_app.get("digest") and existing_app["digest"] != f"sha256:{digest}":
                raise SystemExit(f"{args.formula}: downloaded asset digest mismatch")
            metadata = {
                "schema_version": desktop_apps.SCHEMA_VERSION,
                "formula": args.formula,
                "name": package_spec.get("id") or args.formula,
                "version": expected_version,
                "version_code": None,
                "bundle_id": package_spec.get("bundle_id"),
                "api": None,
                "file": source_name,
                "inner_file": None,
                "size": size,
                "sha256": digest,
                "published_at": asset_timestamp(existing_app),
                "atomgit_release_tag": atomgit_tag,
                "atomgit_url": desktop_apps.release_url(
                    desktop_apps.ATOMGIT_RELEASE_BASE, atomgit_tag, source_name),
                "github_release_tag": mirror_tag,
                "github_url": desktop_apps.release_url(
                    desktop_apps.GITHUB_RELEASE_BASE, mirror_tag, source_name),
                "manifest": None,
            }
            archive = local_source
            archive_name = source_name
        else:
            artifact = find_artifact(args.formula, token, args.repo)
            print(f"downloading artifact {artifact['name']} (id {artifact['id']}, created {artifact['created_at']})")
            zip_path = out_dir / "artifact.zip"
            download_artifact(artifact, token, args.repo, zip_path)
            extracted = out_dir / "artifact"
            extracted.mkdir()
            with zipfile.ZipFile(zip_path) as archive_zip:
                archive_zip.extractall(extracted)
            report_path = next(extracted.rglob("report.json"), None)
            if not report_path:
                raise SystemExit(f"{args.formula}: artifact has no report.json")
            report = json.loads(report_path.read_text())
            if report.get("version_name") != expected_version:
                raise SystemExit(
                    f"{args.formula}: artifact version {report.get('version_name')} != formula version {expected_version}")
            if report.get("bundle_id") != package_spec.get("bundle_id"):
                raise SystemExit(
                    f"{args.formula}: artifact bundle {report.get('bundle_id')} != spec {package_spec.get('bundle_id')}")
            app_files = list(report_path.parent.glob("*.app"))
            if not app_files:
                app_files = list(extracted.rglob("*.app"))
            if not app_files:
                raise SystemExit(f"{args.formula}: artifact has no .app file")
            out_stage = out_dir / "stage"
            out_stage.mkdir()
            result = subprocess.run([
                sys.executable, "-I", str(HERE / "desktop_apps.py"), "bundle",
                "--formula", args.formula,
                "--app", str(app_files[0]),
                "--report", str(report_path),
                "--spec", str(root / "Resources" / args.formula / "app-package.json"),
                "--out-dir", str(out_stage),
                "--atomgit-tag", atomgit_tag,
                "--github-tag", mirror_tag,
            ], check=True, capture_output=True, text=True)
            bundled = json.loads(result.stdout)
            archive = Path(bundled["archive"])
            metadata_path = Path(bundled["metadata"])
            metadata = json.loads(metadata_path.read_text())
            archive_name = archive.name

        metadata_path = out_dir / metadata_asset_name
        metadata_path.write_text(json.dumps(metadata, ensure_ascii=False, indent=2) + "\n")
        print(json.dumps({
            "formula": args.formula,
            "version": metadata["version"],
            "file": metadata["file"],
            "size": metadata["size"],
            "sha256": metadata["sha256"],
            "atomgit_tag": atomgit_tag,
            "github_tag": mirror_tag,
            "from_artifact": existing_app is None,
        }, ensure_ascii=False))

        if args.dry_run:
            print(f"dry-run: would upload {metadata_path.name} to {mirror_tag}")
            if existing_app is None:
                print(f"dry-run: would upload {archive.name} to {mirror_tag}")
            print(f"dry-run: would upload {archive_name} to AtomGit {atomgit_tag}")
            return

        # Older bottle releases may not have a version-scoped GitHub mirror
        # release yet; create it so the app archive and metadata have a home.
        if release is None:
            env = dict(os.environ, GH_TOKEN=token)
            subprocess.run([
                "gh", "release", "create", mirror_tag, "-R", args.repo,
                "--title", mirror_tag,
                "--notes", f"Desktop app package for {mirror_tag} (AtomGit release: {atomgit_tag}).",
            ], check=True, env=env)
            print(f"created GitHub mirror release {mirror_tag}")
        github_files = [metadata_path]
        if existing_app is None:
            github_files.insert(0, archive)
        upload_github(args.repo, mirror_tag, github_files, token)
        print(f"uploaded to GitHub release {mirror_tag}: {', '.join(p.name for p in github_files)}")

        atomgit_release_data = atomgit_release(atomgit_tag, atomgit_token)
        if atomgit_release_data is None:
            raise SystemExit(f"AtomGit release {atomgit_tag} does not exist")
        atomgit_assets = {
            asset.get("name") for asset in atomgit_release_data.get("assets") or []
        }
        if archive_name in atomgit_assets:
            print(f"AtomGit release {atomgit_tag} already has {archive_name}; skipping upload")
        else:
            upload_atomgit(root, atomgit_tag, archive, archive_name, atomgit_token)
            print(f"uploaded to AtomGit release {atomgit_tag}: {archive_name}")
            atomgit_release_data = atomgit_release(atomgit_tag, atomgit_token) or {}
            atomgit_assets = {
                asset.get("name") for asset in atomgit_release_data.get("assets") or []
            }
            if archive_name not in atomgit_assets:
                raise SystemExit(f"AtomGit upload verification failed for {atomgit_tag}/{archive_name}")
        update_release_notes(args.repo, mirror_tag, metadata, token)
        print(f"desktop app backfill complete: {args.formula} {metadata['version']}")
    finally:
        shutil.rmtree(out_dir, ignore_errors=True)


def asset_timestamp(asset):
    value = asset.get("updated_at") or asset.get("created_at") or ""
    if value and not value.endswith("Z"):
        value += "Z"
    return value or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


if __name__ == "__main__":
    main()
