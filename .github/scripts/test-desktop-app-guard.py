#!/usr/bin/env python3
import datetime as dt
import importlib.util
from pathlib import Path

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("desktop_app_guard", HERE / "desktop_app_guard.py")
guard = importlib.util.module_from_spec(spec)
spec.loader.exec_module(guard)


def test_mirror_tag():
    assert guard.mirror_tag_from_bottle_tag("zed-desktop-v1.34.0-r1") == "zed-desktop-v1.34.0"
    assert guard.mirror_tag_from_bottle_tag("snow-shot-desktop-v1.9.7-r12") == "snow-shot-desktop-v1.9.7"
    assert guard.mirror_tag_from_bottle_tag("bad-tag") is None
    assert guard.mirror_tag_from_bottle_tag("") is None


def test_bottle_tag():
    rb = '''
  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/rscode-desktop-v1.151.0.6-r1"
  end
'''
    assert guard.bottle_tag_from_formula(rb) == "rscode-desktop-v1.151.0.6-r1"


def test_assets_complete():
    assert guard.app_assets_complete([
        "x-1.0.app.json", "x-1.0-app.tar.xz", "x-1.0.arm64_ohos.bottle.tar.gz"
    ])
    assert guard.app_assets_complete(["x-1.0.app", "x-1.0.app.json"])
    # bottle-only release (the zed/rscode failure mode)
    assert not guard.app_assets_complete(["x-1.0.arm64_ohos.bottle.tar.gz"])
    assert not guard.app_assets_complete(["x-1.0.app.json"])
    assert not guard.app_assets_complete([])


def test_classify_release():
    now = dt.datetime(2026, 12, 27, 12, 0, tzinfo=dt.timezone.utc)
    rel_missing = {
        "published_at": "2026-12-27T11:00:00Z",
        "assets": [{"name": "zed-desktop-1.34.0.arm64_ohos.bottle.tar.gz"}],
    }
    st, age = guard.classify_release(rel_missing, now, 30)
    assert st == "missing" and age == 60.0

    st_recent, age_recent = guard.classify_release({**rel_missing, "published_at": "2026-12-27T11:45:00Z"}, now, 30)
    assert st_recent == "grace" and age_recent == 15.0

    rel_ok = {
        "published_at": "2026-12-27T11:59:00Z",
        "assets": [{"name": "x.app.json"}, {"name": "x-app.tar.xz"}],
    }
    st_ok, _ = guard.classify_release(rel_ok, now, 30)
    assert st_ok == "healthy"

    st_none, _ = guard.classify_release(None, now, 30)
    assert st_none == "no_release"


def test_plan_action():
    assert guard.plan_action("healthy", True, False, False) == "close_issue"
    assert guard.plan_action("healthy", False, False, False) == "none"
    assert guard.plan_action("grace", False, False, False) == "none"
    assert guard.plan_action("missing", True, True, False) == "skip_open_issue"
    assert guard.plan_action("missing", False, True, True) == "skip_backfill_running"
    assert guard.plan_action("missing", False, True, False) == "dispatch_backfill"
    assert guard.plan_action("missing", False, False, False) == "open_issue"


if __name__ == "__main__":
    test_mirror_tag()
    test_bottle_tag()
    test_assets_complete()
    test_classify_release()
    test_plan_action()
    print("test-desktop-app-guard: ok")
