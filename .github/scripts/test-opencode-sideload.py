#!/usr/bin/env python3
"""Guard the standalone OpenCode sideload entry and CI signing contract."""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = json.loads((ROOT / "Resources/opencode-desktop/app-package.json").read_text())
embedded = (ROOT / "Resources/opencode-desktop/embedded/main.cjs").read_text()
pack = (ROOT / ".github/scripts/pack-app.sh").read_text()
workflow = (ROOT / ".github/workflows/bottle-build.yml").read_text()

assert spec["cli"][0]["name"] == "opencode.bin"
assert {item["target"] for item in spec["app_files"]} == {"main.cjs", "backend.cjs"}
assert set(spec["sideload_permissions"]) == {
    "ohos.permission.INTERNET",
    "ohos.permission.GET_NETWORK_INFO",
    "ohos.permission.MICROPHONE",
}
assert "app.whenReady().then(async () => {" in embedded
assert "startBackend(binary," in embedded
assert "await load()" in embedded
assert "ohos-app install" not in embedded

# CI signs both the embedded HAP and the outer .app with the configured
# sideload certificate/profile, and verifies each signature before upload.
assert "secrets.APP_SIGN_MATERIAL_JSON" in workflow
assert "-signCode 1" in pack
assert "-signCode 0" in pack
assert pack.count('java -jar "$SIGNER_JAR" verify-app') == 2
assert 'cp "$UNSIGNED" "$OUTER_APP" "$OUT/"' in pack

print("test-opencode-sideload: ok")
