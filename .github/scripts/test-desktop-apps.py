#!/usr/bin/env python3
"""Unit tests for desktop_apps.py (no network, tiny temp files)."""
import importlib.util
import json
import subprocess
import sys
import tarfile
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("desktop_apps", HERE / "desktop_apps.py")
desktop_apps = importlib.util.module_from_spec(spec)
spec.loader.exec_module(desktop_apps)


def test_canonical_names():
    inner, archive, meta = desktop_apps.canonical_names("codex-desktop", "26.1209.41427")
    assert inner == "codex-desktop-26.1209.41427.app"
    assert archive == "codex-desktop-26.1209.41427.app.tar.xz"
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
        ], check=True, capture_output=True, text=True)
        data = json.loads(result.stdout)
        assert data["formula"] == "demo-desktop"
        archive = out / "demo-desktop-1.2.3.app.tar.xz"
        meta_path = out / "demo-desktop-1.2.3.app.json"
        assert archive.is_file() and meta_path.is_file()
        assert data["sha256"] == desktop_apps.sha256_file(archive)
        meta = json.loads(meta_path.read_text())
        assert meta["name"] == "Display Name"
        assert meta["bundle_id"] == "com.example.gpt"
        assert meta["version_code"] == 10203
        assert meta["api"] == "12"
        assert meta["file"] == "demo-desktop-1.2.3.app.tar.xz"
        assert meta["atomgit_url"].endswith(
            "/releases/download/demo-desktop-v1.2.3-r4/demo-desktop-1.2.3.app.tar.xz")
        assert meta["github_url"].endswith(
            "/releases/download/demo-desktop-v1.2.3/demo-desktop-1.2.3.app.tar.xz")
        # The archive contains the canonical inner filename, not the original.
        listing = subprocess.check_output(["tar", "-tJf", str(archive)], text=True)
        assert listing.strip() == "demo-desktop-1.2.3.app"


def test_build_catalog_and_html():
    formulas = {
        "alpha-desktop": {"formula": "alpha-desktop", "name": "Alpha", "description": "a", "has_spec": True},
        "beta-desktop": {"formula": "beta-desktop", "name": "Beta <untouched>", "description": "", "has_spec": False},
    }
    docs = [
        {
            "schema_version": 1, "formula": "alpha-desktop", "name": "Alpha",
            "version": "1.0.0", "version_code": 10000, "bundle_id": "com.example.alpha",
            "file": "alpha-desktop-1.0.0.app.tar.xz", "size": 2048, "sha256": "aa" * 32,
            "published_at": "2026-12-10T00:00:00Z",
            "atomgit_url": "https://atomgit.example/alpha.app.tar.xz",
            "github_url": "https://github.example/alpha.app.tar.xz",
        },
        {
            "schema_version": 1, "formula": "alpha-desktop", "name": "Alpha",
            "version": "1.0.1", "version_code": 10001, "bundle_id": "com.example.alpha",
            "file": "alpha-desktop-1.0.1.app.tar.xz", "size": 4096, "sha256": "bb" * 32,
            "published_at": "2026-12-11T00:00:00Z",
            "atomgit_url": "https://atomgit.example/alpha-new.app.tar.xz",
            "github_url": "https://github.example/alpha-new.app.tar.xz",
        },
    ]
    catalog = desktop_apps.build_catalog(docs, formulas)
    assert catalog["apps"][0]["formula"] == "alpha-desktop"
    assert catalog["apps"][0]["version"] == "1.0.1"
    assert catalog["apps"][0]["available"] is True
    assert catalog["apps"][1]["formula"] == "beta-desktop"
    assert catalog["apps"][1]["available"] is False
    page = desktop_apps.render_html(catalog)
    assert "alpha-new.app.tar.xz" in page
    assert "Beta &lt;untouched&gt;" in page
    assert "AtomGit 下载" in page and "GitHub 镜像" in page
    assert "暂未发布" in page


def main():
    test_canonical_names()
    test_bundle_writes_archive_and_metadata()
    test_build_catalog_and_html()
    print("test-desktop-apps: ok")


if __name__ == "__main__":
    main()
