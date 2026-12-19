#!/usr/bin/env python3
"""Guard the standalone OpenCode sideload entry and CI signing contract."""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = json.loads((ROOT / "Resources/opencode-desktop/app-package.json").read_text())
native = (ROOT / "Resources/opencode-desktop/ohos/native/src/lib.rs").read_text()
index = (ROOT / "Resources/opencode-desktop/ohos/hap/entry/src/main/ets/pages/Index.ets").read_text()
pack = (ROOT / ".github/scripts/pack-app.sh").read_text()
workflow = (ROOT / ".github/workflows/bottle-build.yml").read_text()

assert spec["cli"][0]["name"] == "opencode.bin"
assert "app_files" not in spec
assert set(spec["sideload_permissions"]) == {
    "ohos.permission.INTERNET",
    "ohos.permission.GET_NETWORK_INFO",
    "ohos.permission.MICROPHONE",
}
assert "rune::ohos::install_app(app);" in native
assert "opencode_desktop::run_native();" in native
assert "DefaultXComponent({ moduleName: 'opencode_desktop_ohos' })" in index
assert "ohos-app install" not in native

# CI signs both the embedded HAP and the outer .app with the configured
# sideload certificate/profile, and verifies each signature before upload.
assert "secrets.APP_SIGN_MATERIAL_JSON" in workflow
assert "-signCode 1" in pack
assert "-signCode 0" in pack
assert pack.count('java -jar "$SIGNER_JAR" verify-app') == 2
assert 'cp "$UNSIGNED" "$OUTER_APP" "$OUT/"' in pack

print("test-opencode-sideload: ok")
