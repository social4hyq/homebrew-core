//! OpenHarmony bridge for tray/autostart actions and global keyboard shortcuts.

use napi_derive_ohos::napi;
use napi_ohos::{bindgen_prelude::Unknown, Error, Result};
use openharmony_ability::{
    impl_bridge_napi_type, AsyncBridge, BridgeCallOptions, BridgeContextRequirement,
    BridgeMainThreadEvent, BridgePlugin, BridgeRuntime, OpenHarmonyApp,
};

use super::ohos::{OhosSystemAction, push_system_action};

pub const WARP_SYSTEM_PLUGIN_ID: &str = "warp.system";

pub struct WarpSystemBridgePlugin;

impl BridgePlugin for WarpSystemBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = WARP_SYSTEM_PLUGIN_ID;
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] =
        &[BridgeContextRequirement::Ability];

    fn on_main_thread_event<'env>(
        &self,
        event: BridgeMainThreadEvent<'env>,
    ) -> Result<Unknown<'env>> {
        match event.name() {
            "action" => {
                let request: WarpSystemActionRequest = event.decode()?;
                let accepted = handle_action(&request);
                event.respond(accepted)
            }
            "screen-reader-state" => {
                let enabled: bool = event.decode()?;
                super::ohos::set_screen_reader_enabled(enabled);
                log::info!("OHOS screen reader enabled: {enabled}");
                event.respond(true)
            }
            "microphone-state" => {
                let granted: bool = event.decode()?;
                super::ohos::set_microphone_enabled(granted);
                log::info!("OHOS microphone permission granted: {granted}");
                event.respond(true)
            }
            other => Err(Error::from_reason(format!(
                "Unsupported {WARP_SYSTEM_PLUGIN_ID} main-thread event '{other}'"
            ))),
        }
    }
}

fn handle_action(request: &WarpSystemActionRequest) -> bool {
    match request.action.as_str() {
        "new-window" => {
            log::info!("OHOS system action: new window");
            push_system_action(OhosSystemAction::NewWindow);
            true
        }
        "quit" => {
            log::info!("OHOS system action: quit");
            push_system_action(OhosSystemAction::Quit);
            true
        }
        "shortcut" if !request.value.is_empty() => {
            push_system_action(OhosSystemAction::Shortcut(request.value.clone()));
            true
        }
        other => {
            log::warn!("OHOS system action: unsupported '{}'", other);
            false
        }
    }
}

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct WarpSystemEmptyRequest {}
impl_bridge_napi_type!(WarpSystemEmptyRequest, "warp.system.EmptyRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WarpSystemAcknowledgement {
    pub accepted: bool,
}
impl_bridge_napi_type!(WarpSystemAcknowledgement, "warp.system.Acknowledgement");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WarpSystemActionRequest {
    pub action: String,
    pub value: String,
}
impl_bridge_napi_type!(WarpSystemActionRequest, "warp.system.ActionRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WarpSystemShortcut {
    pub portable_text: String,
    pub pre_keys: Vec<i32>,
    pub final_key: i32,
}

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WarpSystemShortcutsRequest {
    pub shortcuts: Vec<WarpSystemShortcut>,
}
impl_bridge_napi_type!(WarpSystemShortcutsRequest, "warp.system.ShortcutsRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WarpSystemAnnounceRequest {
    pub text: String,
}
impl_bridge_napi_type!(WarpSystemAnnounceRequest, "warp.system.AnnounceRequest");

const KEYCODE_0: i32 = 2000;
const KEYCODE_A: i32 = 2017;
const KEYCODE_COMMA: i32 = 2043;
const KEYCODE_PERIOD: i32 = 2044;
const KEYCODE_ALT_LEFT: i32 = 2045;
const KEYCODE_SHIFT_LEFT: i32 = 2047;
const KEYCODE_TAB: i32 = 2049;
const KEYCODE_SPACE: i32 = 2050;
const KEYCODE_ENTER: i32 = 2054;
const KEYCODE_DEL: i32 = 2055;
const KEYCODE_GRAVE: i32 = 2056;
const KEYCODE_MINUS: i32 = 2057;
const KEYCODE_EQUALS: i32 = 2058;
const KEYCODE_LEFT_BRACKET: i32 = 2059;
const KEYCODE_RIGHT_BRACKET: i32 = 2060;
const KEYCODE_BACKSLASH: i32 = 2061;
const KEYCODE_SEMICOLON: i32 = 2062;
const KEYCODE_APOSTROPHE: i32 = 2063;
const KEYCODE_SLASH: i32 = 2064;
const KEYCODE_PAGE_UP: i32 = 2068;
const KEYCODE_PAGE_DOWN: i32 = 2069;
const KEYCODE_ESCAPE: i32 = 2070;
const KEYCODE_FORWARD_DEL: i32 = 2071;
const KEYCODE_CTRL_LEFT: i32 = 2072;
const KEYCODE_MOVE_HOME: i32 = 2081;
const KEYCODE_MOVE_END: i32 = 2082;
const KEYCODE_INSERT: i32 = 2083;
const KEYCODE_F1: i32 = 2090;
const KEYCODE_DPAD_UP: i32 = 2012;
const KEYCODE_DPAD_DOWN: i32 = 2013;
const KEYCODE_DPAD_LEFT: i32 = 2014;
const KEYCODE_DPAD_RIGHT: i32 = 2015;
const KEYCODE_NUMPAD_ENTER: i32 = 2119;

fn ohos_keycode(key: &str) -> Option<i32> {
    match key {
        " " => return Some(KEYCODE_SPACE),
        "up" => return Some(KEYCODE_DPAD_UP),
        "down" => return Some(KEYCODE_DPAD_DOWN),
        "left" => return Some(KEYCODE_DPAD_LEFT),
        "right" => return Some(KEYCODE_DPAD_RIGHT),
        "home" => return Some(KEYCODE_MOVE_HOME),
        "end" => return Some(KEYCODE_MOVE_END),
        "pageup" => return Some(KEYCODE_PAGE_UP),
        "pagedown" => return Some(KEYCODE_PAGE_DOWN),
        "backspace" => return Some(KEYCODE_DEL),
        "enter" => return Some(KEYCODE_ENTER),
        "numpadenter" => return Some(KEYCODE_NUMPAD_ENTER),
        "insert" => return Some(KEYCODE_INSERT),
        "delete" => return Some(KEYCODE_FORWARD_DEL),
        "escape" => return Some(KEYCODE_ESCAPE),
        "tab" => return Some(KEYCODE_TAB),
        _ => {}
    }
    if let Some(number) = key.strip_prefix('f').and_then(|n| n.parse::<i32>().ok()) {
        return match number {
            1..=12 => Some(KEYCODE_F1 + number - 1),
            13..=20 => Some(2816 + number - 13),
            _ => None,
        };
    }
    let ch = key.chars().next()?;
    if key.chars().count() != 1 {
        return None;
    }
    let shifted_digit = match ch {
        '!' => Some(1),
        '@' => Some(2),
        '#' => Some(3),
        '$' => Some(4),
        '%' => Some(5),
        '^' => Some(6),
        '&' => Some(7),
        '*' => Some(8),
        '(' => Some(9),
        ')' => Some(0),
        _ => None,
    };
    if let Some(digit) = shifted_digit {
        return Some(KEYCODE_0 + digit);
    }
    if let Some(digit) = ch.to_digit(10) {
        return Some(KEYCODE_0 + digit as i32);
    }
    if ch.is_ascii_alphabetic() {
        return Some(KEYCODE_A + (ch.to_ascii_uppercase() as i32 - 'A' as i32));
    }
    match ch {
        ',' | '<' => Some(KEYCODE_COMMA),
        '.' | '>' => Some(KEYCODE_PERIOD),
        '`' | '~' => Some(KEYCODE_GRAVE),
        '-' | '_' => Some(KEYCODE_MINUS),
        '=' | '+' => Some(KEYCODE_EQUALS),
        '[' | '{' => Some(KEYCODE_LEFT_BRACKET),
        ']' | '}' => Some(KEYCODE_RIGHT_BRACKET),
        '\\' | '|' => Some(KEYCODE_BACKSLASH),
        ';' | ':' => Some(KEYCODE_SEMICOLON),
        '\'' | '"' => Some(KEYCODE_APOSTROPHE),
        '/' | '?' => Some(KEYCODE_SLASH),
        _ => None,
    }
}

pub(crate) fn shortcut_registration(
    shortcut: &crate::keymap::Keystroke,
) -> Option<WarpSystemShortcut> {
    let mut pre_keys = Vec::new();
    if shortcut.ctrl || shortcut.cmd {
        pre_keys.push(KEYCODE_CTRL_LEFT);
    }
    if shortcut.alt || shortcut.meta {
        pre_keys.push(KEYCODE_ALT_LEFT);
    }
    if shortcut.shift {
        pre_keys.push(KEYCODE_SHIFT_LEFT);
    }
    if pre_keys.is_empty() {
        return None;
    }
    let final_key = ohos_keycode(&shortcut.key)?;
    if pre_keys.contains(&final_key) {
        return None;
    }
    Some(WarpSystemShortcut {
        portable_text: shortcut.normalized(),
        pre_keys,
        final_key,
    })
}

/// Worker-safe facade for calls from Rust into the ArkTS system integration plugin.
#[derive(Clone)]
pub struct WarpSystemClient {
    bridge: BridgeRuntime,
}

impl WarpSystemClient {
    pub fn new(app: &OpenHarmonyApp) -> Result<Self> {
        Ok(Self {
            bridge: app.bridge()?,
        })
    }

    pub async fn hide_to_tray(&self) -> Result<bool> {
        let response = self
            .bridge
            .call_async::<WarpSystemBridgePlugin, WarpSystemEmptyRequest, WarpSystemAcknowledgement>(
                "hide-to-tray",
                WarpSystemEmptyRequest::default(),
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }

    pub async fn show_window(&self) -> Result<bool> {
        let response = self
            .bridge
            .call_async::<WarpSystemBridgePlugin, WarpSystemEmptyRequest, WarpSystemAcknowledgement>(
                "show-window",
                WarpSystemEmptyRequest::default(),
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }

    pub async fn sync_shortcuts(&self, shortcuts: Vec<WarpSystemShortcut>) -> Result<bool> {
        let response = self
            .bridge
            .call_async::<WarpSystemBridgePlugin, WarpSystemShortcutsRequest, WarpSystemAcknowledgement>(
                "sync-shortcuts",
                WarpSystemShortcutsRequest { shortcuts },
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }

    pub async fn announce(&self, text: String) -> Result<bool> {
        let response = self
            .bridge
            .call_async::<WarpSystemBridgePlugin, WarpSystemAnnounceRequest, WarpSystemAcknowledgement>(
                "announce",
                WarpSystemAnnounceRequest { text },
                BridgeCallOptions::default(),
            )
            .await?;
        Ok(response.accepted)
    }
}

impl std::fmt::Debug for WarpSystemClient {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("WarpSystemClient").finish_non_exhaustive()
    }
}
