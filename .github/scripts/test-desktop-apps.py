#!/usr/bin/env python3
"""Unit tests for desktop_apps.py (no network, tiny temp files)."""
import importlib.util
import json
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("desktop_apps", HERE / "desktop_apps.py")
desktop_apps = importlib.util.module_from_spec(spec)
spec.loader.exec_module(desktop_apps)


def test_canonical_names():
    inner, archive, meta = desktop_apps.canonical_names("codex-desktop", "26.1209.41427")
    assert inner == "codex-desktop-26.1209.41427.app"
    assert archive == "codex-desktop-26.1209.41427.app"
    assert meta == "codex-desktop-26.1209.41427.app.json"


def test_bundle_writes_archive_and_metadata():
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        app = tmp / "Hybrora GPT-1.2.3.app"
        app.write_bytes(b"fake-app-bytes")
        report = tmp / "report.json"
        report.write_text(json.dumps({
            "version_name": "1.2.3",
            "version_code": 10203,
            "bundle_id": "com.example.gpt",
            "manifest": {"apps": [{"minAPIVersion": "12"}]},
        }))
        spec = tmp / "app-package.json"
        spec.write_text(json.dumps({"id": "Display Name"}))
        out = tmp / "out"
        result = subprocess.run([
            sys.executable, "-I", str(HERE / "desktop_apps.py"), "bundle",
            "--formula", "demo-desktop",
            "--app", str(app),
            "--report", str(report),
            "--spec", str(spec),
            "--out-dir", str(out),
            "--atomgit-tag", "demo-desktop-v1.2.3-r4",
            "--github-tag", "demo-desktop-v1.2.3",
            "--github-file", "demo-desktop-1.2.3-app.tar.xz",
        ], check=True, capture_output=True, text=True)
        data = json.loads(result.stdout)
        assert data["formula"] == "demo-desktop"
        archive = out / "demo-desktop-1.2.3.app"
        meta_path = out / "demo-desktop-1.2.3.app.json"
        assert archive.is_file() and meta_path.is_file()
        assert archive.read_bytes() == app.read_bytes()
        assert data["sha256"] == desktop_apps.sha256_file(archive)
        meta = json.loads(meta_path.read_text())
        assert meta["name"] == "Display Name"
        assert meta["bundle_id"] == "com.example.gpt"
        assert meta["version_code"] == 10203
        assert meta["api"] == "12"
        assert meta["file"] == "demo-desktop-1.2.3.app"
        assert meta["github_file"] == "demo-desktop-1.2.3-app.tar.xz"
        assert meta["atomgit_url"].endswith(
            "/releases/download/demo-desktop-v1.2.3-r4/demo-desktop-1.2.3.app")
        assert meta["github_url"].endswith(
            "/releases/download/demo-desktop-v1.2.3/demo-desktop-1.2.3-app.tar.xz")


def test_build_catalog_and_html():
    formulas = {
        "alpha-desktop": {
            "formula": "alpha-desktop", "name": "Alpha", "category": "compat",
            "compat": "非官方兼容层 · 兼容 Alpha", "description": "应用说明 Alpha <demo>",
            "homepage": "https://alpha.example/", "homepage_label": "官方网站",
            "features": ["特性一", "特性二"], "install_note": "首次启动需导入官方组件。",
            "license": "仅兼容层；原厂软件为闭源商业软件",
            "formula_url": "https://github.example/Formula/a/alpha-desktop.rb",
            "patches_url": "https://github.example/Patches/alpha-desktop",
            "icon": "assets/desktop-apps/alpha-desktop/icon.png",
            "icon_source_url": "https://github.example/icon.png",
            "icon_terms": "测试原创图标",
            "icon_terms_url": "https://github.example/icon-license",
            "bundle_id": "com.example.alpha", "has_spec": True,
        },
        "beta-desktop": {
            "formula": "beta-desktop", "name": "Beta <untouched>", "category": "oss",
            "description": "应用说明 Beta", "homepage": "https://beta.example/",
            "homepage_label": "官方仓库", "features": ["Beta 特性"],
            "license": "MIT（详见上游仓库 LICENSE）",
            "formula_url": "https://github.example/Formula/b/beta-desktop.rb",
            "patches_url": "",
            "icon": "assets/desktop-apps/beta-desktop/icon.png",
            "has_spec": False,
        },
    }
    docs = [
        {
            "schema_version": 1, "formula": "alpha-desktop", "name": "Alpha",
            "version": "1.0.0", "version_code": 10000, "bundle_id": "com.example.alpha",
            "file": "alpha-desktop-1.0.0.app", "size": 2048, "sha256": "aa" * 32,
            "published_at": "2026-12-10T00:00:00Z",
            "atomgit_url": "https://atomgit.example/alpha.app",
            "github_url": "https://github.example/alpha.app",
        },
        {
            "schema_version": 1, "formula": "alpha-desktop", "name": "Alpha",
            "version": "1.0.1", "version_code": 10001, "bundle_id": "com.example.alpha",
            "file": "alpha-desktop-1.0.1.app", "github_file": "alpha-desktop-1.0.1-app.tar.xz",
            "size": 4096, "sha256": "bb" * 32,
            "published_at": "2026-12-11T00:00:00Z",
            "atomgit_url": "https://atomgit.example/alpha-new.app",
            "github_url": "https://github.example/alpha-new-app.tar.xz",
        },
    ]
    catalog = desktop_apps.build_catalog(docs, formulas)
    alpha = next(a for a in catalog["apps"] if a["formula"] == "alpha-desktop")
    beta = next(a for a in catalog["apps"] if a["formula"] == "beta-desktop")
    assert alpha["version"] == "1.0.1" and alpha["available"] is True
    assert beta["available"] is False
    page = desktop_apps.render_index(catalog)
    assert "alpha-desktop-1.0.1.app" in page or "alpha-new.app" in page
    assert "assets/desktop-apps/alpha-desktop/icon.png" in page
    assert 'class="hero-logo"' in page and "leaf-front-wrap" in page
    assert "assets/desktop-apps/brand/favicon.svg" in page
    assert "assets/desktop-apps/brand/apple-touch-icon.png" in page
    assert "Beta &lt;untouched&gt;" in page
    assert "https://alpha.example/" in page and "https://beta.example/" in page
    assert '>下载</a>' in page and "暂未提供安装包" in page
    assert "非官方兼容层 · 兼容 Alpha" in page and "适配上游版本" in page
    assert "非官方社区项目说明" in page
    assert "非官方兼容层（不含原厂安装包）" in page
    assert "暂未提供安装包" in page
    assert "本地安装与运行指南" in page and "允许非应用市场的应用" in page
    assert "id=\"sideload-requirements\"" in page
    assert "侧载安装前必查" in page and "缺一不可" in page
    assert desktop_apps.MIN_OS_VERSION in page and desktop_apps.MIN_APP_GALLERY_VERSION in page
    assert "sideload-mini" not in page and "侧载需系统 ≥" not in page
    assert "apps/alpha-desktop.html" in page and "apps/beta-desktop.html" in page
    assert 'class="card-links"' not in page
    cards_html = page.split('<article class="card')[1:]
    assert len(cards_html) == 2
    for chunk in cards_html:
        card = chunk.split("</article>", 1)[0]
        assert card.count(">查看详情</a>") == 1
        assert card.count('class="actions"') == 1
        assert card.count('>官方网站 ↗</a>') + card.count('>官方仓库 ↗</a>') == 1
        assert card.index('class="actions"') > card.index("desc")
        assert "侧载需系统" not in card and "sideload-requirements" not in card
        assert '<span class="badge alpha"' in card
        assert card.index('class="badge alpha"') > card.index("</h3>")
        assert card.index('class="badge alpha"') < card.index('class="desc"')
    assert desktop_apps._alpha_badge({"formula": "herdr-app-desktop"}) == ""
    herdr_catalog = {
        "schema_version": 1,
        "generated_at": catalog["generated_at"],
        "apps": [dict(catalog["apps"][0], formula="herdr-app-desktop", name="Herdr",
                      detail_url="apps/herdr-app-desktop.html")],
    }
    herdr_page = desktop_apps.render_index(herdr_catalog)
    herdr_card = herdr_page.split('<article class="card', 1)[1].split("</article>", 1)[0]
    assert "<h3>Herdr</h3>" in herdr_card
    assert 'class="badge alpha"' not in herdr_card

    alpha_page = desktop_apps.render_detail(alpha, catalog)
    assert "应用说明 Alpha &lt;demo&gt;" in alpha_page
    assert "../assets/desktop-apps/alpha-desktop/icon.png" in alpha_page
    assert "../assets/desktop-apps/brand/favicon.svg" in alpha_page
    assert "../assets/desktop-apps/brand/apple-touch-icon.png" in alpha_page
    assert "https://alpha.example/" in alpha_page
    assert "AtomGit 下载 .app" in alpha_page
    assert "alpha-desktop-1.0.1-app.tar.xz" in alpha_page
    assert "首次启动需导入官方组件" in alpha_page
    assert "特性一" in alpha_page
    assert "许可证与源码" in alpha_page
    assert "https://github.example/Formula/a/alpha-desktop.rb" in alpha_page
    assert "https://github.example/Patches/alpha-desktop" in alpha_page
    assert "THIRD_PARTY_NOTICES.md" in alpha_page
    assert "签名提示" in alpha_page
    assert "图标来源与条款" in alpha_page
    assert "../index.html#install-guide" in alpha_page
    assert "侧载安装前必查" in alpha_page and desktop_apps.MIN_OS_VERSION in alpha_page
    assert desktop_apps.MIN_APP_GALLERY_VERSION in alpha_page
    original_cf_token = desktop_apps.CLOUDFLARE_BEACON_TOKEN
    try:
        desktop_apps.CLOUDFLARE_BEACON_TOKEN = ""
        untracked_index = desktop_apps.render_index(catalog)
        untracked_detail = desktop_apps.render_detail(alpha, catalog)
        assert "beacon.min.js" not in untracked_index and "beacon.min.js" not in untracked_detail
        assert "用于了解页面访问量与来源" not in untracked_index
        desktop_apps.CLOUDFLARE_BEACON_TOKEN = "0123456789abcdef0123456789abcdef"
        tracked_index = desktop_apps.render_index(catalog)
        tracked_detail = desktop_apps.render_detail(alpha, catalog)
        for tracked in (tracked_index, tracked_detail):
            assert "static.cloudflareinsights.com/beacon.min.js" in tracked
            assert "0123456789abcdef0123456789abcdef" in tracked
        assert "用于了解页面访问量与来源" in tracked_index
        assert "用于了解页面访问量与来源" not in tracked_detail
    finally:
        desktop_apps.CLOUDFLARE_BEACON_TOKEN = original_cf_token

    beta_page = desktop_apps.render_detail(beta, catalog)
    assert "侧载安装前必查" not in beta_page
    assert "暂未提供安装包" in beta_page
    assert "非官方社区移植" in beta_page
    assert "侧载需系统 ≥" not in beta_page
    assert "https://beta.example/" in beta_page
    assert "应用说明 Beta" in beta_page
    assert "MIT" in beta_page
    assert "AtomGit 下载 .app" not in beta_page


def test_download_counter_display():
    formulas = {
        "alpha-desktop": {"formula": "alpha-desktop", "name": "Alpha", "category": "oss", "description": "d", "features": [], "has_spec": True},
        "beta-desktop": {"formula": "beta-desktop", "name": "Beta", "category": "oss", "description": "d2", "features": [], "has_spec": True},
    }
    docs = [{
        "schema_version": 1, "formula": "alpha-desktop", "name": "Alpha", "version": "1.0.0",
        "version_code": 1, "bundle_id": "com.example.a", "file": "alpha.app", "size": 1,
        "sha256": "aa" * 32, "published_at": "2026-12-10T00:00:00Z",
        "atomgit_url": "https://atomgit.example/alpha.app",
        "github_url": "https://github.example/alpha-app.tar.xz",
        "github_file": "alpha-app.tar.xz",
    }]
    stats = {"alpha-desktop": {"total": 1234, "atomgit": 1200, "github": 34}}
    original_base = desktop_apps.DOWNLOAD_COUNTER_BASE_URL
    try:
        desktop_apps.DOWNLOAD_COUNTER_BASE_URL = ""
        plain = desktop_apps.render_index(desktop_apps.build_catalog(docs, formulas, download_stats=stats))
        assert "data-dl-app" not in plain and 'class="dl-count' not in plain
        assert "/hit" not in plain and "页面上的「下载次数」是怎么统计的？" not in plain

        desktop_apps.DOWNLOAD_COUNTER_BASE_URL = "https://counter.example.workers.dev"
        catalog = desktop_apps.build_catalog(docs, formulas, download_stats=stats)
        page = desktop_apps.render_index(catalog)
        alpha_chunk = page.split('data-search=')[1].split('</article>', 1)[0]
        beta_chunk = page.split('data-search=')[2].split('</article>', 1)[0]
        assert 'data-dl-app="alpha-desktop"' in alpha_chunk and 'data-dl-src="atomgit"' in alpha_chunk
        assert 'href="https://atomgit.example/alpha.app"' in alpha_chunk
        assert '↓ 下载 <strong>1,234</strong> 次' in alpha_chunk
        assert 'class="dl-count' not in beta_chunk and "data-dl-app" not in beta_chunk
        assert "https://counter.example.workers.dev" in page and "/hit" in page
        assert 'data-dl-count-for="alpha-desktop"' in alpha_chunk
        assert "/stats.json" in page and "visibilitychange" in page
        assert "页面上的「下载次数」是怎么统计的？" in page

        alpha_page = desktop_apps.render_detail(catalog["apps"][0], catalog)
        assert "<dt>累计下载</dt>" in alpha_page and "1,234" in alpha_page
        assert 'data-dl-detail-count="alpha-desktop"' in alpha_page
        assert "AtomGit 1,200" in alpha_page and "GitHub 镜像 34" in alpha_page
        assert 'data-dl-src="github"' in alpha_page
        assert 'href="https://atomgit.example/alpha.app"' in alpha_page
        assert "https://counter.example.workers.dev" in alpha_page

        zero_catalog = desktop_apps.build_catalog(docs, formulas, download_stats={})
        assert "↓ 下载 <strong>0</strong> 次" in desktop_apps.render_index(zero_catalog)
    finally:
        desktop_apps.DOWNLOAD_COUNTER_BASE_URL = original_base

    class FakeResp:
        def __init__(self, body):
            self.body = body
        def __enter__(self):
            return self
        def __exit__(self, *args):
            return False
        def read(self):
            return self.body

    with mock.patch("urllib.request.urlopen", return_value=FakeResp(json.dumps({"apps": stats}).encode())):
        assert desktop_apps.fetch_download_stats("https://counter.example.workers.dev/") == stats
    with mock.patch("urllib.request.urlopen", return_value=FakeResp(b"not json")), \
            mock.patch("time.sleep"):
        assert desktop_apps.fetch_download_stats("https://counter.example.workers.dev", retries=1) is None
    assert desktop_apps.fetch_download_stats("") is None


def test_repo_content_catalog():
    root = HERE.parents[1]
    formulas = desktop_apps.discover_formulas(root)
    assert len(formulas) == 25, len(formulas)
    for formula, info in formulas.items():
        assert info["has_content"], f"{formula} missing content entry"
        assert info["description"], f"{formula} missing description"
        assert info["homepage"], f"{formula} missing homepage"
        assert info["icon"], f"{formula} missing icon"
        asset_dir = root / desktop_apps.CONTENT_DIR / "assets" / formula
        present = [fn for fn in ("icon.svg", "icon.png") if (asset_dir / fn).is_file()]
        assert present == [Path(info["icon"]).name], (formula, present)
        if present[0].endswith(".svg"):
            root_tag = ET.parse(asset_dir / present[0]).getroot()
            assert not list(root_tag.iter("{http://www.w3.org/2000/svg}text")), formula
        assert info["icon_source_url"], f"{formula} missing icon source"
        assert info["icon_terms"], f"{formula} missing icon terms"
        assert info["icon_terms_url"], f"{formula} missing icon terms URL"
    assert formulas["codex-desktop"]["name"] == "Hybrora GPT"
    assert "ChatGPT" in formulas["codex-desktop"]["compat"]
    assert formulas["claude-code-desktop"]["name"] == "Hybrora CC"
    assert formulas["antigravity-desktop"]["name"] == "Hybrora AGY"
    assert formulas["obsidian-desktop"]["name"] == "Hybrora OBN"
    assert formulas["codex-desktop"]["category"] == "compat"
    assert formulas["brewui-desktop"]["category"] == "self"
    assert formulas["bruno-desktop"]["category"] == "oss"
    assert formulas["ghostty-desktop"]["category"] == "oss"
    assert formulas["ghostty-desktop"]["homepage"].startswith("https://")
    assert formulas["deepseek-harness-desktop"]["name"] == "DSH 社区桌面版"
    assert formulas["deepseek-harness-desktop"]["icon"].endswith("icon.svg")
    assert formulas["t3-code-desktop"]["name"] == "社区桌面版（基于 T3 Code）"
    assert formulas["t3-code-desktop"]["icon"].endswith("icon.svg")
    assert formulas["zcode-desktop"]["icon"].endswith("icon.svg")
    for formula in ("antigravity-desktop", "claude-code-desktop", "codex-desktop", "obsidian-desktop"):
        assert "官方 Logo" in formulas[formula]["icon_terms"], formula
    assert "CC BY-SA 4.0" in formulas["bruno-desktop"]["icon_terms"]
    assert "zed.dev/brand" in formulas["zed-desktop"]["icon_terms_url"]
    assert all(info["license"] for info in formulas.values())
    assert all(info["formula_url"] for info in formulas.values())
    assert (root / "docs" / "desktop-apps" / "THIRD_PARTY_NOTICES.md").is_file()


def test_version_selection_and_ranking():
    assert "0.4.0-rc.1" in desktop_apps._formula_version_candidates(
        'url "https://github.com/deepseek-ai/deepseek-harness/archive/refs/tags/dsh-v0.4.0-rc.1.tar.gz"\n'
    )
    assert "1.9.7" in desktop_apps._formula_version_candidates(
        'url "https://github.com/mg-chao/snow-shot/archive/refs/tags/v1.9.7_snow-shot.tar.gz"\n'
    )
    assert "2.43.1" in desktop_apps._formula_version_candidates(
        'url "https://storage.googleapis.com/antigravity-public/antigravity-hub/2.43.1-4643048328658944/linux-arm/Antigravity.tar.gz"\n'
    )
    assert "1.16.2" in desktop_apps._formula_version_candidates(
        'url "https://github.com/obsidianmd/obsidian-releases/releases/download/v1.16.2/obsidian-1.16.2.asar.gz"\n'
    )

    formulas = {
        "alpha-desktop": {"formula": "alpha-desktop", "name": "Alpha", "category": "oss",
                          "description": "a", "version_candidates": ["2.0.0"]},
        "beta-desktop": {"formula": "beta-desktop", "name": "Beta", "category": "oss",
                         "description": "b", "version_candidates": ["3.0.0"]},
    }
    docs = [
        {
            "schema_version": 1, "formula": "alpha-desktop", "version": "1.9.0",
            "published_at": "2026-12-26T00:00:00Z", "version_published_at": "2026-12-01T00:00:00Z",
        },
        {
            "schema_version": 1, "formula": "alpha-desktop", "version": "2.0.0",
            "published_at": "2026-12-24T00:00:00Z",
        },
        {
            "schema_version": 1, "formula": "beta-desktop", "version": "1.0.0",
            "published_at": "2026-12-10T00:00:00Z", "version_published_at": "2026-12-09T00:00:00Z",
        },
    ]
    catalog = desktop_apps.build_catalog(docs, formulas)
    alpha = next(a for a in catalog["apps"] if a["formula"] == "alpha-desktop")
    beta = next(a for a in catalog["apps"] if a["formula"] == "beta-desktop")
    # Current version sidecar wins even when an older version sidecar was repackaged later.
    assert alpha["version"] == "2.0.0" and alpha["published_at"] == "2026-12-24T00:00:00Z"
    assert alpha["version_published_at"] == "2026-12-24T00:00:00Z"
    # Missing preferred version sidecar falls back to the latest published package.
    assert beta["version"] == "1.0.0" and beta["version_published_at"] == "2026-12-09T00:00:00Z"

    ranked_docs = [
        {"formula": "a", "name": "Beta", "published_at": "2026-12-26T00:00:00Z",
         "version_published_at": "2026-12-20T00:00:00Z", "download_count": 5},
        {"formula": "b", "name": "Alpha", "published_at": "2026-12-24T00:00:00Z",
         "version_published_at": "2026-12-25T00:00:00Z", "download_count": 5},
        {"formula": "c", "name": "Gamma", "published_at": "2026-12-25T00:00:00Z",
         "version_published_at": "2026-12-15T00:00:00Z", "download_count": 12},
    ]
    assert [a["formula"] for a in desktop_apps.rank_apps(ranked_docs, "recent")] == ["a", "c", "b"]
    assert [a["formula"] for a in desktop_apps.rank_apps(ranked_docs, "release")] == ["b", "a", "c"]
    assert [a["formula"] for a in desktop_apps.rank_apps(ranked_docs, "popular")] == ["c", "a", "b"]
    assert [a["formula"] for a in desktop_apps.rank_apps(ranked_docs, "default")] == ["b", "a", "c"]

    page = desktop_apps.render_index(catalog)
    for sort_key in desktop_apps.SORT_KEYS:
        assert f'data-sort="{sort_key}"' in page
    assert 'data-category-filter="all"' in page and 'data-category-filter="oss"' in page
    assert 'id="app-grid"' in page and 'data-group-head="oss"' in page
    assert 'data-version-published-at="2026-12-09T00:00:00Z"' in page
    assert 'data-updated-at="2026-12-10T00:00:00Z"' in page
    assert "hmapp:stats" in page
    beta_detail = desktop_apps.render_detail(beta, catalog)
    assert "<dt>版本首次发布</dt><dd>2026-12-09</dd>" in beta_detail
    assert "<dt>最近更新</dt><dd>2026-12-10</dd>" in beta_detail

    release_created_at = "2026-12-22T03:20:04Z"

    def fake_api_get(url, token, accept="application/vnd.github+json"):
        if "releases?per_page=100" in url:
            return json.dumps([{
                "tag_name": "alpha-desktop-v2.0.0",
                "created_at": release_created_at,
                "assets": [{"id": 7, "name": "alpha-desktop-2.0.0.app.json"}],
            }]).encode()
        return json.dumps(docs[1]).encode()

    with mock.patch.object(desktop_apps, "_api_get", side_effect=fake_api_get):
        fetched = desktop_apps.fetch_metadata_docs("social4hyq/homebrew-core", "token")
    assert fetched[0]["version_published_at"] == release_created_at


def test_catalog_changed():
    local = {
        "schema_version": 1,
        "generated_at": "2026-12-24T00:00:00Z",
        "apps": [{"formula": "alpha-desktop", "version": "1.0.1", "sha256": "bb"}],
    }
    live_same = json.dumps({
        "apps": [{"sha256": "bb", "version": "1.0.1", "formula": "alpha-desktop"}],
        "generated_at": "2026-12-23T23:00:00Z",
        "schema_version": 1,
    })
    assert desktop_apps.catalog_changed(local, live_same) is False

    live_old_version = json.dumps({
        "schema_version": 1,
        "generated_at": "2026-12-23T23:00:00Z",
        "apps": [{"formula": "alpha-desktop", "version": "1.0.0", "sha256": "aa"}],
    })
    assert desktop_apps.catalog_changed(local, live_old_version) is True
    assert desktop_apps.catalog_changed(local, "") is True
    assert desktop_apps.catalog_changed(local, "not json") is True
    assert desktop_apps.catalog_changed(local, "[]") is True

    local_counts = json.loads(json.dumps(local))
    local_counts["apps"][0].update({"download_count": 10, "download_atomgit": 8, "download_github": 2})
    live_other_counts = json.dumps({
        "schema_version": 1,
        "generated_at": "2026-12-24T01:00:00Z",
        "apps": [{
            "formula": "alpha-desktop", "version": "1.0.1", "sha256": "bb",
            "download_count": 3, "download_atomgit": 2, "download_github": 1,
        }],
    })
    assert desktop_apps.catalog_changed(local_counts, live_other_counts) is False
    assert local_counts["apps"][0]["download_count"] == 10

    local_time = json.loads(json.dumps(local))
    local_time["apps"][0]["version_published_at"] = "2026-12-24T00:00:00Z"
    live_other_time = json.loads(live_same)
    live_other_time["apps"][0]["version_published_at"] = "2026-12-20T00:00:00Z"
    assert desktop_apps.catalog_changed(local_time, json.dumps(live_other_time)) is True


def test_fetch_metadata_docs_skips_draft_and_prerelease():
    releases = [
        {
            "tag_name": "alpha-desktop-v1.0.0",
            "draft": True,
            "prerelease": False,
            "assets": [{"id": 1, "name": "alpha-desktop-1.0.0.app.json"}],
        },
        {
            "tag_name": "alpha-desktop-v1.0.1-rc1",
            "draft": False,
            "prerelease": True,
            "assets": [{"id": 2, "name": "alpha-desktop-1.0.1-rc1.app.json"}],
        },
        {
            "tag_name": "alpha-desktop-v1.0.2",
            "draft": False,
            "prerelease": False,
            "created_at": "2026-12-25T00:00:00Z",
            "assets": [{"id": 3, "name": "alpha-desktop-1.0.2.app.json"}],
        },
    ]
    requested = []
    original_api_get = desktop_apps._api_get

    def fake_api_get(url, token, accept="application/vnd.github+json"):
        requested.append(url)
        if "/releases?" in url:
            return json.dumps(releases).encode("utf-8")
        if url.endswith("/releases/assets/3"):
            return json.dumps({
                "formula": "alpha-desktop",
                "version": "1.0.2",
                "file": "alpha-desktop-1.0.2.app",
            }).encode("utf-8")
        raise AssertionError(f"unexpected URL requested: {url}")

    desktop_apps._api_get = fake_api_get
    try:
        docs = desktop_apps.fetch_metadata_docs("social4hyq/homebrew-core", "tok")
    finally:
        desktop_apps._api_get = original_api_get

    assert len(docs) == 1
    assert docs[0]["version"] == "1.0.2"
    assert docs[0]["github_release_tag"] == "alpha-desktop-v1.0.2"
    assert all(not u.endswith("/assets/1") and not u.endswith("/assets/2") for u in requested)


def main():
    test_canonical_names()
    test_bundle_writes_archive_and_metadata()
    test_build_catalog_and_html()
    test_download_counter_display()
    test_repo_content_catalog()
    test_version_selection_and_ranking()
    test_catalog_changed()
    test_fetch_metadata_docs_skips_draft_and_prerelease()
    print("test-desktop-apps: ok")


if __name__ == "__main__":
    main()
