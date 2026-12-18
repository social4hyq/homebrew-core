#!/usr/bin/env python3
"""Unit tests for desktop_apps.py (no network, tiny temp files)."""
import importlib.util
import json
import subprocess
import sys
import tempfile
from pathlib import Path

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
            "formula": "alpha-desktop", "name": "Alpha", "compat": "Hybrora AL 兼容层",
            "description": "官方介绍 Alpha <demo>", "homepage": "https://alpha.example/",
            "homepage_label": "官方网站", "features": ["特性一", "特性二"],
            "install_note": "首次启动需导入官方组件。",
            "icon": "assets/desktop-apps/alpha-desktop/icon.png",
            "bundle_id": "com.example.alpha", "has_spec": True,
        },
        "beta-desktop": {
            "formula": "beta-desktop", "name": "Beta <untouched>",
            "description": "官方介绍 Beta", "homepage": "https://beta.example/",
            "homepage_label": "官方仓库", "features": ["Beta 特性"],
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
    assert "Beta &lt;untouched&gt;" in page
    assert "https://alpha.example/" in page and "https://beta.example/" in page
    assert "AtomGit 下载 .app" in page and "暂不可下载" in page
    assert "Hybrora AL 兼容层" in page
    assert "本地安装与运行指南" in page and "允许非应用市场的应用" in page
    assert "apps/alpha-desktop.html" in page and "apps/beta-desktop.html" in page

    alpha_page = desktop_apps.render_detail(alpha, catalog)
    assert "官方介绍 Alpha &lt;demo&gt;" in alpha_page
    assert "../assets/desktop-apps/alpha-desktop/icon.png" in alpha_page
    assert "https://alpha.example/" in alpha_page
    assert "AtomGit 下载 .app" in alpha_page
    assert "alpha-desktop-1.0.1-app.tar.xz" in alpha_page
    assert "首次启动需导入官方组件" in alpha_page
    assert "特性一" in alpha_page
    assert "../index.html#install-guide" in alpha_page

    beta_page = desktop_apps.render_detail(beta, catalog)
    assert "暂不可下载" in beta_page
    assert "https://beta.example/" in beta_page
    assert "官方介绍 Beta" in beta_page
    assert "AtomGit 下载 .app" not in beta_page


def test_repo_content_catalog():
    root = HERE.parents[1]
    formulas = desktop_apps.discover_formulas(root)
    assert len(formulas) == 21, len(formulas)
    for formula, info in formulas.items():
        assert info["has_content"], f"{formula} missing content entry"
        assert info["description"], f"{formula} missing description"
        assert info["homepage"], f"{formula} missing homepage"
        assert info["icon"], f"{formula} missing icon"
        assert (root / desktop_apps.CONTENT_DIR / "assets" / formula / "icon.png").is_file(), formula
    assert formulas["codex-desktop"]["name"] == "ChatGPT"
    assert formulas["codex-desktop"]["compat"] == "Hybrora GPT 兼容层"
    assert formulas["claude-code-desktop"]["name"] == "Claude Code"
    assert formulas["antigravity-desktop"]["name"] == "Antigravity"
    assert formulas["obsidian-desktop"]["name"] == "Obsidian"
    assert formulas["ghostty-desktop"]["homepage"].startswith("https://")


def main():
    test_canonical_names()
    test_bundle_writes_archive_and_metadata()
    test_build_catalog_and_html()
    test_repo_content_catalog()
    print("test-desktop-apps: ok")


if __name__ == "__main__":
    main()
