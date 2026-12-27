//! Clipboard read permission inside the HAP.
//!
//! `READ_PASTEBOARD` is `user_grant`: declaring it in `module.json` does not
//! grant it, the person has to approve a runtime prompt. The ArkTS
//! `PermissionPlugin` wraps `requestPermissionsFromUser`; this module calls it
//! over the ability bridge when a native pasteboard read reports denied access.

use std::sync::OnceLock;

use napi_derive_ohos::napi;
use openharmony_ability::{
    AsyncBridge, BridgeCallOptions, BridgeContextRequirement, BridgePlugin, BridgeRuntime,
    OpenHarmonyApp, impl_bridge_napi_type,
};

struct PermissionPlugin;

impl BridgePlugin for PermissionPlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "ohos.permission";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];
}

#[napi(object)]
pub struct ClipboardPermissionRequest {
    pub permissions: Vec<String>,
}

impl_bridge_napi_type!(
    ClipboardPermissionRequest,
    "ohos.permission.PermissionRequest"
);

#[napi(object)]
pub struct ClipboardPermissionResponse {
    pub codes: Vec<i32>,
}

impl_bridge_napi_type!(
    ClipboardPermissionResponse,
    "ohos.permission.PermissionResponse"
);

static BRIDGE: OnceLock<BridgeRuntime> = OnceLock::new();

/// Keeps the ability bridge handle for runtime permission requests.
pub(crate) fn init(app: &OpenHarmonyApp) {
    match app.bridge() {
        Ok(bridge) => {
            let _ = BRIDGE.set(bridge);
        }
        Err(error) => tracing::warn!("clipboard permission bridge: {error}"),
    }
}

/// Prompts for `ohos.permission.READ_PASTEBOARD`; `Ok(())` only when granted.
pub(crate) async fn request_pasteboard() -> Result<(), String> {
    let bridge = BRIDGE
        .get()
        .cloned()
        .ok_or_else(|| "the permission bridge is not ready".to_owned())?;
    let response: ClipboardPermissionResponse = bridge
        .call_async::<PermissionPlugin, _, _>(
            "request",
            ClipboardPermissionRequest {
                permissions: vec!["ohos.permission.READ_PASTEBOARD".to_owned()],
            },
            BridgeCallOptions::for_user_interaction(),
        )
        .await
        .map_err(|error| error.to_string())?;
    match response.codes.as_slice() {
        [0] => Ok(()),
        _ => Err(format!(
            "clipboard permission request denied: {:?}",
            response.codes
        )),
    }
}
