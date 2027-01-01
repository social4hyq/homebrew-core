#!/usr/bin/env python3
"""Publish helpers for desktop `.app` release assets and the download page.

The `bundle` command takes a signed `.app` produced by pack_app.py, gives it a
stable formula-based name (`<formula>-<version>.app`), writes a small
`<formula>-<version>.app.json` sidecar with hashes and download URLs, and
records the bundle metadata needed by the download index. The `.app` is the
installer-ready archive itself, so users download and double-click it directly
without an extra archive extraction step.

The `index` command reads those sidecars from GitHub Releases plus the curated
metadata in docs/desktop-apps/desktop-apps.json and renders the static desktop
download page (index + per-app detail pages + index.json + SHA256SUMS).
"""
import argparse
import datetime
import hashlib
import html
import json
import os
import re
import shutil
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

SCHEMA_VERSION = 1
REPO = "social4hyq/homebrew-core"
ATOMGIT_RELEASE_BASE = "https://atomgit.com/social4hyq/homebrew-core/releases/download"
GITHUB_RELEASE_BASE = f"https://github.com/{REPO}/releases/download"
CONTENT_DIR = "docs/desktop-apps"
MIN_OS_VERSION = "7.0.0.136SP7"
MIN_APP_GALLERY_VERSION = "7.10.1.300"
CLOUDFLARE_BEACON_TOKEN = "745af2d2fe534ddc94ca5387f5d1420d"
DOWNLOAD_COUNTER_BASE_URL = os.environ.get(
    "DOWNLOAD_COUNTER_BASE_URL", "https://harmonybrew-dl.pages.dev"
)
CATEGORY_ORDER = [
    ("self", "自有应用", "Harmonybrew 维护的应用。"),
    ("oss", "开源项目社区移植（非官方构建）", "基于对应上游项目由社区适配和构建，非上游官方发布；请遵守对应许可证与品牌政策。"),
    ("compat", "非官方兼容层（不含原厂安装包）", "仅提供运行兼容外壳，不包含原厂专有安装包；用户需自行从官方渠道获取并导入合法组件。"),
    ("pending", "暂未提供安装包", "仅作资料收录与官方链接，当前不提供可侧载 .app 安装包。"),
]
CATEGORY_SHORT_LABELS = {
    "self": "自有应用",
    "oss": "社区移植",
    "compat": "兼容层",
    "pending": "待收录",
}
SORT_KEYS = ("default", "recent", "popular", "release")


def _analytics_html():
    if not CLOUDFLARE_BEACON_TOKEN:
        return ""
    beacon = html.escape(json.dumps({"token": CLOUDFLARE_BEACON_TOKEN}), quote=True)
    return (
        "<!-- Cloudflare Web Analytics -->"
        "<script type='module' src='https://static.cloudflareinsights.com/beacon.min.js' "
        f"data-cf-beacon='{beacon}'></script><!-- End Cloudflare Web Analytics -->"
    )


def _analytics_footer_note():
    if not CLOUDFLARE_BEACON_TOKEN:
        return ""
    return (
        '<p><strong>访问统计：</strong>本站使用 Cloudflare Web Analytics '
        '进行无 Cookie 匿名访问统计，用于了解页面访问量与来源。</p>\n    '
    )


DOWNLOAD_TRACK_JS = """
  (function () {
    var base = __COUNTER_BASE__;
    var lastRefresh = 0;
    var loadedOnce = false;
    function fmt(n) {
      return Math.max(0, Math.trunc(Number(n) || 0)).toLocaleString('en-US');
    }
    function bumpLocal(app) {
      var sel = '[data-dl-count-for="' + app + '"] strong, [data-dl-detail-count="' + app + '"] strong';
      Array.prototype.forEach.call(document.querySelectorAll(sel), function (el) {
        el.textContent = fmt(parseInt((el.textContent || '0').replace(/,/g, ''), 10) + 1);
      });
    }
    function refreshCounts(force) {
      var now = Date.now();
      if (!force && now - lastRefresh < 60000) return;
      lastRefresh = now;
      fetch(base + '/stats.json', {cache: 'no-store', credentials: 'omit', mode: 'cors'})
        .then(function (r) { return r.ok ? r.json() : null; })
        .then(function (data) {
          if (!data || !data.apps) return;
          var apps = data.apps;
          Array.prototype.forEach.call(document.querySelectorAll('[data-dl-count-for]'), function (el) {
            var s = apps[el.getAttribute('data-dl-count-for')] || {total: 0, atomgit: 0, github: 0};
            var strong = el.querySelector('strong');
            if (strong) strong.textContent = fmt(s.total);
          });
          Array.prototype.forEach.call(document.querySelectorAll('[data-dl-detail-count]'), function (el) {
            var s = apps[el.getAttribute('data-dl-detail-count')] || {total: 0, atomgit: 0, github: 0};
            el.textContent = '';
            var strong = document.createElement('strong');
            strong.textContent = fmt(s.total);
            el.appendChild(strong);
            el.appendChild(document.createTextNode(' 次（AtomGit ' + fmt(s.atomgit) + ' · GitHub 镜像 ' + fmt(s.github) + '）'));
          });
          var wasInitial = !loadedOnce;
          loadedOnce = true;
          window.dispatchEvent(new CustomEvent('hmapp:stats', { detail: { initial: wasInitial } }));
        })
        .catch(function () {});
    }
    document.addEventListener('click', function (e) {
      var a = e.target && e.target.closest ? e.target.closest('a[data-dl-app]') : null;
      if (!a) return;
      var app = a.getAttribute('data-dl-app') || '';
      var body = JSON.stringify({
        app: app,
        v: a.getAttribute('data-dl-v') || '',
        src: a.getAttribute('data-dl-src') || ''
      });
      try {
        if (navigator.sendBeacon) {
          navigator.sendBeacon(base + '/hit', body);
        } else if (window.fetch) {
          fetch(base + '/hit', {
            method: 'POST', body: body,
            headers: {'Content-Type': 'text/plain;charset=UTF-8'},
            keepalive: true, credentials: 'omit'
          }).catch(function () {});
        }
        bumpLocal(app);
        setTimeout(function () { refreshCounts(true); }, 5000);
      } catch (_) {}
    });
    refreshCounts(true);
    document.addEventListener('visibilitychange', function () {
      if (document.visibilityState === 'visible') refreshCounts(false);
    });
  })();
"""


def _download_attrs(app, src):
    if not DOWNLOAD_COUNTER_BASE_URL or not app.get("version"):
        return ""
    esc = html.escape
    return (
        f' data-dl-app="{esc(app["formula"], quote=True)}"'
        f' data-dl-v="{esc(str(app["version"]), quote=True)}"'
        f' data-dl-src="{esc(src, quote=True)}"'
    )


def _download_track_html():
    if not DOWNLOAD_COUNTER_BASE_URL:
        return ""
    js = DOWNLOAD_TRACK_JS.replace("__COUNTER_BASE__", json.dumps(DOWNLOAD_COUNTER_BASE_URL))
    return f"<script>{js}</script>"


def _download_faq_html():
    if not DOWNLOAD_COUNTER_BASE_URL:
        return ""
    return (
        "      <details>\n"
        "        <summary>页面上的「下载次数」是怎么统计的？</summary>\n"
        "        <p>按本站页面上的下载按钮点击上报统计，汇总 AtomGit 与 GitHub 镜像入口，用于反映大致下载热度；"
        "页面打开及切回标签页时会自动拉取最新计数，若浏览器拦截统计请求则显示最近一次构建时的数据。"
        "同一用户多次点击会重复计数，直接复制安装包直链下载以及被浏览器拦截插件拦截的上报不计入，"
        "因此不完全等同于安装包文件下载完成次数或安装成功次数。计数仅保存应用、版本、渠道与次数，不记录访问者 IP 或个人身份信息。</p>\n"
        "      </details>\n"
    )


def fetch_download_stats(base_url, retries=2):
    if not base_url:
        return None
    url = base_url.rstrip("/") + "/stats.json"
    for attempt in range(retries + 1):
        try:
            req = urllib.request.Request(url, headers={
                "User-Agent": "harmonybrew-desktop-downloads",
                "Cache-Control": "no-cache",
            })
            with urllib.request.urlopen(req, timeout=15) as resp:
                data = json.loads(resp.read().decode("utf-8"))
            apps = data.get("apps") if isinstance(data, dict) else None
            if isinstance(apps, dict):
                return apps
        except Exception as exc:
            print(f"::warning::download stats fetch failed (attempt {attempt + 1}): {exc}", file=sys.stderr)
        if attempt < retries:
            time.sleep(3)
    return None


def _fallback_previous_download_stats():
    live_url = "https://social4hyq.github.io/homebrew-core/index.json"
    try:
        req = urllib.request.Request(live_url, headers={"User-Agent": "harmonybrew-desktop-downloads"})
        with urllib.request.urlopen(req, timeout=15) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        stats = {}
        for item in data.get("apps") or []:
            if item.get("download_count") is not None:
                stats[item["formula"]] = {
                    "total": item.get("download_count") or 0,
                    "atomgit": item.get("download_atomgit") or 0,
                    "github": item.get("download_github") or 0,
                }
        return stats
    except Exception as exc:
        print(f"::warning::fallback download stats fetch failed: {exc}", file=sys.stderr)
        return {}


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


def load_content(root):
    path = Path(root) / CONTENT_DIR / "desktop-apps.json"
    if not path.is_file():
        return {}
    data = json.loads(path.read_text())
    if data.get("schema_version") != 1:
        raise SystemExit(f"unsupported content schema in {path}")
    apps = {}
    for item in data.get("apps") or []:
        formula = item.get("formula")
        if not formula:
            continue
        if formula in apps:
            raise SystemExit(f"duplicate content entry for {formula}")
        apps[formula] = item
    return apps


def _formula_version_candidates(text):
    candidates = []
    explicit = re.search(r'^\s*version\s+"([^"]+)"', text, re.MULTILINE)
    if explicit:
        candidates.append(explicit.group(1))
    url_match = re.search(r'^\s*url\s+"([^"]+)"', text, re.MULTILINE)
    if url_match:
        url = url_match.group(1)
        stripped_url = re.sub(r'\.(?:tar\.gz|tar\.xz|tgz|zip|asar|git)$', '', url)
        pieces = []
        tag = re.search(r'/(?:tags|download)/([^/]+)', stripped_url)
        if tag:
            pieces.append(tag.group(1))
        pieces.extend(re.findall(r'/(\d+\.\d+(?:\.\d+)*)(?:-[^/]+)?(?=/)', stripped_url + '/'))
        pieces.append(stripped_url.rsplit('/', 1)[-1])
        for piece in pieces:
            match = re.search(r'v?(\d+\.\d+(?:\.\d+)*(?:-(?:alpha|beta|rc)\.\d+)?)', piece)
            if match:
                candidates.append(match.group(1))
    deduped = []
    for value in candidates:
        if value and value not in deduped:
            deduped.append(value)
    return deduped


def discover_formulas(root):
    root = Path(root)
    content = load_content(root)
    formulas = {}
    for path in sorted(root.glob("Formula/*/*-desktop.rb")):
        name = path.stem
        text = path.read_text(errors="replace")
        desc_match = re.search(r'^\s*desc\s+"((?:[^"\\]|\\.)*)"', text, re.MULTILINE)
        homepage_match = re.search(r'^\s*homepage\s+"([^"]+)"', text, re.MULTILINE)
        desc = desc_match.group(1).replace('\\"', '"') if desc_match else ""
        homepage = homepage_match.group(1) if homepage_match else ""
        spec_path = root / "Resources" / name / "app-package.json"
        spec = read_spec(spec_path)
        item = content.get(name, {})
        icon_dir = root / CONTENT_DIR / "assets" / name
        icon_file = next((fn for fn in ("icon.svg", "icon.png") if (icon_dir / fn).is_file()), "")
        repo_blob = f"https://github.com/{REPO}/blob/main"
        patches_dir = root / "Patches" / name
        formulas[name] = {
            "formula": name,
            "name": item.get("title") or spec.get("id") or name,
            "category": item.get("category") or ("pending" if not spec else "oss"),
            "compat": item.get("compat") or "",
            "capabilities": item.get("capabilities") or {},
            "device_acceptance": item.get("device_acceptance") or ("pending" if spec else "no_sideload_spec"),
            "bundle_id": spec.get("bundle_id"),
            "description": item.get("description") or desc,
            "homepage": item.get("homepage") or homepage,
            "homepage_label": item.get("homepage_label") or "官方链接",
            "features": item.get("features") or [],
            "install_note": item.get("install_note") or "",
            "license": item.get("license") or "详见上游仓库许可条款",
            "formula_url": f"{repo_blob}/Formula/{name[:1]}/{name}.rb",
            "patches_url": f"{repo_blob}/Patches/{name}" if patches_dir.is_dir() else "",
            "icon": f"assets/desktop-apps/{name}/{icon_file}" if icon_file else "",
            "icon_source_url": item.get("icon_source_url") or "",
            "icon_terms": item.get("icon_terms") or "",
            "icon_terms_url": item.get("icon_terms_url") or "",
            "has_spec": bool(spec),
            "has_content": name in content,
            "version_candidates": _formula_version_candidates(text),
        }
    return formulas


def _timestamp_value(value):
    if not value:
        return 0.0
    try:
        return datetime.datetime.fromisoformat(str(value).replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0


def rank_apps(apps, sort_key):
    ordered = sorted(apps, key=lambda a: ((a.get("name") or "").lower(), a.get("formula") or ""))
    if sort_key == "recent":
        ordered.sort(key=lambda a: -_timestamp_value(a.get("published_at")))
    elif sort_key == "release":
        ordered.sort(key=lambda a: (
            -_timestamp_value(a.get("version_published_at") or a.get("published_at")),
            -_timestamp_value(a.get("published_at")),
        ))
    elif sort_key == "popular":
        ordered.sort(key=lambda a: (
            -int(a.get("download_count") or 0),
            -_timestamp_value(a.get("published_at")),
        ))
    return ordered


def build_catalog(metadata_docs, formulas, download_stats=None):
    """Pick the sidecar for the formula's current version when available, else newest package."""
    grouped = {}
    for doc in metadata_docs:
        formula = doc.get("formula")
        if formula not in formulas or doc.get("schema_version") != SCHEMA_VERSION:
            continue
        grouped.setdefault(formula, []).append(doc)
    apps = []
    for formula, info in formulas.items():
        docs = grouped.get(formula, [])
        if docs:
            present_versions = {d.get("version") for d in docs}
            preferred = next(
                (v for v in (info.get("version_candidates") or []) if v in present_versions),
                None,
            )
            if preferred is not None:
                docs = [d for d in docs if d.get("version") == preferred]
        doc = max(docs, key=lambda d: (d.get("published_at") or "", d.get("version") or "")) if docs else None
        entry = {
            "available": bool(doc),
            "formula": formula,
            "name": info.get("name") or formula,
            "category": info.get("category") or "oss",
            "compat": info.get("compat") or "",
            "capabilities": info.get("capabilities") or {},
            "device_acceptance": info.get("device_acceptance") or "unrecorded",
            "sideload_status": "published" if doc else ("awaiting_release" if info.get("has_spec") else "no_spec"),
            "description": info.get("description") or "",
            "homepage": info.get("homepage") or "",
            "homepage_label": info.get("homepage_label") or "官方链接",
            "features": info.get("features") or [],
            "install_note": info.get("install_note") or "",
            "license": info.get("license") or "",
            "formula_url": info.get("formula_url") or "",
            "patches_url": info.get("patches_url") or "",
            "icon": info.get("icon") or "",
            "icon_source_url": info.get("icon_source_url") or "",
            "icon_terms": info.get("icon_terms") or "",
            "icon_terms_url": info.get("icon_terms_url") or "",
            "bundle_id": info.get("bundle_id"),
            "has_spec": info.get("has_spec", False),
            "detail_url": f"apps/{formula}.html",
        }
        if doc:
            entry.update({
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
                "version_published_at": doc.get("version_published_at") or doc.get("published_at"),
                "atomgit_url": doc.get("atomgit_url"),
                "github_url": doc.get("github_url"),
                "atomgit_release_tag": doc.get("atomgit_release_tag"),
                "github_release_tag": doc.get("github_release_tag"),
            })
            if DOWNLOAD_COUNTER_BASE_URL and download_stats is not None:
                stats = download_stats.get(formula) or {}
                entry["download_count"] = int(stats.get("total") or 0)
                entry["download_atomgit"] = int(stats.get("atomgit") or 0)
                entry["download_github"] = int(stats.get("github") or 0)
        apps.append(entry)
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
                # github_file may be a .tar.xz mirror while file is the direct
                # AtomGit .app (GitHub rejects the .app extension).
                file_name = doc.get("github_file") or doc.get("file")
                if file_name and release.get("tag_name"):
                    doc["github_release_tag"] = release["tag_name"]
                    doc["github_file"] = file_name
                    doc["github_url"] = release_url(GITHUB_RELEASE_BASE, release["tag_name"], file_name)
                if not doc.get("version_published_at") and release.get("created_at"):
                    doc["version_published_at"] = release["created_at"]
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


BASE_CSS = """
    :root {
      color-scheme: light dark;
      --bg: #f5f7fb; --card: #ffffff; --text: #172033; --muted: #667085;
      --line: #e3e7ef; --primary: #0a59f7; --primary-ink: #ffffff;
      --code: #f1f4f9; --soft: #eef4ff; --warn-bg: #fff7e8; --warn: #9a5b13;
      --req-bg: #fff8e8; --req-border: #e59a12; --req-accent: #8a4b08; --req-soft: #ffefc9;
      --badge: #e9edf5;
    }
    @media (prefers-color-scheme: dark) {
      :root {
        --bg: #0e1117; --card: #171b24; --text: #e8ebf2; --muted: #98a2b3;
        --line: #29303d; --primary: #4c8dff; --primary-ink: #0b1020;
        --code: #11151d; --soft: #14213a; --warn-bg: #2b2113; --warn: #f2c98a;
        --req-bg: #261d10; --req-border: #d48b16; --req-accent: #ffd082; --req-soft: #382915;
        --badge: #252c39;
      }
    }
    * { box-sizing: border-box; }
    body {
      margin: 0; background: var(--bg); color: var(--text);
      font-family: -apple-system, BlinkMacSystemFont, "HarmonyOS Sans SC", "Noto Sans SC", "Segoe UI", sans-serif;
      line-height: 1.6;
    }
    a { color: var(--primary); text-decoration: none; }
    a:hover { text-decoration: underline; }
    main { max-width: 1180px; margin: 0 auto; padding: 30px 20px 56px; }
    .hero-brand { display: flex; gap: 18px; align-items: center; }
    .hero-logo {
      width: 76px; height: 76px; flex: 0 0 auto; border-radius: 18px;
      display: block; cursor: pointer;
      box-shadow: 0 8px 22px rgba(17, 26, 40, 0.16);
      transition: transform 0.45s cubic-bezier(0.22, 1, 0.36, 1),
                  box-shadow 0.45s cubic-bezier(0.22, 1, 0.36, 1);
    }
    .hero-logo .ambient-ring { animation: hmRing 6s ease-in-out infinite; }
    .hero-logo .ambient-back { transform-origin: 256px 426px; animation: hmBack 5.4s ease-in-out infinite; }
    .hero-logo .ambient-front { transform-origin: 256px 426px; animation: hmFront 5.4s ease-in-out 0.45s infinite; }
    .hero-logo .leaf-back-wrap,
    .hero-logo .leaf-front-wrap,
    .hero-logo .ring-wrap {
      transition: transform 0.55s cubic-bezier(0.22, 1, 0.36, 1),
                  opacity 0.4s ease, filter 0.4s ease;
    }
    .hero-logo .leaf-back-wrap { transform-origin: 215px 385px; }
    .hero-logo .leaf-front-wrap { transform-origin: 275px 395px; }
    .hero-logo .ring-wrap { transform-origin: 256px 256px; }
    .hero-logo:hover {
      transform: translateY(-2px) scale(1.04);
      box-shadow: 0 12px 28px rgba(37, 179, 158, 0.24), 0 4px 16px rgba(245, 179, 36, 0.24);
    }
    .hero-logo:hover .leaf-back-wrap { transform: rotate(-10deg) translate(-6px, -4px); }
    .hero-logo:hover .leaf-front-wrap { transform: rotate(9deg) translate(6px, -6px) scale(1.03); }
    .hero-logo:hover .ring-wrap { transform: scale(1.045); filter: brightness(1.35); }
    @keyframes hmRing { 0%, 100% { opacity: 0.85; } 50% { opacity: 1; } }
    @keyframes hmBack { 0%, 100% { transform: rotate(0deg); } 50% { transform: rotate(-2.5deg); } }
    @keyframes hmFront { 0%, 100% { transform: rotate(0deg); } 50% { transform: rotate(2.3deg); } }
    @media (prefers-reduced-motion: reduce) {
      .hero-logo .ambient-ring, .hero-logo .ambient-back, .hero-logo .ambient-front { animation: none; }
      .hero-logo, .hero-logo .leaf-back-wrap, .hero-logo .leaf-front-wrap, .hero-logo .ring-wrap { transition: none; }
    }
    .hero h1 { margin: 0 0 6px; font-size: 32px; letter-spacing: -0.02em; line-height: 1.2; }
    .hero p { margin: 0; color: var(--muted); }
    @media (max-width: 560px) {
      .hero-brand { align-items: flex-start; gap: 14px; }
      .hero-logo { width: 58px; height: 58px; border-radius: 14px; }
      .hero h1 { font-size: 25px; }
    }
    .notice, .panel {
      margin: 20px 0; padding: 14px 16px; background: var(--card);
      border: 1px solid var(--line); border-radius: 12px; color: var(--muted);
      font-size: 14px;
    }
    .notice strong { color: var(--text); }
    .notice.strong { border-color: var(--primary); background: var(--soft); color: var(--text); }
    .notice.strong p { margin: 6px 0 0; color: var(--muted); }
    .sideload-requirement {
      margin: 22px 0; padding: 20px 22px; border: 2px solid var(--req-border);
      border-radius: 16px; background: var(--req-bg); color: var(--text);
    }
    .req-top { display: flex; gap: 10px; align-items: center; flex-wrap: wrap; }
    .req-pill {
      display: inline-flex; padding: 2px 10px; border-radius: 999px;
      background: var(--req-soft); color: var(--req-accent);
      border: 1px solid var(--req-border); font-size: 12px; font-weight: 700;
    }
    .sideload-requirement h2 { margin: 0; font-size: 21px; line-height: 1.35; }
    .sideload-requirement p { margin: 10px 0 0; color: var(--text); font-size: 14px; }
    .req-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(min(100%, 260px), 1fr)); gap: 12px; margin-top: 14px; }
    @media (max-width: 560px) {
      .sideload-requirement { padding: 16px; }
      .req-value { font-size: 21px; }
    }
    .req-card { padding: 14px 16px; background: var(--card); border: 1px solid var(--req-border); border-radius: 12px; }
    .req-label { font-size: 14px; font-weight: 700; }
    .req-value { margin-top: 3px; color: var(--req-accent); font-size: 24px; font-weight: 800; line-height: 1.35; font-variant-numeric: tabular-nums; }
    .req-how { margin-top: 6px; color: var(--muted); font-size: 13px; }
    .req-warning { margin-top: 12px !important; font-weight: 600; }
    .req-guide-link { display: inline-block; margin-top: 10px; font-size: 13px; font-weight: 600; }
    .dl-count { font-size: 12px; }
    .dl-count strong { color: var(--text); }
    .app-group { margin-top: 30px; }
    .group-head h2 { margin: 0 0 4px; font-size: 22px; }
    .group-head p { margin: 0 0 14px; color: var(--muted); font-size: 14px; }
    .toolbar { display: flex; gap: 12px; align-items: center; flex-wrap: wrap; margin: 18px 0 8px; }
    .toolbar input {
      flex: 1; min-width: 220px; padding: 10px 13px; border-radius: 10px;
      border: 1px solid var(--line); background: var(--card); color: var(--text); font-size: 14px;
    }
    .muted { color: var(--muted); font-size: 13px; }
    .mono { font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }
    .grid { display: grid; gap: 16px; grid-template-columns: repeat(auto-fill, minmax(330px, 1fr)); }
    .card {
      background: var(--card); border: 1px solid var(--line); border-radius: 16px;
      padding: 18px; display: flex; flex-direction: column; gap: 12px;
    }
    .card.is-unavailable { opacity: 0.88; }
    .card-top { display: flex; gap: 12px; align-items: flex-start; }
    .app-icon {
      width: 60px; height: 60px; border-radius: 14px; object-fit: contain;
      background: #ffffff; flex: 0 0 auto; border: 1px solid var(--line);
    }
    .app-icon.fallback { display: inline-flex; align-items: center; justify-content: center; font-weight: 700; }
    .card-title { min-width: 0; flex: 1; }
    .card-title h3 { margin: 0; font-size: 19px; line-height: 1.25; }
    .badges { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 5px; }
    .badge {
      display: inline-flex; align-items: center; padding: 2px 8px; border-radius: 999px;
      background: var(--badge); color: var(--muted); font-size: 12px; white-space: nowrap;
    }
    .badge.compat { background: var(--soft); color: var(--primary); }
    .badge.alpha {
      flex: 0 0 auto; background: var(--soft); color: var(--primary);
      font-size: 11px; font-weight: 600; letter-spacing: 0.03em;
    }
    .badge.unofficial, .badge.pending { background: var(--warn-bg); color: var(--warn); }
    .desc { margin: 0; color: var(--muted); font-size: 14px; flex: 1; }
    .actions {
      display: grid; grid-template-columns: repeat(2, minmax(0, 1fr));
      gap: 8px; margin-top: auto;
    }
    .actions .btn { width: 100%; }
    .actions .span-all, .actions .btn:only-child { grid-column: 1 / -1; }
    .download-buttons { display: flex; gap: 10px; flex-wrap: wrap; margin-top: 12px; }
    .download-buttons .btn { font-size: 14px; padding: 8px 14px; }
    .btn {
      display: inline-flex; align-items: center; justify-content: center; gap: 4px;
      min-height: 36px; padding: 7px 12px; border-radius: 9px;
      font-size: 13px; font-weight: 500; line-height: 1.25; white-space: nowrap;
      border: 1px solid var(--line); color: var(--text); background: var(--card);
      cursor: pointer; text-decoration: none;
    }
    .btn:hover { text-decoration: none; border-color: var(--primary); color: var(--primary); }
    .btn.primary {
      background: var(--primary); color: var(--primary-ink); border-color: var(--primary);
      font-weight: 600;
    }
    .btn.primary:hover { color: var(--primary-ink); border-color: var(--primary); filter: brightness(1.07); }
    .btn.disabled { opacity: 0.6; cursor: not-allowed; }
    .btn.disabled:hover { border-color: var(--line); color: var(--muted); }
    .guide { margin-top: 42px; }
    .guide h2 { font-size: 23px; margin: 0 0 6px; }
    .guide-grid { display: grid; gap: 14px; grid-template-columns: repeat(auto-fit, minmax(300px, 1fr)); margin-top: 16px; }
    .guide-item { background: var(--card); border: 1px solid var(--line); border-radius: 14px; padding: 16px 18px; }
    .guide-item .step { color: var(--primary); font-weight: 700; font-size: 13px; }
    .guide-item h3 { margin: 2px 0 8px; font-size: 17px; }
    .guide-item.guide-req { border: 2px solid var(--req-border); background: var(--req-bg); }
    .guide-item.guide-req h3, .guide-item.guide-req ul { color: var(--text); }
    .guide-item ul { margin: 0; padding-left: 20px; color: var(--muted); font-size: 14px; }
    .guide-item li { margin: 5px 0; }
    .faq { margin-top: 22px; }
    .faq details { background: var(--card); border: 1px solid var(--line); border-radius: 12px; padding: 12px 16px; margin: 10px 0; }
    .faq summary { cursor: pointer; font-weight: 600; }
    .faq p { margin: 8px 0 0; color: var(--muted); font-size: 14px; }
    footer { margin-top: 36px; color: var(--muted); font-size: 13px; border-top: 1px solid var(--line); padding-top: 18px; }
    .back { display: inline-flex; align-items: center; gap: 6px; margin-bottom: 18px; font-size: 14px; }
    .detail-head { display: flex; gap: 18px; align-items: flex-start; flex-wrap: wrap; }
    .detail-head .app-icon { width: 88px; height: 88px; border-radius: 20px; }
    .detail-title { flex: 1; min-width: 240px; }
    .detail-title h1 { margin: 0 0 6px; font-size: 30px; }
    .detail-title p { margin: 8px 0 0; font-size: 16px; color: var(--muted); }
    .detail-actions { display: flex; gap: 10px; flex-wrap: wrap; margin-top: 14px; }
    .detail-actions .btn { font-size: 14px; padding: 8px 14px; }
    .section { margin-top: 26px; }
    .section h2 { font-size: 20px; margin: 0 0 10px; }
    .features { margin: 0; padding-left: 22px; }
    .features li { margin: 7px 0; }
    .meta-grid { display: grid; grid-template-columns: auto 1fr; gap: 8px 14px; margin: 12px 0 0; font-size: 13px; }
    .meta-grid dt { color: var(--muted); }
    .meta-grid dd { margin: 0; word-break: break-all; }
    .hash-row { display: flex; gap: 8px; align-items: center; margin-top: 10px; }
    .hash { flex: 1; overflow-wrap: anywhere; background: var(--code); padding: 7px 9px; border-radius: 7px; font-size: 12px; }
    .copy { border: 1px solid var(--line); background: var(--card); color: var(--text); border-radius: 7px; padding: 5px 10px; cursor: pointer; }
    .note { padding: 12px 14px; border-radius: 10px; background: var(--warn-bg); color: var(--warn); font-size: 14px; }
    .hidden { display: none !important; }
    .req-compact {
      margin: 18px 0; padding: 12px 16px; border: 1.5px solid var(--req-border);
      border-radius: 12px; background: var(--req-bg); color: var(--text);
    }
    .req-compact-top { display: flex; gap: 8px 12px; align-items: center; flex-wrap: wrap; }
    .req-compact h2 { margin: 0; font-size: 16px; line-height: 1.4; flex: 1; min-width: 220px; }
    .req-compact .req-guide-link { margin: 0; font-size: 13px; }
    .req-inline-versions { display: flex; gap: 6px 18px; flex-wrap: wrap; align-items: baseline; margin-top: 6px; font-size: 13px; }
    .req-inline-versions .req-value { font-size: 15px; font-weight: 800; color: var(--req-accent); margin: 0 2px; }
    .notice-compact { margin: 12px 0; padding: 11px 14px; font-size: 13px; }
    .notice-compact p { margin: 4px 0 0; }
    .catalog-controls {
      position: sticky; top: 0; z-index: 20; background: var(--bg);
      padding: 8px 0 10px; border-bottom: 1px solid var(--line);
    }
    .catalog-controls .toolbar { margin: 6px 0 8px; }
    .view-tabs, .category-filters { display: flex; gap: 8px; flex-wrap: wrap; align-items: center; }
    .view-tabs { gap: 6px; }
    .seg-btn, .chip-btn {
      display: inline-flex; align-items: center; min-height: 34px; padding: 6px 12px;
      border-radius: 999px; border: 1px solid var(--line); background: var(--card);
      color: var(--text); font-size: 13px; font-weight: 600; cursor: pointer;
    }
    .seg-btn:hover, .chip-btn:hover { border-color: var(--primary); color: var(--primary); }
    .seg-btn.active, .chip-btn.active { background: var(--primary); border-color: var(--primary); color: var(--primary-ink); }
    .category-filters { margin-top: 8px; }
    .chip-btn { min-height: 30px; padding: 4px 11px; font-size: 12px; font-weight: 500; }
    .sort-hint { margin-left: 6px; font-size: 12px; }
    #app-grid > .group-head { grid-column: 1 / -1; margin: 22px 0 0; }
    #app-grid > .group-head:first-child { margin-top: 6px; }
    .card-meta { display: flex; flex-wrap: wrap; align-items: baseline; justify-content: space-between; gap: 4px 10px; font-size: 12px; }
    .card-time { font-variant-numeric: tabular-nums; }
    .desc { display: -webkit-box; -webkit-line-clamp: 3; -webkit-box-orient: vertical; overflow: hidden; }
"""

COPY_JS = """
  document.querySelectorAll('.copy').forEach(button => {
    button.addEventListener('click', async () => {
      const value = button.dataset.hash || '';
      try {
        await navigator.clipboard.writeText(value);
        const old = button.textContent;
        button.textContent = '已复制';
        setTimeout(() => { button.textContent = old; }, 1200);
      } catch (_) {}
    });
  });
"""

INDEX_JS = """
  (function () {
    var input = document.getElementById('app-search');
    var grid = document.getElementById('app-grid');
    var counter = document.getElementById('app-count');
    var sortHint = document.getElementById('sort-hint');
    if (!grid) return;
    var cards = Array.prototype.slice.call(grid.querySelectorAll('.card'));
    var groupHeads = Array.prototype.slice.call(grid.querySelectorAll('[data-group-head]'));
    var sortButtons = Array.prototype.slice.call(document.querySelectorAll('[data-sort]'));
    var categoryButtons = Array.prototype.slice.call(document.querySelectorAll('[data-category-filter]'));
    var state = { sort: 'default', category: 'all' };
    var popularHydrated = false;
    var sortHints = {
      default: '按应用类型分组展示',
      recent: '按当前安装包最近更新或重打包时间排序',
      popular: '按本站累计下载点击次数排序，次数相同时按最近更新排',
      release: '按当前版本首次发布时间排序，不含同版本重打包'
    };

    function ts(iso) {
      var t = Date.parse(iso || '');
      return isNaN(t) ? 0 : t;
    }
    function dlCount(card) {
      var strong = card.querySelector('.dl-count strong');
      if (!strong) return 0;
      return parseInt((strong.textContent || '0').replace(/,/g, ''), 10) || 0;
    }
    function fmtTime(iso) {
      var t = ts(iso);
      if (!t) return '';
      var diff = Date.now() - t;
      if (diff >= 0 && diff < 60 * 1000) return '刚刚';
      if (diff >= 0 && diff < 3600 * 1000) return Math.floor(diff / 60000) + ' 分钟前';
      if (diff >= 0 && diff < 24 * 3600 * 1000) return Math.floor(diff / 3600000) + ' 小时前';
      if (diff >= 0 && diff < 7 * 24 * 3600 * 1000) return Math.floor(diff / 86400000) + ' 天前';
      var d = new Date(t);
      function pad(n) { return n < 10 ? '0' + n : '' + n; }
      return d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate());
    }
    function byName(a, b) {
      var na = a.getAttribute('data-name') || '';
      var nb = b.getAttribute('data-name') || '';
      return na < nb ? -1 : (na > nb ? 1 : 0);
    }
    function compare(a, b) {
      if (state.sort === 'popular') {
        var dc = dlCount(b) - dlCount(a);
        if (dc) return dc;
      }
      if (state.sort === 'release') {
        var pr = ts(b.getAttribute('data-version-published-at')) - ts(a.getAttribute('data-version-published-at'));
        if (pr) return pr;
      }
      if (state.sort !== 'default') {
        var up = ts(b.getAttribute('data-updated-at')) - ts(a.getAttribute('data-updated-at'));
        if (up) return up;
      }
      return byName(a, b);
    }
    function syncTime(card) {
      var tEl = card.querySelector('time');
      if (!tEl) return;
      var usePub = state.sort === 'release';
      var iso = usePub ? card.getAttribute('data-version-published-at') : card.getAttribute('data-updated-at');
      if (!iso) return;
      tEl.setAttribute('datetime', iso);
      tEl.textContent = (usePub ? '发布于 ' : '更新于 ') + fmtTime(iso);
      tEl.title = iso;
    }
    function applyView() {
      var query = input ? input.value.trim().toLowerCase() : '';
      var shown = 0;
      groupHeads.forEach(function (head) {
        head.classList.toggle('hidden', state.sort !== 'default');
      });
      cards.forEach(function (card) {
        syncTime(card);
        var catMatch = state.category === 'all' || card.getAttribute('data-category') === state.category;
        var availMatch = state.sort === 'default' || card.getAttribute('data-available') === '1';
        var qMatch = !query || (card.dataset.search || '').indexOf(query) !== -1;
        var visible = catMatch && availMatch && qMatch;
        card.classList.toggle('hidden', !visible);
        if (visible) shown++;
      });
      var ordered = [];
      if (state.sort !== 'default') {
        cards.slice().sort(compare).forEach(function (card) { ordered.push(card); });
        groupHeads.forEach(function (head) { ordered.push(head); });
      } else {
        groupHeads.forEach(function (head) {
          ordered.push(head);
          var key = head.getAttribute('data-group-head');
          cards.forEach(function (card) {
            if (card.getAttribute('data-category') === key) ordered.push(card);
          });
        });
      }
      ordered.forEach(function (node) { grid.appendChild(node); });
      if (counter) counter.textContent = String(shown);
      sortButtons.forEach(function (btn) {
        var active = btn.getAttribute('data-sort') === state.sort;
        btn.classList.toggle('active', active);
        btn.setAttribute('aria-pressed', active ? 'true' : 'false');
      });
      categoryButtons.forEach(function (btn) {
        var active = btn.getAttribute('data-category-filter') === state.category;
        btn.classList.toggle('active', active);
        btn.setAttribute('aria-pressed', active ? 'true' : 'false');
      });
      if (sortHint) sortHint.textContent = sortHints[state.sort] || '';
    }
    function syncHash() {
      if (state.sort === 'default' && state.category === 'all') {
        if (location.hash.indexOf('#sort=') === 0 || location.hash.indexOf('#cat=') === 0) {
          history.replaceState(null, '', location.pathname + location.search);
        }
        return;
      }
      var params = new URLSearchParams();
      if (state.sort !== 'default') params.set('sort', state.sort);
      if (state.category !== 'all') params.set('cat', state.category);
      history.replaceState(null, '', location.pathname + location.search + '#' + params.toString());
    }
    sortButtons.forEach(function (btn) {
      btn.addEventListener('click', function () {
        state.sort = btn.getAttribute('data-sort') || 'default';
        applyView();
        syncHash();
      });
    });
    categoryButtons.forEach(function (btn) {
      btn.addEventListener('click', function () {
        state.category = btn.getAttribute('data-category-filter') || 'all';
        applyView();
        syncHash();
      });
    });
    if (input) input.addEventListener('input', applyView);
    window.addEventListener('hmapp:stats', function (e) {
      if (e && e.detail && e.detail.initial && !popularHydrated) {
        popularHydrated = true;
        if (state.sort === 'popular') applyView();
      }
    });
    var params = new URLSearchParams((location.hash || '').replace(/^#/, ''));
    var initialSort = params.get('sort');
    var initialCat = params.get('cat');
    if (['default', 'recent', 'popular', 'release'].indexOf(initialSort) !== -1) state.sort = initialSort;
    if (initialCat && (initialCat === 'all' || groupHeads.some(function (h) { return h.getAttribute('data-group-head') === initialCat; }))) {
      state.category = initialCat;
    }
    applyView();
  })();
"""

def _category_label(category):
    for key, title, _ in CATEGORY_ORDER:
        if key == category:
            return title
    return category or ""


def _alpha_badge(app):
    if app.get("formula") == "herdr-app-desktop":
        return ""
    return '<span class="badge alpha" title="Alpha 阶段">alpha</span>'


def _version_badge(app):
    if app.get("category") == "compat":
        return f"适配上游版本 v{app.get('version')}"
    return f"v{app.get('version')}"


def _hero_logo_svg():
    return """<svg class="hero-logo" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512" width="76" height="76" role="img" aria-label="hmapp 标志">
        <defs>
          <radialGradient id="hm-bg" cx="50%" cy="44%" r="70%">
            <stop offset="0%" stop-color="#223750"/>
            <stop offset="60%" stop-color="#172538"/>
            <stop offset="100%" stop-color="#111a28"/>
          </radialGradient>
          <linearGradient id="hm-rg" x1="0" y1="0" x2="1" y2="1">
            <stop offset="0%" stop-color="#7dd3fc" stop-opacity="0.72"/>
            <stop offset="50%" stop-color="#38bdf8" stop-opacity="0.34"/>
            <stop offset="100%" stop-color="#fcd34d" stop-opacity="0.58"/>
          </linearGradient>
          <linearGradient id="hm-jd" x1="0.1" y1="0" x2="0.9" y2="1">
            <stop offset="0%" stop-color="#6ff2dc"/>
            <stop offset="55%" stop-color="#25b39e"/>
            <stop offset="100%" stop-color="#137a6e"/>
          </linearGradient>
          <linearGradient id="hm-gd" x1="0.1" y1="0" x2="0.9" y2="1">
            <stop offset="0%" stop-color="#ffe17d"/>
            <stop offset="52%" stop-color="#f5b324"/>
            <stop offset="100%" stop-color="#cf7b12"/>
          </linearGradient>
          <filter id="hm-sh" x="-20%" y="-20%" width="145%" height="145%">
            <feDropShadow dx="-8" dy="10" stdDeviation="12" flood-color="#09111c" flood-opacity="0.55"/>
          </filter>
          <clipPath id="hm-sq">
            <rect x="0" y="0" width="512" height="512" rx="112" ry="112"/>
          </clipPath>
        </defs>
        <g clip-path="url(#hm-sq)">
          <rect width="512" height="512" fill="url(#hm-bg)"/>
          <rect x="2.5" y="2.5" width="507" height="507" rx="109.5" ry="109.5" fill="none" stroke="#a6c8ff" stroke-opacity="0.14" stroke-width="3"/>
          <g class="ring-wrap">
            <circle class="ambient-ring" cx="256" cy="256" r="184" fill="none" stroke="url(#hm-rg)" stroke-width="11"/>
          </g>
          <g class="leaf-back-wrap">
            <g transform="translate(206 254) rotate(-20) scale(0.76) translate(-256 -270)">
              <g class="ambient-back">
                <path d="M 256 322 C 254 368, 248 408, 236 442" fill="none" stroke="#1f9a88" stroke-width="14" stroke-linecap="round"/>
                <path d="M 256 332 C 202 326, 140 286, 108 228 C 92 198, 92 162, 114 140 C 134 120, 166 116, 196 126 C 222 134, 240 156, 250 186 L 256 206 L 262 186 C 272 156, 290 134, 316 126 C 346 116, 378 120, 398 140 C 420 162, 420 198, 404 228 C 372 286, 310 326, 256 332 Z" fill="url(#hm-jd)"/>
                <g fill="none" stroke="#0f3d3c" stroke-width="6.5" stroke-linecap="round" stroke-opacity="0.46">
                  <path d="M 250 314 C 220 264, 186 210, 148 158"/>
                  <path d="M 253 310 C 236 252, 218 198, 196 146"/>
                  <path d="M 244 318 C 200 284, 158 248, 122 204"/>
                  <path d="M 262 314 C 292 264, 326 210, 364 158"/>
                  <path d="M 259 310 C 276 252, 294 198, 316 146"/>
                </g>
              </g>
            </g>
          </g>
          <g class="leaf-front-wrap">
            <g transform="translate(298 272) rotate(14) scale(0.84) translate(-256 -270)" filter="url(#hm-sh)">
              <g class="ambient-front">
                <path d="M 256 322 C 254 368, 244 408, 224 442" fill="none" stroke="#d98916" stroke-width="15" stroke-linecap="round"/>
                <path d="M 256 332 C 202 326, 140 286, 108 228 C 92 198, 92 162, 114 140 C 134 120, 166 116, 196 126 C 222 134, 240 156, 250 186 L 256 206 L 262 186 C 272 156, 290 134, 316 126 C 346 116, 378 120, 398 140 C 420 162, 420 198, 404 228 C 372 286, 310 326, 256 332 Z" fill="url(#hm-gd)"/>
                <path d="M 118 146 C 142 124, 182 122, 212 138 M 394 146 C 370 124, 330 122, 300 138" fill="none" stroke="#fff7d6" stroke-opacity="0.55" stroke-width="5" stroke-linecap="round"/>
                <g fill="none" stroke="#6e3a06" stroke-width="6.5" stroke-linecap="round" stroke-opacity="0.38">
                  <path d="M 250 314 C 220 264, 186 210, 148 158"/>
                  <path d="M 253 310 C 236 252, 218 198, 196 146"/>
                  <path d="M 244 318 C 200 284, 158 248, 122 204"/>
                  <path d="M 262 314 C 292 264, 326 210, 364 158"/>
                  <path d="M 259 310 C 276 252, 294 198, 316 146"/>
                  <path d="M 268 318 C 312 284, 354 248, 390 204"/>
                </g>
              </g>
            </g>
          </g>
        </g>
      </svg>"""


def _favicon_links(prefix=""):
    return (
        f'  <link rel="icon" href="{prefix}assets/desktop-apps/brand/favicon.svg" type="image/svg+xml">\n'
        f'  <link rel="icon" href="{prefix}assets/desktop-apps/brand/favicon.ico" sizes="any">\n'
        f'  <link rel="icon" type="image/png" sizes="32x32" href="{prefix}assets/desktop-apps/brand/favicon-32.png">\n'
        f'  <link rel="apple-touch-icon" sizes="180x180" href="{prefix}assets/desktop-apps/brand/apple-touch-icon.png">'
    )


def _sideload_requirements_block(guide_href="#install-guide"):
    esc = html.escape
    return f"""
  <section class="sideload-requirement" id="sideload-requirements" aria-labelledby="sideload-requirements-title">
    <div class="req-top">
      <span class="req-pill">安装前必查</span>
      <h2 id="sideload-requirements-title">侧载安装前必查：系统与应用市场版本缺一不可</h2>
    </div>
    <p>本地安装（侧载）由应用市场安装器完成整包签名与安全校验，因此同时依赖鸿蒙系统版本和应用市场版本；仅升级其中一项仍可能无法安装。</p>
    <div class="req-grid">
      <div class="req-card">
        <div class="req-label">HarmonyOS 系统版本</div>
        <div class="req-value">≥ {esc(MIN_OS_VERSION)}</div>
        <div class="req-how">设置 → 搜索“软件更新” → 检查更新 → 下载并安装</div>
      </div>
      <div class="req-card">
        <div class="req-label">应用市场版本</div>
        <div class="req-value">≥ {esc(MIN_APP_GALLERY_VERSION)}</div>
        <div class="req-how">应用市场 → 搜索“应用市场” → 打开详情页 → 更新</div>
      </div>
    </div>
    <p class="req-warning">低于上述任一版本，双击 .app 可能无法唤起安装器或直接安装失败。请先升级两项版本，再下载安装。</p>
    <a class="req-guide-link" href="{esc(guide_href, quote=True)}">查看完整侧载步骤与开关位置 →</a>
  </section>"""


def _sideload_compact_block(guide_href="#install-guide"):
    esc = html.escape
    return f"""
  <section class="req-compact" id="sideload-requirements" aria-labelledby="sideload-requirements-title">
    <div class="req-compact-top">
      <span class="req-pill">安装前必查</span>
      <h2 id="sideload-requirements-title">侧载安装前必查：系统与应用市场版本缺一不可</h2>
      <a class="req-guide-link" href="{esc(guide_href, quote=True)}">完整侧载步骤 →</a>
    </div>
    <div class="req-inline-versions">
      <span>HarmonyOS 系统 <strong class="req-value">≥ {esc(MIN_OS_VERSION)}</strong></span>
      <span>应用市场 <strong class="req-value">≥ {esc(MIN_APP_GALLERY_VERSION)}</strong></span>
      <span class="muted">两项需同时达标，并开启「允许非应用市场的应用」</span>
    </div>
  </section>"""


def _icon_html(app, css_class="app-icon", detail=False):
    esc = html.escape
    icon = app.get("icon") or ""
    src = f"../{icon}" if detail and icon else icon
    if src:
        return (f'<img class="{css_class}" src="{esc(src, quote=True)}" '
                f'alt="{esc(app["name"], quote=True)} 图标" loading="lazy">')
    letter = esc((app.get("name") or app["formula"])[:1].upper())
    return f'<span class="{css_class} fallback" aria-hidden="true">{letter}</span>'


def _download_buttons(app, detail=False):
    esc = html.escape
    buttons = []
    if app.get("atomgit_url"):
        buttons.append(
            f'<a class="btn primary span-all" href="{esc(app["atomgit_url"], quote=True)}"{_download_attrs(app, "atomgit")}>AtomGit 下载 .app</a>'
        )
    if app.get("github_url"):
        label = ("GitHub 镜像（.tar.xz）"
                 if app.get("github_file") and app.get("github_file") != app.get("file")
                 else "GitHub 镜像")
        buttons.append(
            f'<a class="btn" href="{esc(app["github_url"], quote=True)}"{_download_attrs(app, "github")}>{label}</a>'
        )
    if buttons:
        return "".join(buttons)
    return '<span class="btn disabled span-all" aria-disabled="true">暂不可下载</span>'


def _official_link(app):
    esc = html.escape
    if not app.get("homepage"):
        return ""
    return (f'<a class="btn" href="{esc(app["homepage"], quote=True)}" '
            f'target="_blank" rel="noopener noreferrer">'
            f'{esc(app.get("homepage_label") or "官方链接")} ↗</a>')


def render_index(catalog):
    esc = html.escape
    blocks = []
    non_empty_categories = []
    for key, title, subtitle in CATEGORY_ORDER:
        members = [app for app in catalog["apps"] if app.get("category") == key]
        if not members:
            continue
        non_empty_categories.append((key, title))
        blocks.append(f"""
      <div class="group-head" data-group-head="{esc(key, quote=True)}">
        <h2>{esc(title)} <span class="muted">({len(members)})</span></h2>
        <p class="muted">{esc(subtitle)}</p>
      </div>""")
        for app in members:
            is_available = app["available"]
            badges = []
            if app.get("compat"):
                badges.append(f'<span class="badge compat">{esc(app["compat"])}</span>')
            if app.get("category") == "oss":
                badges.append('<span class="badge unofficial">非官方社区移植</span>')
            if is_available:
                badges.append(f'<span class="badge">{esc(_version_badge(app))}</span>')
            else:
                badges.append('<span class="badge pending">暂未提供安装包</span>')
            card_actions = []
            if is_available and app.get("atomgit_url"):
                card_actions.append(
                    f'<a class="btn primary span-all" href="{esc(app["atomgit_url"], quote=True)}" title="从 AtomGit 下载 .app 安装包"{_download_attrs(app, "atomgit")}>下载</a>'
                )
            else:
                card_actions.append('<span class="btn disabled span-all" aria-disabled="true">暂未提供安装包</span>')
            card_actions.append(
                f'<a class="btn" href="{esc(app["detail_url"], quote=True)}">查看详情</a>'
            )
            official = _official_link(app)
            if official:
                card_actions.append(official)
            elif len(card_actions) == 2:
                card_actions[1] = card_actions[1].replace('class="btn"', 'class="btn span-all"', 1)
            search_text = " ".join([
                app.get("name") or "", app.get("formula") or "",
                str(app.get("version") or ""), app.get("compat") or "",
                app.get("description") or "", key,
            ]).lower()
            dl_count_html = (
                f'<div class="dl-count muted" data-dl-count-for="{esc(app["formula"], quote=True)}" '
                f'title="按本站下载按钮点击统计，含 AtomGit 与 GitHub 镜像">'
                f'↓ 下载 <strong>{app["download_count"]:,}</strong> 次</div>'
            ) if is_available and app.get("download_count") is not None else ""
            time_html = ""
            updated_iso = app.get("published_at") or ""
            version_iso = app.get("version_published_at") or updated_iso
            if is_available and updated_iso:
                time_html = (
                    f'<span class="card-time muted"><time datetime="{esc(updated_iso, quote=True)}">'
                    f'更新于 {esc(updated_iso[:10])}</time></span>'
                )
            card_meta = f'<div class="card-meta">{time_html}{dl_count_html}</div>' if (time_html or dl_count_html) else ""
            blocks.append(f"""
      <article class="card{' is-unavailable' if not is_available else ''}" data-category="{esc(key, quote=True)}" data-available="{'1' if is_available else '0'}" data-name="{esc((app.get('name') or '').lower(), quote=True)}" data-updated-at="{esc(updated_iso, quote=True)}" data-version-published-at="{esc(version_iso, quote=True)}" data-search="{esc(search_text, quote=True)}">
        <div class="card-top">
          {_icon_html(app)}
          <div class="card-title">
            <h3>{esc(app["name"])}</h3>
            <div class="badges">{''.join(badges)}</div>
          </div>
          {_alpha_badge(app)}
        </div>
        <p class="desc">{esc(app.get("description") or "")}</p>
        {card_meta}
        <div class="actions">{''.join(card_actions)}</div>
      </article>""")

    category_chips = []
    for key, title in non_empty_categories:
        label = CATEGORY_SHORT_LABELS.get(key, title)
        category_chips.append(
            f'<button type="button" class="chip-btn" data-category-filter="{esc(key, quote=True)}" aria-pressed="false">{esc(label)}</button>'
        )
    available_count = sum(1 for app in catalog["apps"] if app["available"])
    return f"""<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>鸿蒙 PC 开发者工具与桌面应用</title>
{_favicon_links()}
  <style>{BASE_CSS}</style>
</head>
<body>
<main>
  <header class="hero">
    <div class="hero-brand">
      {_hero_logo_svg()}
      <div>
        <h1>鸿蒙 PC 开发者工具与桌面应用</h1>
        <p>面向开发场景的 HarmonyOS PC 桌面工具，由 <a href="https://github.com/social4hyq/homebrew-core" target="_blank" rel="noopener noreferrer">social4hyq/homebrew-core</a> 仓库移植、适配与构建，涵盖编辑器、终端、接口调试、AI 编程工具及配套兼容层，提供已签名安装包。</p>
      </div>
    </div>
  </header>
  {_sideload_compact_block()}
  <div class="notice notice-compact">
    <strong>非官方社区项目说明</strong>
    <p>本站为第三方社区索引，与华为、Homebrew 及各软件原厂无隶属或授权关系。「兼容层」不含原厂安装包；「非官方社区移植」为社区自行编译构建，源码与修改说明见详情页。</p>
    <p><strong>下载格式：</strong>AtomGit 直接提供 <code>.app</code>（免登录）；GitHub 镜像为 <code>.tar.xz</code>，解压后双击其中的 <code>.app</code>。</p>
  </div>
  <div class="catalog-controls" id="catalog-controls">
    <div class="toolbar">
      <input id="app-search" type="search" placeholder="搜索应用、包名、版本或介绍…" aria-label="搜索应用">
      <span class="muted">共 <strong id="app-count">{len(catalog["apps"])}</strong> 项 · {available_count} 项可下载</span>
    </div>
    <div class="view-tabs" role="group" aria-label="排序方式">
      <button type="button" class="seg-btn active" data-sort="default" aria-pressed="true">默认分组</button>
      <button type="button" class="seg-btn" data-sort="recent" aria-pressed="false">最近更新</button>
      <button type="button" class="seg-btn" data-sort="popular" aria-pressed="false">最多下载</button>
      <button type="button" class="seg-btn" data-sort="release" aria-pressed="false">最新发布</button>
      <span class="sort-hint muted" id="sort-hint">按应用类型分组展示</span>
    </div>
    <div class="category-filters" role="group" aria-label="分类筛选">
      <button type="button" class="chip-btn active" data-category-filter="all" aria-pressed="true">全部</button>
      {''.join(category_chips)}
    </div>
  </div>
  <div class="grid" id="app-grid">{''.join(blocks)}
  </div>

  <section class="guide" id="install-guide">
    <h2>本地安装与运行指南</h2>
    <p class="muted">从确认设备与版本要求，到安装、启动验证、更新与卸载的完整流程。</p>
    <div class="guide-grid">
      <div class="guide-item guide-req" id="version-requirements">
        <div class="step">01</div>
        <h3>确认设备与版本要求（两项缺一不可）</h3>
        <ul>
          <li>机型要求：本地安装功能支持鸿蒙 PC 机型，包括 HUAWEI MateBook Pro、MateBook Pro S、MateBook Fold 非凡大师、MateBook 14 鸿蒙版及华为擎云系列鸿蒙电脑等，具体以华为官网在售机型为准。</li>
          <li>将系统升级至 <strong>{esc(MIN_OS_VERSION)}</strong> 及以上版本：设置 &gt; 搜索“软件更新” &gt; 检查更新 &gt; 下载并安装。</li>
          <li>将应用市场升级到 <strong>{esc(MIN_APP_GALLERY_VERSION)}</strong> 及以上版本：应用市场 &gt; 搜索“应用市场” &gt; 打开详情页 &gt; 更新。</li>
          <li><strong>两项版本需同时达标</strong>：版本不足时双击 .app 可能无响应、无法唤起安装器或安装失败。</li>
          <li>据目前公开信息及实际测试，平板（MatePad 系列）与手机暂不支持本地安装。</li>
        </ul>
      </div>
      <div class="guide-item">
        <div class="step">02</div>
        <h3>开启本地安装开关</h3>
        <ul>
          <li>进入「设置 → 隐私和安全 → 高级」。</li>
          <li>打开「允许非应用市场的应用」开关。</li>
          <li>修改开关需要管理员身份认证，请按提示完成验证。</li>
        </ul>
      </div>
      <div class="guide-item">
        <div class="step">03</div>
        <h3>获取本地安装包</h3>
        <ul>
          <li>本地安装包为 <code>.app</code> 后缀（ZIP 格式，内含已签名的 HAP 与安装清单 manifest）。</li>
          <li>建议直接在本页下载安装包，优先使用 AtomGit 直链；请勿安装来源不明的安装包。</li>
          <li>目前本地安装仅支持 <code>.app</code> 安装包，<code>.exe</code>、<code>.apk</code>、<code>.ipa</code> 等格式暂不支持。</li>
        </ul>
      </div>
      <div class="guide-item">
        <div class="step">04</div>
        <h3>使用应用市场安装</h3>
        <ul>
          <li>双击 <code>.app</code> 安装包即可拉起应用市场安装器，按提示完成安装。</li>
          <li>安装器会校验安装包的整包签名与开发者证书（DeveloperID），确认提示的应用信息与包名无误后再继续。</li>
          <li>安装前系统会进行安全识别，查验开发者、应用合法性、病毒等；若检测为恶意应用，为保障设备安全将阻止安装。</li>
          <li>若提示「外部来源程序安装」未开启，回到第 02 步打开本地安装开关后重试。</li>
          <li>目前本地安装应用与上架应用不允许相互覆盖安装：如遇冲突，先卸载已安装的应用再重新安装。</li>
        </ul>
      </div>
      <div class="guide-item">
        <div class="step">05</div>
        <h3>验证与更新</h3>
        <ul>
          <li>安装完成后，在桌面或应用列表中找到应用图标，启动并确认功能正常。</li>
          <li>出现无法识别、安装失败或提示安装错误时：先确认本地安装开关已开启；若仍失败，可向应用开发者反馈问题和诉求。</li>
        </ul>
      </div>
      <div class="guide-item">
        <div class="step">06</div>
        <h3>卸载应用</h3>
        <ul>
          <li>本地安装应用的卸载方式与应用市场安装的应用一致，无需额外操作。</li>
          <li>在桌面或应用列表中找到应用图标，右键选择「卸载」，或在「设置 → 应用」中找到对应应用进行卸载。</li>
          <li>卸载会移除应用本体；如应用产生了用户数据，请按提示确认是否一并删除。</li>
        </ul>
      </div>
    </div>
    <div class="faq">
      <h2>常见问题</h2>
      <details>
        <summary>为什么有些应用显示「暂未提供安装包」？</summary>
        <p>这些应用当前仅作项目资料收录与官方链接展示，尚未提供可侧载的 HarmonyOS PC 安装包；本页不作上线时间承诺。</p>
      </details>
      <details>
        <summary>AtomGit 下载和 GitHub 镜像有什么区别？</summary>
        <p>两者内容一致。AtomGit 直接提供可双击安装的 <code>.app</code>；GitHub Release 不允许直接上传 <code>.app</code> 扩展名，因此镜像提供 <code>-app.tar.xz</code> 压缩包，解压后双击其中的 <code>.app</code> 即可。</p>
      </details>
      <details>
        <summary>「最近更新」「最多下载」「最新发布」是怎么排序的？</summary>
        <p>「最近更新」按当前安装包最近一次更新或重新打包的时间排序；「最新发布」按当前版本首次发布的时间排序，同一版本的重打包不会改变它的版本发布时间；「最多下载」按本站累计下载点击次数排序，次数相同时优先显示最近更新的应用。排序可以叠加分类筛选与关键词搜索；切到排序视图时不展示暂无安装包的条目。</p>
      </details>
{_download_faq_html()}
      <details>
        <summary>这些应用是华为或各原厂官方应用吗？</summary>
        <p>不是。Harmonybrew 为个人/社区维护的第三方索引站，与华为、Homebrew 及各应用原厂均无隶属、合作或官方授权关系。标注「兼容层」的应用不包含原厂安装包，需用户自行从官方渠道获取；开源项目移植为社区非官方构建。</p>
      </details>
      <details>
        <summary>本站与 hmapp.atomgit.com（鸿蒙 PC 开源软件索引）是什么关系？</summary>
        <p>两者是相互独立的第三方社区站点，彼此无隶属或合作关系，也都不是华为官方站点。hmapp.atomgit.com 以社区投稿收录为主，汇集具备公开仓库与开源许可证的鸿蒙 PC 应用和游戏（含课程实践项目），安装包由投稿者提供；本站的工具软件则通过 <a href="https://github.com/social4hyq/homebrew-core" target="_blank" rel="noopener noreferrer">social4hyq/homebrew-core</a> 仓库移植——在其中维护 Formula 配方与移植补丁，经构建和签名后提供安装包，此外还提供自研配套应用与兼容层外壳（不含原厂安装包）。两边同名应用的移植改动、版本节奏和签名证书可能不同，建议固定在一个渠道下载更新；如遇安装冲突，先备份数据并卸载旧包。想找更多社区收录的开源应用和游戏，可访问 <a href="https://hmapp.atomgit.com/" target="_blank" rel="noopener noreferrer">鸿蒙 PC 开源软件索引</a>（外部独立站点）。</p>
      </details>
      <details>
        <summary>双击 .app 没反应或安装失败怎么办？</summary>
        <p>请按顺序检查：① 系统版本是否 ≥ {esc(MIN_OS_VERSION)}；② 应用市场版本是否 ≥ {esc(MIN_APP_GALLERY_VERSION)}（两项缺一不可）；③ 是否已开启「设置 → 隐私和安全 → 高级 → 允许非应用市场的应用」。版本或开关不满足时，升级/开启后重新下载双击安装。</p>
      </details>
      <details>
        <summary>安装时出现安全风险提示怎么办？</summary>
        <p>请先确认安装包版本门槛与本地安装开关已满足，再核对页面 SHA-256、安装器显示的开发者信息与官方链接；确认来源可信后自行决定是否继续，并自行承担侧载风险。</p>
      </details>
      <details>
        <summary>如何反馈问题或申请下架？</summary>
        <p>请通过 <a href="https://github.com/social4hyq/homebrew-core/issues">GitHub Issues</a> 联系我们；如您是版权或商标权利人并认为收录内容、名称、图标或下载包存在不当之处，请附上具体页面与权利证明，核实后我们会尽快调整或下架。</p>
      </details>
      <p class="muted">以上流程以设备实际界面或官方说明为准。本页不提供破解工具、签名代办或商业闭源安装包托管；HarmonyOS、OpenHarmony、Homebrew、Google、Gemini、OpenAI、ChatGPT、Anthropic、Claude、Obsidian、Microsoft、Visual Studio Code 及其他第三方产品名称与商标均归各自权利人所有。</p>
    </div>
  </section>

  <footer>
    {_analytics_footer_note()}<p>本页不提供破解工具、签名代办或商业闭源安装包托管。页面提及的 HarmonyOS、OpenHarmony、Homebrew、Google、Gemini、OpenAI、ChatGPT、Anthropic、Claude、Obsidian、Microsoft、Visual Studio Code 及其他第三方产品名称与商标均归各自权利人所有，此处仅作兼容性与事实性说明用途。</p>
    <p><strong>异议与下架联系：</strong>如您是相关软件的版权或商标权利人，认为本页收录内容、图标、名称或下载包存在不当之处，请通过 <a href="https://github.com/social4hyq/homebrew-core/issues">GitHub Issues</a> 告知，核实后我们将尽快调整或下架。</p>
    <p><strong>签名与校验：</strong>本站 <code>.app</code> 包由独立开发者个人证书签名，未经应用市场审核上架。安装前建议核对页尾 <a href="SHA256SUMS">SHA256SUMS</a> 与安装器显示的开发者信息；如系统提示安全风险，请仅在充分确认来源可信且自担风险的前提下操作。</p>
    <p>生成时间：{esc(catalog["generated_at"])} ·
    <a href="index.json">index.json</a> ·
    <a href="SHA256SUMS">SHA256SUMS</a> ·
    <a href="https://github.com/social4hyq/homebrew-core/blob/main/docs/desktop-apps/THIRD_PARTY_NOTICES.md">第三方声明与图标来源</a> ·
    仓库：<a href="https://github.com/social4hyq/homebrew-core">GitHub</a> / <a href="https://atomgit.com/social4hyq/homebrew-core">AtomGit</a><br>
    相关站点：<a href="https://hmapp.atomgit.com/" target="_blank" rel="noopener noreferrer">鸿蒙 PC 开源软件索引</a>（独立第三方站点）</p>
  </footer>
</main>
<script>{INDEX_JS}{COPY_JS}</script>
{_download_track_html()}
{_analytics_html()}
</body>
</html>
"""

def render_detail(app, catalog):
    esc = html.escape
    name = app["name"]
    badges = [f'<span class="badge">{esc(_category_label(app.get("category") or ""))}</span>']
    if app.get("compat"):
        badges.append(f'<span class="badge compat">{esc(app["compat"])}</span>')
    if app.get("category") == "oss":
        badges.append('<span class="badge unofficial">非官方社区移植</span>')
    if app["available"]:
        badges.append(f'<span class="badge">{esc(_version_badge(app))}</span>')
    else:
        badges.append('<span class="badge pending">暂未提供安装包</span>')

    feature_items = "".join(f"<li>{esc(item)}</li>" for item in app.get("features") or [])
    features_html = ""
    if feature_items:
        features_html = f'<section class="section"><h2>功能与说明</h2><ul class="features">{feature_items}</ul></section>'

    notices_url = f"https://github.com/{REPO}/blob/main/{CONTENT_DIR}/THIRD_PARTY_NOTICES.md"
    source_rows = [
        f'<dt>许可证 / 说明</dt><dd>{esc(app.get("license") or "")}</dd>',
    ]
    if app.get("homepage"):
        source_rows.append(
            f'<dt>官方链接</dt><dd><a href="{esc(app["homepage"], quote=True)}" target="_blank" rel="noopener noreferrer">{esc(app["homepage"])}</a></dd>'
        )
    if app.get("formula_url"):
        source_rows.append(
            f'<dt>构建配方</dt><dd><a href="{esc(app["formula_url"], quote=True)}" target="_blank" rel="noopener noreferrer">Formula 文件</a></dd>'
        )
    if app.get("patches_url"):
        source_rows.append(
            f'<dt>移植补丁</dt><dd><a href="{esc(app["patches_url"], quote=True)}" target="_blank" rel="noopener noreferrer">Patches 目录</a></dd>'
        )
    icon_links = []
    if app.get("icon_source_url"):
        icon_links.append(f'<a href="{esc(app["icon_source_url"], quote=True)}" target="_blank" rel="noopener noreferrer">图标源文件</a>')
    if app.get("icon_terms_url"):
        icon_links.append(f'<a href="{esc(app["icon_terms_url"], quote=True)}" target="_blank" rel="noopener noreferrer">许可 / 品牌条款</a>')
    icon_value = esc(app.get("icon_terms") or "")
    if icon_links:
        icon_value += ("；" if icon_value else "") + " / ".join(icon_links)
    if icon_value:
        source_rows.append(f'<dt>图标来源与条款</dt><dd>{icon_value}</dd>')
    source_rows.append(
        f'<dt>第三方声明</dt><dd><a href="{esc(notices_url, quote=True)}" target="_blank" rel="noopener noreferrer">THIRD_PARTY_NOTICES.md</a></dd>'
    )
    source_html = f"""
    <section class="section panel" id="source">
      <h2>许可证与源码</h2>
      <dl class="meta-grid">{''.join(source_rows)}</dl>
      <p class="muted">开源项目由社区非官方构建；如应用包内含其他组件，以对应许可证原文为准。构建与适配改动见本仓库对应 Formula / Patches。</p>
    </section>"""

    if app["available"]:
        note_html = ""
        if app.get("install_note"):
            note_html = f'<div class="note">{esc(app["install_note"])}</div>'
        github_row = ""
        if app.get("github_file") and app.get("github_file") != app.get("file"):
            github_row = (
                f'<dt>GitHub 镜像文件</dt><dd class="mono">{esc(app["github_file"])}</dd>'
            )
        download_count_row = ""
        if app.get("download_count") is not None:
            download_count_row = (
                f'<dt>累计下载</dt><dd data-dl-detail-count="{esc(app["formula"], quote=True)}">'
                f'<strong>{app["download_count"]:,}</strong> 次'
                f'（AtomGit {app.get("download_atomgit", 0):,} · GitHub 镜像 {app.get("download_github", 0):,}）</dd>'
            )
        download_html = f"""
    {_sideload_requirements_block(guide_href="../index.html#install-guide")}
    <section class="section panel" id="download">
      <h2>下载与安装</h2>
      {note_html}
      <div class="download-buttons">{_download_buttons(app, detail=True)}</div>
      <dl class="meta-grid">
        <dt>版本</dt><dd>{esc(_version_badge(app))}</dd>
        {download_count_row}
        <dt>侧载最低系统版本</dt><dd><strong>{esc(MIN_OS_VERSION)}</strong> 及以上</dd>
        <dt>侧载最低应用市场版本</dt><dd><strong>{esc(MIN_APP_GALLERY_VERSION)}</strong> 及以上</dd>
        <dt>安装包</dt><dd class="mono">{esc(app.get("file") or "")}</dd>
        {github_row}
        <dt>大小</dt><dd>{esc(format_size(app.get("size")))}</dd>
        <dt>版本首次发布</dt><dd>{esc((app.get("version_published_at") or app.get("published_at") or "")[:10])}</dd>
        <dt>最近更新</dt><dd>{esc((app.get("published_at") or "")[:10])}</dd>
        <dt>Bundle ID</dt><dd class="mono">{esc(app.get("bundle_id") or "")}</dd>
      </dl>
      <div class="hash-row">
        <code class="hash">{esc(app.get("sha256") or "")}</code>
        <button class="copy" data-hash="{esc(app.get("sha256") or "", quote=True)}">复制 SHA-256</button>
      </div>
      <p class="muted">安装步骤：确认上述两项版本均达标并开启「允许非应用市场的应用」后，下载 <code>.app</code> 直接双击，在应用市场安装器中确认应用信息并继续安装。
      完整流程见 <a href="../index.html#install-guide">本地安装与运行指南</a>。</p>
      <p class="muted">签名提示：本站 <code>.app</code> 由独立开发者个人证书签名，未经应用市场审核上架；安装前请核对 SHA-256 与安装器显示的开发者信息，并自行评估侧载风险。</p>
    </section>"""
    else:
        download_html = """
    <section class="section panel" id="download">
      <h2>下载与安装</h2>
      <div class="note">该应用当前暂未提供可侧载的 HarmonyOS PC 安装包，页面仅作资料收录与官方链接展示；本页不作上线时间承诺。</div>
    </section>"""

    official_html = _official_link(app)
    return f"""<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>{esc(name)} · 鸿蒙 PC 开发者工具与桌面应用</title>
{_favicon_links(prefix="../")}
  <style>{BASE_CSS}</style>
</head>
<body>
<main>
  <a class="back" href="../index.html">← 返回全部应用</a>
  <header class="detail-head">
    {_icon_html(app, detail=True)}
    <div class="detail-title">
      <h1>{esc(name)}</h1>
      <div class="badges">{''.join(badges)}</div>
      <p>{esc(app.get("description") or "")}</p>
      <div class="detail-actions">{official_html}</div>
    </div>
  </header>
  {features_html}
  {source_html}
  {download_html}
  <footer>
    <a href="../index.html">开发者工具与桌面应用</a> ·
    Formula：<span class="mono">{esc(app["formula"])}</span> ·
    生成时间：{esc(catalog["generated_at"])}
  </footer>
</main>
<script>{COPY_JS}</script>
{_download_track_html()}
{_analytics_html()}
</body>
</html>
"""

def cmd_index(args):
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""
    root = Path(args.root).resolve()
    formulas = discover_formulas(root)
    docs = fetch_metadata_docs(args.repo, token)
    download_stats = fetch_download_stats(DOWNLOAD_COUNTER_BASE_URL)
    if download_stats is None and DOWNLOAD_COUNTER_BASE_URL:
        download_stats = _fallback_previous_download_stats()
    catalog = build_catalog(docs, formulas, download_stats=download_stats)
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "index.json").write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n")
    (out_dir / "index.html").write_text(render_index(catalog), encoding="utf-8")
    apps_dir = out_dir / "apps"
    apps_dir.mkdir(exist_ok=True)
    for app in catalog["apps"]:
        (apps_dir / f"{app['formula']}.html").write_text(render_detail(app, catalog), encoding="utf-8")
    assets_src = root / CONTENT_DIR / "assets"
    if assets_src.is_dir():
        shutil.copytree(assets_src, out_dir / "assets" / "desktop-apps", dirs_exist_ok=True)
    checksums = [
        f"{app['sha256']}  {app['file']}"
        for app in catalog["apps"]
        if app["available"] and app.get("sha256") and app.get("file")
    ]
    (out_dir / "SHA256SUMS").write_text("\n".join(checksums) + ("\n" if checksums else ""))
    print(f"wrote {out_dir}/index.html ({sum(1 for a in catalog['apps'] if a['available'])} available, "
          f"{sum(1 for a in catalog['apps'] if not a['available'])} unavailable)")


def catalog_changed(local_catalog, live_text):
    if not live_text:
        return True
    try:
        live_catalog = json.loads(live_text)
    except ValueError:
        return True
    if not isinstance(live_catalog, dict):
        return True
    def _body(cat):
        body = {k: v for k, v in cat.items() if k != "generated_at"}
        apps = body.get("apps")
        if isinstance(apps, list):
            body["apps"] = [
                {k: v for k, v in item.items() if k not in ("download_count", "download_atomgit", "download_github")}
                if isinstance(item, dict) else item
                for item in apps
            ]
        return body

    return _body(local_catalog) != _body(live_catalog)


def cmd_changed(args):
    local_catalog = json.loads(Path(args.catalog).read_text(encoding="utf-8"))
    live_text = None
    try:
        req = urllib.request.Request(args.live_url, headers={
            "User-Agent": "harmonybrew-desktop-downloads",
            "Cache-Control": "no-cache",
        })
        with urllib.request.urlopen(req, timeout=30) as resp:
            if resp.status == 200:
                live_text = resp.read().decode("utf-8")
    except (urllib.error.URLError, OSError) as exc:
        print(f"live index.json fetch failed ({exc}); deploying", file=sys.stderr)
    changed = catalog_changed(local_catalog, live_text)
    print("catalog changed; deploying" if changed else "catalog unchanged; skipping deploy",
          file=sys.stderr)
    print(f"changed={'true' if changed else 'false'}")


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

    changed = sub.add_parser("changed", help="check whether catalog differs from the live index.json")
    changed.add_argument("--catalog", required=True)
    changed.add_argument("--live-url", required=True)
    changed.set_defaults(func=cmd_changed)

    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
