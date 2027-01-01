#!/usr/bin/env python3
"""Guard the standalone OpenCode sideload entry and CI signing contract."""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = json.loads((ROOT / "Resources/opencode-desktop/app-package.json").read_text())
formula = (ROOT / "Formula/o/opencode-desktop.rb").read_text()
native = (ROOT / "Resources/opencode-desktop/ohos/native/src/lib.rs").read_text()
ability = (ROOT / "Resources/opencode-desktop/ohos/hap/entry/src/main/ets/entryability/EntryAbility.ets").read_text()
index = (ROOT / "Resources/opencode-desktop/ohos/hap/entry/src/main/ets/pages/Index.ets").read_text()
module = (ROOT / "Resources/opencode-desktop/ohos/hap/entry/src/main/module.json5").read_text()
cli_patch = (ROOT / "Patches/opencode-desktop/ohos/"
             "packages_desktop_apps_desktop_src_workspace_servers_sidecar_cli.rs.patch").read_text()
dirs_patch = (ROOT / "Patches/opencode-desktop/ohos/"
              "packages_desktop_apps_desktop_src_workspace_system_dirs.rs.patch").read_text()
pack = (ROOT / ".github/scripts/pack-app.sh").read_text()
workflow = (ROOT / ".github/workflows/bottle-build.yml").read_text()

assert "cli" not in spec
assert "trees" not in spec
assert "app_files" not in spec
assert '"target" => "libs/arm64-v8a/opencode.bin"' in formula
assert '"stored" => true, "executable" => true' in formula
assert "module_overlay" not in spec
assert set(spec["sideload_permissions"]) == {
    "ohos.permission.INTERNET",
    "ohos.permission.GET_NETWORK_INFO",
    "ohos.permission.MICROPHONE",
    "ohos.permission.CUSTOM_SANDBOX",
    "ohos.permission.ACCESS_USER_FULL_DISK",
}
assert "rune::ohos::install_app(app);" in native
assert "opencode_desktop::run_native();" in native
assert "pub fn start_desktop(bundled_cli: String, bundled_hex: String)" in native
assert "OPENCODE_DESKTOP_BUNDLED_CLI" in native
assert "startDesktop(cli, hex)" in ability
assert "bundledBinaryPath('opencode.bin')" in ability
assert "bundledBinaryPath('libopencode_hex.so')" in ability
assert "nativeModule.hexEnabled()" in ability
assert "requestPermissionsFromUser(this.context, [MICROPHONE_PERMISSION])" in ability
assert "ACCESS_USER_FULL_DISK" in ability
assert "openPermissionOnSetting" in index
assert "opencodePermissionGranted" in index
assert "ACCESS_USER_FULL_DISK" in module
assert "CUSTOM_SANDBOX" in module
assert 'target_env = "ohos"' in cli_patch
assert "OPENCODE_DESKTOP_BUNDLED_CLI" in cli_patch
assert "opencode.bin" in cli_patch
assert 'var_os("HEX_APPLICATION_SUPPORT_DIR")' in dirs_patch
assert "ohos-app install" not in native

# CI signs both the embedded HAP and the outer .app with the configured
# sideload certificate/profile, and verifies each signature before upload.
assert "secrets.APP_SIGN_MATERIAL_JSON" in workflow
assert "-signCode 1" in pack
assert "-signCode 0" in pack
assert pack.count('java -jar "$SIGNER_JAR" verify-app') == 2
assert 'cp "$UNSIGNED" "$OUTER_APP" "$OUT/"' in pack

print("test-opencode-sideload: ok")
