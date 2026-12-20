//! Running programs from inside the HarmonyOS HAP.
//!
//! The app sandbox may not spawn processes (`cannot run sh: Permission denied`),
//! so mods' `herdr.exec` / `herdr.hc` run on the host through the core's
//! `machine.exec` RPC instead. The core runs as the person, with their PATH and
//! files, which is what a desktop build's local spawn would have seen.
//!
//! This keeps its own bridge connection (lazily, reconnecting when lost) so it
//! does not depend on which `Core` the windows currently hold.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use base64::Engine;
use serde_json::{Value, json};

use crate::hc::Core;

static CORE: Mutex<Option<Arc<Core>>> = Mutex::new(None);

/// The core bridge on the host: `HERDR_CORE_TCP`, else the address `herdr-app install` put in the HAP
/// (`bridge.conf` in the app's files directory), else the default the bridge listens on.
pub(crate) fn endpoint() -> String {
    crate::bridge_auth::address(&crate::mods::app_dir())
}

/// What the setup page says when the bridge cannot be reached. There is no installing a core from
/// inside a HAP, so this is always a "start the bridge, then Retry" page, never "Install it for me".
pub(crate) fn unreachable_message(error: &anyhow::Error) -> String {
    if crate::ohos_entry::harbor::enabled() {
        format!("{error:#}\n\nOpen Harbor and run `brew-services start herdr-core` and `brew-services start herdr-app-desktop`, then press Retry.")
    } else {
        format!("Herdr cannot connect to herdr-core ({}).\n\n{error:#}", endpoint())
    }
}

fn core(fresh: bool) -> Result<Arc<Core>, String> {
    let mut slot = CORE.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
    if fresh {
        *slot = None;
    }
    if let Some(core) = slot.as_ref() {
        return Ok(core.clone());
    }
    let core = Core::connect().map_err(|e| format!("{e:#}"))?;
    *slot = Some(core.clone());
    Ok(core)
}

/// `command args` on the host through the core: (exit code, stdout, stderr).
/// Errors and timeouts read like the local spawn's, so mods see the same shapes.
pub fn exec(command: &str, args: &[String], cwd: Option<String>, limit: Duration) -> Result<(i32, Vec<u8>, Vec<u8>), String> {
    let mut argv = vec![command.to_owned()];
    argv.extend(args.iter().cloned());
    let mut params = json!({ "argv": argv, "timeout": limit.as_secs_f64().ceil().max(1.0) as u64 });
    if let Some(cwd) = cwd {
        params["cwd"] = Value::String(cwd);
    }
    // Leave the core time to end the program and report before giving up on it.
    let wait = limit + Duration::from_secs(5);
    let reply = match core(false)?.call_timeout("machine.exec", params.clone(), wait) {
        Err(e) if e.to_string().contains("lost the core") => core(true)?.call_timeout("machine.exec", params, wait),
        r => r,
    };
    let v = reply.map_err(|e| {
        let text = format!("{e:#}");
        if text.contains("spawn_failed") { format!("cannot run {command}: {text}") } else { text }
    })?;
    if v.get("timed_out").and_then(Value::as_bool) == Some(true) {
        return Err(format!("{command} took longer than {} s and was stopped", limit.as_secs_f64()));
    }
    let bytes = |k: &str| base64::engine::general_purpose::STANDARD.decode(v.get(k).and_then(Value::as_str).unwrap_or_default()).map_err(|e| e.to_string());
    let code = v.get("code").and_then(Value::as_i64).map_or(-1, |c| c as i32);
    Ok((code, bytes("stdout")?, bytes("stderr")?))
}
