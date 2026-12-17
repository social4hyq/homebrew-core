#!/usr/bin/env python3
"""Publish helpers for desktop `.app` release assets and the download page.

The `bundle` command takes a signed `.app` produced by pack_app.py, gives it a
stable formula-based name (`<formula>-<version>.app`), writes a small
`<formula>-<version>.app.json` sidecar with hashes and download URLs, and
records the bundle metadata needed by the download index. The `.app` is the
installer-ready archive itself, so users download and double-click it directly
without an extra archive extraction step.

The `index` command reads those sidecars from GitHub Releases and renders the
static desktop download page (plus index.json and SHA256SUMS).
"""
import argparse
import datetime
import hashlib
import html
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

SCHEMA_VERSION = 1
REPO = "social4hyq/homebrew-core"
ATOMGIT_RELEASE_BASE = "https://atomgit.com/social4hyq/homebrew-core/releases/download"
GITHUB_RELEASE_BASE = f"https://github.com/{REPO}/releases/download"


def sha256_file(path):
    with Path(path).open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def canonical_names(formula, version):
    return (
        f"{formula}-{version}.app",
        f"{formula}-{version}.app",
        f"{formula}-{version}.app.json",
    )


def github_archive_name(formula, version):
    return f"{formula}-{version}-app.tar.xz"


def release_url(base, tag, filename):
    return "/".join([
        base.rstrip("/"),
        urllib.parse.quote(tag, safe=""),
        urllib.parse.quote(filename, safe=""),
    ])


def read_report(path):
    return json.loads(Path(path).read_text())


def read_spec(path):
    if not path or not Path(path).is_file():
        return {}
    return json.loads(Path(path).read_text())


def cmd_bundle(args):
    app_path = Path(args.app)
    if not app_path.is_file():
        raise SystemExit(f"missing .app: {app_path}")
    report = read_report(args.report) if args.report else {}
    spec = read_spec(args.spec)
    version = args.version or report.get("version_name")
    bundle_id = args.bundle_id or report.get("bundle_id") or spec.get("bundle_id")
    version_code = args.version_code
    if version_code is None:
        version_code = report.get("version_code")
    if not version or not bundle_id or version_code is None:
        raise SystemExit("bundle needs version, bundle id and version code (via --report or flags)")
    name = args.name or spec.get("id") or args.formula
    inner_name, archive_name, metadata_name = canonical_names(args.formula, version)
    github_file = args.github_file or archive_name
    api = args.api
    if api is None:
        manifest = report.get("manifest") or {}
        apps = manifest.get("apps") or []
        if apps:
            api = apps[0].get("minAPIVersion")

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    archive_path = out_dir / archive_name
    metadata_path = out_dir / metadata_name
    archive_path.unlink(missing_ok=True)
    metadata_path.unlink(missing_ok=True)

    # Publish the signed `.app` container directly under the stable formula
    # slug: it is already a ZIP container and the HarmonyOS installer expects
    # the `.app` extension, so an extra .tar.xz layer only adds an extraction
    # step and confuses users. Bytes of the signed app are untouched.
    shutil.copy2(app_path, archive_path)

    size = archive_path.stat().st_size
    digest = sha256_file(archive_path)
    published_at = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    metadata = {
        "schema_version": SCHEMA_VERSION,
        "formula": args.formula,
        "name": name,
        "version": version,
        "version_code": int(version_code),
        "bundle_id": bundle_id,
        "api": api,
        "file": archive_name,
        "inner_file": inner_name,
        "size": size,
        "sha256": digest,
        "published_at": published_at,
        "atomgit_release_tag": args.atomgit_tag or None,
        "atomgit_url": (
            args.atomgit_url
            or (release_url(ATOMGIT_RELEASE_BASE, args.atomgit_tag, archive_name)
                if args.atomgit_tag else None)
        ),
        "github_release_tag": args.github_tag or None,
        "github_file": github_file,
        "github_url": (
            args.github_url
            or (release_url(GITHUB_RELEASE_BASE, args.github_tag, github_file)
                if args.github_tag else None)
        ),
        "manifest": report.get("manifest"),
    }
    metadata_path.write_text(json.dumps(metadata, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps({
        "formula": args.formula,
        "archive": str(archive_path),
        "metadata": str(metadata_path),
        "size": size,
        "sha256": digest,
    }, ensure_ascii=False))


def discover_formulas(root):
    root = Path(root)
    formulas = {}
    for path in sorted(root.glob("Formula/*/*-desktop.rb")):
        name = path.stem
        text = path.read_text(errors="replace")
        match = re.search(r'^\s*desc\s+"((?:[^"\\]|\\.)*)"', text, re.MULTILINE)
        desc = match.group(1).replace('\\"', '"') if match else ""
        spec_path = root / "Resources" / name / "app-package.json"
        spec = read_spec(spec_path)
        formulas[name] = {
            "formula": name,
            "name": spec.get("id") or name,
            "bundle_id": spec.get("bundle_id"),
            "description": desc,
            "has_spec": bool(spec),
        }
    return formulas


def build_catalog(metadata_docs, formulas):
    """Pick the newest metadata document per formula and produce a catalog."""
    latest = {}
    for doc in metadata_docs:
        formula = doc.get("formula")
        if formula not in formulas or doc.get("schema_version") != SCHEMA_VERSION:
            continue
        prev = latest.get(formula)
        key = (doc.get("published_at") or "", doc.get("version") or "")
        prev_key = ((prev or {}).get("published_at") or "", (prev or {}).get("version") or "")
        if prev is None or key >= prev_key:
            latest[formula] = doc
    apps = []
    for formula, info in sorted(formulas.items(), key=lambda item: (item[1]["name"] or "").lower()):
        doc = latest.get(formula)
        if doc:
            apps.append({
                "available": True,
                "formula": formula,
                "name": info.get("name") or doc.get("name") or formula,
                "description": info.get("description") or "",
                "version": doc.get("version"),
                "version_code": doc.get("version_code"),
                "bundle_id": doc.get("bundle_id") or info.get("bundle_id"),
                "api": doc.get("api"),
                "file": doc.get("file"),
                "inner_file": doc.get("inner_file"),
                "github_file": doc.get("github_file") or doc.get("file"),
                "size": doc.get("size"),
                "sha256": doc.get("sha256"),
                "published_at": doc.get("published_at"),
                "atomgit_url": doc.get("atomgit_url"),
                "github_url": doc.get("github_url"),
                "atomgit_release_tag": doc.get("atomgit_release_tag"),
                "github_release_tag": doc.get("github_release_tag"),
            })
        else:
            apps.append({
                "available": False,
                "formula": formula,
                "name": info.get("name") or formula,
                "description": info.get("description") or "",
                "has_spec": info.get("has_spec", False),
            })
    apps.sort(key=lambda app: (not app["available"], (app.get("name") or "").lower(), app["formula"]))
    return {
        "schema_version": SCHEMA_VERSION,
        "generated_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "apps": apps,
    }


def _api_get(url, token, accept="application/vnd.github+json"):
    request = urllib.request.Request(url, headers={
        "Accept": accept,
        "Authorization": f"Bearer {token}" if token else "",
        "User-Agent": "harmonybrew-desktop-downloads",
        "X-GitHub-Api-Version": "2022-11-28",
    })
    with urllib.request.urlopen(request, timeout=60) as response:
        return response.read()


def fetch_metadata_docs(repo, token):
    docs = []
    page = 1
    while True:
        url = f"https://api.github.com/repos/{repo}/releases?per_page=100&page={page}"
        releases = json.loads(_api_get(url, token))
        if not releases:
            break
        for release in releases:
            for asset in release.get("assets") or []:
                asset_name = asset.get("name", "")
                if not asset_name.endswith(".app.json"):
                    continue
                payload = _api_get(
                    f"https://api.github.com/repos/{repo}/releases/assets/{asset['id']}",
                    token,
                    accept="application/octet-stream",
                )
                try:
                    doc = json.loads(payload)
                except ValueError:
                    print(f"::warning::ignoring invalid metadata asset {asset_name}", file=sys.stderr)
                    continue
                # Prefer URLs from the actual release the sidecar was found on;
                # older sidecars may lack them or point at a rewritten tag.
                file_name = doc.get("github_file") or doc.get("file")
                if file_name and release.get("tag_name"):
                    doc["github_release_tag"] = release["tag_name"]
                    doc["github_file"] = file_name
                    doc["github_url"] = release_url(GITHUB_RELEASE_BASE, release["tag_name"], file_name)
                docs.append(doc)
        if len(releases) < 100:
            break
        page += 1
    return docs


def format_size(size):
    if size is None:
        return "—"
    value = float(size)
    for unit in ("B", "KB", "MB", "GB"):
        if value < 1024 or unit == "GB":
            if unit == "B":
                return f"{int(value)} {unit}"
            return f"{value:.1f} {unit}"
        value /= 1024
    return f"{size} B"


def render_html(catalog):
    esc = html.escape
    available = [app for app in catalog["apps"] if app["available"]]
    unavailable = [app for app in catalog["apps"] if not app["available"]]
    cards = []
    for app in available:
        buttons = []
        if app.get("atomgit_url"):
            buttons.append(
                f'<a class="btn primary" href="{esc(app["atomgit_url"], quote=True)}">AtomGit 下载</a>'
            )
        if app.get("github_url"):
            github_label = "GitHub 镜像（压缩包）" if app.get("github_file") and app.get("github_file") != app.get("file") else "GitHub 镜像"
            buttons.append(
                f'<a class="btn" href="{esc(app["github_url"], quote=True)}">{github_label}</a>'
            )
        buttons_html = "".join(buttons) or '<span class="muted">暂无下载链接</span>'
        github_file_row = ""
        if app.get("github_file") and app.get("github_file") != app.get("file"):
            github_file_row = (
                f'<div><dt>GitHub</dt><dd class="mono">{esc(app["github_file"])}</dd></div>'
            )
        cards.append(f"""
      <article class="card">
        <div class="card-head">
          <h3>{esc(app["name"])}</h3>
          <span class="version">v{esc(str(app["version"]))}</span>
        </div>
        <p class="formula">{esc(app["formula"])}</p>
        <p class="desc">{esc(app.get("description") or "")}</p>
        <dl class="meta">
          <div><dt>文件</dt><dd class="mono">{esc(app.get("file") or "")}</dd></div>
          {github_file_row}
          <div><dt>大小</dt><dd>{esc(format_size(app.get("size")))}</dd></div>
          <div><dt>发布</dt><dd>{esc((app.get("published_at") or "")[:10])}</dd></div>
        </dl>
        <details>
          <summary>SHA-256 与校验</summary>
          <div class="hash-row">
            <code class="hash">{esc(app.get("sha256") or "")}</code>
            <button class="copy" data-hash="{esc(app.get("sha256") or "")}">复制</button>
          </div>
        </details>
        <div class="actions">{buttons_html}</div>
      </article>""")
    unavailable_rows = "".join(
        f'<tr><td>{esc(app["name"])}</td><td class="mono">{esc(app["formula"])}</td>'
        f'<td>{"暂未发布（构建配置待补齐）" if app.get("has_spec") else "暂未发布（尚未接入打包）"}</td></tr>'
        for app in unavailable
    )
    unavailable_html = ""
    if unavailable_rows:
        unavailable_html = f"""
    <section class="unavailable">
      <h2>暂不可下载</h2>
      <table>
        <thead><tr><th>应用</th><th>Formula</th><th>状态</th></tr></thead>
        <tbody>{unavailable_rows}</tbody>
      </table>
    </section>"""
    return f"""<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>Harmonybrew 桌面应用下载</title>
  <style>
    :root {{
      color-scheme: light dark;
      --bg: #f6f7fb; --card: #ffffff; --text: #1b1f27; --muted: #667085;
      --line: #e4e7ec; --primary: #0a59f7; --primary-ink: #ffffff; --code: #f2f4f7;
    }}
    @media (prefers-color-scheme: dark) {{
      :root {{
        --bg: #0f1115; --card: #181b22; --text: #e8eaf0; --muted: #98a2b3;
        --line: #2a2f3a; --primary: #4c8dff; --primary-ink: #0b1020; --code: #11151d;
      }}
    }}
    * {{ box-sizing: border-box; }}
    body {{
      margin: 0; background: var(--bg); color: var(--text);
      font-family: -apple-system, BlinkMacSystemFont, "HarmonyOS Sans SC", "Noto Sans SC", "Segoe UI", sans-serif;
      line-height: 1.55;
    }}
    main {{ max-width: 1120px; margin: 0 auto; padding: 32px 20px 56px; }}
    header h1 {{ margin: 0 0 8px; font-size: 30px; }}
    header p {{ margin: 0; color: var(--muted); }}
    .notice {{
      margin: 20px 0 26px; padding: 14px 16px; background: var(--card);
      border: 1px solid var(--line); border-radius: 12px; color: var(--muted);
      font-size: 14px;
    }}
    .notice strong {{ color: var(--text); }}
    .grid {{ display: grid; gap: 16px; grid-template-columns: repeat(auto-fill, minmax(320px, 1fr)); }}
    .card {{
      background: var(--card); border: 1px solid var(--line); border-radius: 14px;
      padding: 18px; display: flex; flex-direction: column; gap: 10px;
    }}
    .card-head {{ display: flex; align-items: baseline; justify-content: space-between; gap: 10px; }}
    .card h3 {{ margin: 0; font-size: 19px; }}
    .version {{ color: var(--muted); font-size: 13px; white-space: nowrap; }}
    .formula, .desc, .muted {{ margin: 0; color: var(--muted); font-size: 13px; }}
    .formula, .mono {{ font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }}
    .meta {{ margin: 4px 0 0; display: grid; gap: 4px; font-size: 13px; }}
    .meta div {{ display: flex; gap: 8px; }}
    .meta dt {{ color: var(--muted); min-width: 36px; }}
    .meta dd {{ margin: 0; word-break: break-all; }}
    details {{ font-size: 13px; }}
    summary {{ cursor: pointer; color: var(--primary); }}
    .hash-row {{ display: flex; gap: 8px; align-items: center; margin-top: 8px; }}
    .hash {{ flex: 1; overflow-wrap: anywhere; background: var(--code); padding: 6px 8px; border-radius: 6px; font-size: 12px; }}
    .copy {{
      border: 1px solid var(--line); background: var(--card); color: var(--text);
      border-radius: 6px; padding: 5px 9px; cursor: pointer;
    }}
    .actions {{ display: flex; gap: 10px; flex-wrap: wrap; margin-top: auto; padding-top: 6px; }}
    .btn {{
      display: inline-flex; align-items: center; justify-content: center;
      padding: 8px 13px; border-radius: 9px; text-decoration: none; font-size: 14px;
      border: 1px solid var(--line); color: var(--text); background: var(--card);
    }}
    .btn.primary {{ background: var(--primary); color: var(--primary-ink); border-color: var(--primary); }}
    .unavailable {{ margin-top: 36px; }}
    .unavailable h2 {{ font-size: 20px; }}
    table {{ width: 100%; border-collapse: collapse; background: var(--card); border: 1px solid var(--line); border-radius: 12px; overflow: hidden; }}
    th, td {{ text-align: left; padding: 10px 12px; border-bottom: 1px solid var(--line); font-size: 14px; }}
    tr:last-child td {{ border-bottom: 0; }}
    footer {{ margin-top: 32px; color: var(--muted); font-size: 13px; }}
    footer a {{ color: var(--primary); }}
  </style>
</head>
<body>
<main>
  <header>
    <h1>Harmonybrew 桌面应用下载</h1>
    <p>由 GitHub Releases 自动生成的桌面应用 <code>.app</code> 侧载安装包列表。</p>
  </header>
  <div class="notice">
    <strong>安装步骤：</strong>优先点击 AtomGit 下载 <code>.app</code> 文件 → 直接双击 → 按系统提示完成侧载安装（若提示来源限制，请先在「设置 → 隐私和安全 → 高级」打开「允许非应用市场的应用」）。
    GitHub 镜像为 <code>.tar.xz</code> 压缩包（GitHub release 不允许直接上传 <code>.app</code> 扩展名），解压后双击其中的 <code>.app</code> 即可。下载后可用页面中的 SHA-256 校验文件完整性。
  </div>
  <section class="grid">{''.join(cards)}</section>
  {unavailable_html}
  <footer>
    生成时间：{esc(catalog["generated_at"])} ·
    <a href="index.json">index.json</a> ·
    <a href="SHA256SUMS">SHA256SUMS</a> ·
    仓库：<a href="https://github.com/{REPO}">GitHub</a> / <a href="https://atomgit.com/{REPO}">AtomGit</a>
  </footer>
</main>
<script>
  document.querySelectorAll('.copy').forEach(button => {{
    button.addEventListener('click', async () => {{
      const value = button.dataset.hash || '';
      try {{
        await navigator.clipboard.writeText(value);
        const old = button.textContent;
        button.textContent = '已复制';
        setTimeout(() => {{ button.textContent = old; }}, 1200);
      }} catch (_) {{}}
    }});
  }});
</script>
</body>
</html>
"""


def cmd_index(args):
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""
    formulas = discover_formulas(args.root)
    docs = fetch_metadata_docs(args.repo, token)
    catalog = build_catalog(docs, formulas)
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "index.json").write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n")
    (out_dir / "index.html").write_text(render_html(catalog), encoding="utf-8")
    checksums = [
        f"{app['sha256']}  {app['file']}"
        for app in catalog["apps"]
        if app["available"] and app.get("sha256") and app.get("file")
    ]
    (out_dir / "SHA256SUMS").write_text("\n".join(checksums) + ("\n" if checksums else ""))
    print(f"wrote {out_dir}/index.html ({sum(1 for a in catalog['apps'] if a['available'])} available, "
          f"{sum(1 for a in catalog['apps'] if not a['available'])} unavailable)")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)

    bundle = sub.add_parser("bundle", help="package a signed .app and write its metadata sidecar")
    bundle.add_argument("--formula", required=True)
    bundle.add_argument("--app", required=True)
    bundle.add_argument("--out-dir", required=True)
    bundle.add_argument("--report")
    bundle.add_argument("--spec")
    bundle.add_argument("--name")
    bundle.add_argument("--version")
    bundle.add_argument("--bundle-id")
    bundle.add_argument("--version-code", type=int)
    bundle.add_argument("--api", type=int)
    bundle.add_argument("--atomgit-tag", default="")
    bundle.add_argument("--atomgit-url")
    bundle.add_argument("--github-tag", default="")
    bundle.add_argument("--github-url")
    bundle.add_argument("--github-file")
    bundle.set_defaults(func=cmd_bundle)

    index = sub.add_parser("index", help="render the desktop download page from release metadata")
    index.add_argument("--repo", default=REPO)
    index.add_argument("--root", default=".")
    index.add_argument("--out-dir", required=True)
    index.set_defaults(func=cmd_index)

    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
