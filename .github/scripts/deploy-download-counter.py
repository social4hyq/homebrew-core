#!/usr/bin/env python3
"""Deploy the desktop download click counter to Cloudflare Pages Functions + D1."""

import json
import os
from pathlib import Path
import subprocess
import sys
import time
import urllib.error
import urllib.request

API_BASE = "https://api.cloudflare.com/client/v4"
HERE = Path(__file__).resolve().parent
WORKER_FILE = HERE / "download_counter_worker.mjs"
SCHEMA_FILE = HERE / "download_counter_schema.sql"
PROJECT_NAME = os.environ.get("DOWNLOAD_COUNTER_PROJECT", "harmonybrew-dl")
D1_NAME = os.environ.get("DOWNLOAD_COUNTER_D1_NAME", "harmonybrew-downloads")


def cf_request(method, path, body=None, token="", allow_fail=False):
    url = f"{API_BASE}{path}"
    headers = {
        "Authorization": f"Bearer {token}",
        "Accept": "application/json",
        "User-Agent": "harmonybrew-download-counter-deploy",
    }
    data = None
    if body is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(body).encode("utf-8")
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            payload = json.loads(resp.read().decode("utf-8"))
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode("utf-8", "replace")
        if allow_fail:
            return {"success": False, "status": exc.code, "errors": raw[:500]}
        raise SystemExit(f"Cloudflare API {method} {path} failed ({exc.code}): {raw[:800]}")
    if not payload.get("success") and not allow_fail:
        raise SystemExit(f"Cloudflare API {method} {path} error: {payload.get('errors')}")
    return payload


def resolve_account_id(token):
    explicit = os.environ.get("CLOUDFLARE_ACCOUNT_ID", "").strip()
    accounts = cf_request("GET", "/accounts?per_page=50", token=token).get("result") or []
    if explicit:
        if not any(a.get("id") == explicit for a in accounts):
            raise SystemExit(f"Token cannot access account {explicit}")
        return explicit
    if len(accounts) == 1:
        return accounts[0]["id"]
    ids = ", ".join(f"{a.get('name')}={a.get('id')}" for a in accounts)
    raise SystemExit(f"CLOUDFLARE_ACCOUNT_ID required (accounts: {ids})")


def ensure_d1_database(account_id, token):
    listed = cf_request(
        "GET", f"/accounts/{account_id}/d1/database?name={D1_NAME}", token=token
    )
    for item in listed.get("result") or []:
        if item.get("name") == D1_NAME:
            return item.get("uuid") or item.get("id")
    created = cf_request(
        "POST", f"/accounts/{account_id}/d1/database",
        body={"name": D1_NAME}, token=token,
    )
    result = created.get("result") or {}
    return result.get("uuid") or result.get("id")


def upload_pages_deployment(account_id, project_name, token):
    url = f"{API_BASE}/accounts/{account_id}/pages/projects/{project_name}/deployments"
    proc = subprocess.run(
        [
            "curl", "-sS", "-m", "120", "-X", "POST", url,
            "-H", f"Authorization: Bearer {token}",
            "-F", "manifest={};type=application/json",
            "-F", "branch=main",
            "-F", "commit_message=Deploy download click counter",
            "-F", f"_worker.js=@{WORKER_FILE};filename=_worker.js;type=application/javascript",
        ],
        capture_output=True,
        text=True,
    )
    try:
        payload = json.loads(proc.stdout)
    except ValueError:
        raise SystemExit(f"Pages upload non-JSON response: {proc.stdout[:800]} {proc.stderr[:400]}")
    if not payload.get("success"):
        raise SystemExit(f"Pages upload failed: {payload.get('errors') or proc.stdout[:800]}")
    return payload["result"]["id"]


def main():
    token = os.environ.get("CLOUDFLARE_API_TOKEN", "").strip()
    if not token:
        raise SystemExit("CLOUDFLARE_API_TOKEN env var is required")

    account_id = resolve_account_id(token)
    db_id = ensure_d1_database(account_id, token)
    print("D1 database ready:", db_id)

    schema_sql = SCHEMA_FILE.read_text(encoding="utf-8")
    cf_request(
        "POST", f"/accounts/{account_id}/d1/database/{db_id}/query",
        body={"sql": schema_sql}, token=token,
    )
    print("D1 schema applied")

    listed = cf_request("GET", f"/accounts/{account_id}/pages/projects/{PROJECT_NAME}", token=token, allow_fail=True)
    if not listed.get("success"):
        created = cf_request(
            "POST", f"/accounts/{account_id}/pages/projects",
            body={"name": PROJECT_NAME, "production_branch": "main"}, token=token, allow_fail=True,
        )
        if not created.get("success"):
            raise SystemExit(f"Pages project {PROJECT_NAME} unavailable: {created.get('errors')}")
    print("Pages project ready:", PROJECT_NAME)

    cf_request(
        "PATCH", f"/accounts/{account_id}/pages/projects/{PROJECT_NAME}",
        body={
            "deployment_configs": {
                "production": {
                    "compatibility_date": "2026-12-01",
                    "d1_databases": {"DOWNLOAD_DB": {"id": db_id}},
                }
            }
        },
        token=token,
    )

    dep_id = upload_pages_deployment(account_id, PROJECT_NAME, token)
    print("Pages deployment started:", dep_id)
    for _ in range(40):
        st = cf_request(
            "GET", f"/accounts/{account_id}/pages/projects/{PROJECT_NAME}/deployments/{dep_id}",
            token=token,
        ).get("result") or {}
        stage = st.get("latest_stage") or {}
        if stage.get("name") == "deploy" and stage.get("status") == "success":
            break
        if stage.get("status") == "failure":
            raise SystemExit(f"Pages deployment failed at stage: {stage}")
        time.sleep(3)
    else:
        raise SystemExit("Pages deployment did not finish in time")

    base_url = f"https://{PROJECT_NAME}.pages.dev"
    for attempt in range(30):
        proc = subprocess.run(
            ["curl", "-sS", "-m", "15", f"{base_url}/health"],
            capture_output=True, text=True,
        )
        try:
            if json.loads(proc.stdout).get("ok"):
                print("Counter /health ok")
                break
        except ValueError:
            pass
        print(f"Waiting for Pages propagation ({attempt + 1}/30)", file=sys.stderr)
        time.sleep(5)
    else:
        raise SystemExit(f"Counter did not become healthy at {base_url}/health")

    print(f"DOWNLOAD_COUNTER_BASE_URL={base_url}")


if __name__ == "__main__":
    main()
