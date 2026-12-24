//! OpenHarmony platform state bridge: battery, thermal level, screen lock,
//! accessibility, metered network and power events.
//!
//! RSCode's power/accessibility/metered code is synchronous, while the
//! OpenHarmony SDK APIs are ArkTS-only. A small ArkTS bridge plugin
//! (`rscode.platform-state`) keeps the Rust side's atomics up to date through
//! snapshot queries and state-change events. ArkTS is also the only place that
//! can subscribe to the system common events and callbacks, so the plugin emits
//! the same transitions Electron's `powerMonitor` exposes.

use std::sync::OnceLock;
use std::sync::atomic::{AtomicBool, AtomicI32, AtomicUsize, Ordering};
use std::sync::{Mutex, Once};
use std::time::Duration;

use futures::channel::mpsc::UnboundedSender;
use napi_derive_ohos::napi;
use napi_ohos::bindgen_prelude::Unknown;
use napi_ohos::{Error, Result};
use openharmony_ability::{
    AsyncBridge, BridgeCallOptions, BridgeContextRequirement, BridgeMainThreadEvent, BridgePlugin, OpenHarmonyApp, impl_bridge_napi_type,
};
use openharmony_ability_plugin_webview::WebviewBridgePlugin;
use serde_json::{Value, json};

use crate::power::PowerEvent;

const PLUGIN_ID: &str = "rscode.platform-state";

static APP: OnceLock<OpenHarmonyApp> = OnceLock::new();
static SCREEN_LOCKED: AtomicBool = AtomicBool::new(false);
static SCREEN_READER: AtomicBool = AtomicBool::new(false);
static ANIMATIONS_DISABLED: AtomicBool = AtomicBool::new(false);
static ON_BATTERY: AtomicBool = AtomicBool::new(false);
static METERED: AtomicBool = AtomicBool::new(false);
static THERMAL_LEVEL: AtomicI32 = AtomicI32::new(-1);
static WAKE_LOCKS: AtomicUsize = AtomicUsize::new(0);

static POWER_EVENTS: Mutex<Vec<UnboundedSender<PowerEvent>>> = Mutex::new(Vec::new());
static METERED_EVENTS: Mutex<Vec<UnboundedSender<bool>>> = Mutex::new(Vec::new());
static ACCESSIBILITY_EVENTS: Mutex<Vec<UnboundedSender<()>>> = Mutex::new(Vec::new());
static REFRESH_STARTED: Once = Once::new();

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct PlatformStateChangedEvent {
    pub kind: String,
    pub on_battery: Option<bool>,
    pub thermal_level: Option<i32>,
    pub screen_locked: Option<bool>,
    pub screen_reader: Option<bool>,
    pub animations_disabled: Option<bool>,
    pub metered: Option<bool>,
}

impl_bridge_napi_type!(PlatformStateChangedEvent, "rscode.platform-state.ChangedEvent");

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct PlatformStateSnapshotRequest {}

impl_bridge_napi_type!(PlatformStateSnapshotRequest, "rscode.platform-state.SnapshotRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct PlatformStateSnapshotResponse {
    pub on_battery: bool,
    pub thermal_level: i32,
    pub screen_locked: bool,
    pub screen_reader: bool,
    pub animations_disabled: bool,
    pub metered: bool,
}

impl_bridge_napi_type!(PlatformStateSnapshotResponse, "rscode.platform-state.SnapshotResponse");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewBoundsRequest {
    pub handle: u32,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub visible: bool,
    pub interactive: bool,
}

impl_bridge_napi_type!(WebviewBoundsRequest, "rscode.webview-layout.BoundsRequest");

#[napi(object)]
#[derive(Clone, Debug, Default)]
pub struct WebviewEmptyRequest {}

impl_bridge_napi_type!(WebviewEmptyRequest, "rscode.webview-layout.EmptyRequest");

#[napi(object)]
#[derive(Clone, Debug)]
pub struct WebviewLayoutAcknowledgement {
    pub accepted: bool,
}

impl_bridge_napi_type!(WebviewLayoutAcknowledgement, "rscode.webview-layout.Acknowledgement");

pub struct WebviewLayoutBridgePlugin;

impl BridgePlugin for WebviewLayoutBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = "rscode.webview-layout";
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] = &[BridgeContextRequirement::UiContext];
}

pub struct PlatformStateBridgePlugin;

impl BridgePlugin for PlatformStateBridgePlugin {
    type Mode = AsyncBridge;

    const ID: &'static str = PLUGIN_ID;
    const REQUIRED_CONTEXTS: &'static [BridgeContextRequirement] = &[BridgeContextRequirement::Ability];

    fn on_main_thread_event<'env>(&self, event: BridgeMainThreadEvent<'env>) -> Result<Unknown<'env>> {
        match event.name() {
            "state-changed" => {
                let change: PlatformStateChangedEvent = event.decode()?;
                apply_changed(change);
                event.respond(true)
            }
            other => Err(Error::from_reason(format!("Unsupported {PLUGIN_ID} event '{other}'"))),
        }
    }
}

pub(crate) fn install(app: &OpenHarmonyApp) {
    let _ = APP.set(app.clone());
    // GPUI registers its bridge plugins when the platform starts, but the
    // Ability snapshots plugin declarations before the deferred startup runs.
    // Register them here so ohos.files and the rest are declared for ArkTS.
    gpui_ohos::register_bridge_plugins(app);
    if let Err(error) = app.register_plugin(PlatformStateBridgePlugin) {
        log::warn!("Failed to register OHOS platform-state plugin: {error}");
    }
    if let Err(error) = app.register_plugin(WebviewLayoutBridgePlugin) {
        log::warn!("Failed to register OHOS webview-layout plugin: {error}");
    }
    if let Err(error) = app.register_plugin(WebviewBridgePlugin::new()) {
        log::warn!("Failed to register OHOS webview plugin: {error}");
    }
    if let Err(error) = app.register_plugin(gpui_ohos::AudioBridgePlugin) {
        log::warn!("Failed to register OHOS audio plugin: {error}");
    }
}

pub(crate) fn audio_service(cx: &gpui::App) -> Option<gpui_ohos::NativeAudioService> {
    let app = APP.get()?.clone();
    match gpui_ohos::NativeAudioService::new(app, cx.foreground_executor().clone()) {
        Ok(service) => Some(service),
        Err(error) => {
            log::warn!("Failed to create OHOS audio service: {error}");
            None
        }
    }
}

pub(crate) async fn set_webview_bounds(app: &OpenHarmonyApp, handle: u32, x: f64, y: f64, width: f64, height: f64, visible: bool, interactive: bool) -> Result<()> {
    let bridge = app.bridge()?;
    let response = bridge
        .call_async::<WebviewLayoutBridgePlugin, WebviewBoundsRequest, WebviewLayoutAcknowledgement>(
            "set-bounds",
            WebviewBoundsRequest { handle, x, y, width, height, visible, interactive },
            BridgeCallOptions::default(),
        )
        .await?;
    if !response.accepted {
        return Err(Error::from_reason("OHOS webview-layout rejected set-bounds"));
    }
    Ok(())
}

pub(crate) async fn clear_webview_focus(app: &OpenHarmonyApp) -> Result<()> {
    let bridge = app.bridge()?;
    let response = bridge
        .call_async::<WebviewLayoutBridgePlugin, WebviewEmptyRequest, WebviewLayoutAcknowledgement>(
            "clear-focus",
            WebviewEmptyRequest {},
            BridgeCallOptions::default(),
        )
        .await?;
    if !response.accepted {
        return Err(Error::from_reason("OHOS webview-layout rejected clear-focus"));
    }
    Ok(())
}

fn thermal_name(level: i32) -> &'static str {
    match level {
        0 | 1 => "nominal",
        2 => "fair",
        3 | 4 => "serious",
        5..=7 => "critical",
        _ => "unknown",
    }
}

fn send_power_event(method: &'static str, args: Vec<Value>) {
    POWER_EVENTS.lock().unwrap().retain(|sender| sender.unbounded_send((method, args.clone())).is_ok());
}

fn update_on_battery(value: bool) {
    if ON_BATTERY.swap(value, Ordering::Relaxed) != value {
        send_power_event("$onDidChangeOnBatteryPower", vec![json!(value)]);
    }
}

fn update_thermal(level: i32) {
    let previous = THERMAL_LEVEL.swap(level, Ordering::Relaxed);
    if previous >= 0 && thermal_name(previous) != thermal_name(level) {
        send_power_event("$onDidChangeThermalState", vec![json!(thermal_name(level))]);
    }
}

fn notify_accessibility() {
    ACCESSIBILITY_EVENTS.lock().unwrap().retain(|sender| sender.unbounded_send(()).is_ok());
}

fn update_accessibility(screen_reader: Option<bool>, animations_disabled: Option<bool>) {
    let mut changed = false;
    if let Some(value) = screen_reader {
        changed |= SCREEN_READER.swap(value, Ordering::Relaxed) != value;
    }
    if let Some(value) = animations_disabled {
        changed |= ANIMATIONS_DISABLED.swap(value, Ordering::Relaxed) != value;
    }
    if changed {
        notify_accessibility();
    }
}

fn update_metered(value: bool) {
    if METERED.swap(value, Ordering::Relaxed) != value {
        METERED_EVENTS.lock().unwrap().retain(|sender| sender.unbounded_send(value).is_ok());
    }
}

fn apply_changed(change: PlatformStateChangedEvent) {
    match change.kind.as_str() {
        "suspend" => send_power_event("$onDidSuspend", Vec::new()),
        "resume" => send_power_event("$onDidResume", Vec::new()),
        "shutdown" => send_power_event("$onWillShutdown", Vec::new()),
        "screen-locked" => {
            SCREEN_LOCKED.store(true, Ordering::Relaxed);
            send_power_event("$onDidLockScreen", Vec::new());
        }
        "screen-unlocked" => {
            SCREEN_LOCKED.store(false, Ordering::Relaxed);
            send_power_event("$onDidUnlockScreen", Vec::new());
        }
        "battery" => {
            if let Some(value) = change.on_battery {
                update_on_battery(value);
            }
        }
        "thermal" => {
            if let Some(level) = change.thermal_level {
                update_thermal(level);
            }
        }
        "accessibility" => update_accessibility(change.screen_reader, change.animations_disabled),
        "network" => {
            if let Some(value) = change.metered {
                update_metered(value);
            }
        }
        "snapshot" => {
            if let Some(locked) = change.screen_locked {
                SCREEN_LOCKED.store(locked, Ordering::Relaxed);
            }
            if let Some(value) = change.on_battery {
                update_on_battery(value);
            }
            if let Some(level) = change.thermal_level {
                update_thermal(level);
            }
            update_accessibility(change.screen_reader, change.animations_disabled);
            if let Some(value) = change.metered {
                update_metered(value);
            }
        }
        other => log::debug!("OHOS platform-state: ignoring unknown event kind '{other}'"),
    }
}

fn apply_snapshot(snapshot: PlatformStateSnapshotResponse) {
    log::info!(
        "OHOS platform-state snapshot: on_battery={}, thermal_level={}, screen_locked={}, screen_reader={}, animations_disabled={}, metered={}",
        snapshot.on_battery,
        snapshot.thermal_level,
        snapshot.screen_locked,
        snapshot.screen_reader,
        snapshot.animations_disabled,
        snapshot.metered
    );
    SCREEN_LOCKED.store(snapshot.screen_locked, Ordering::Relaxed);
    update_on_battery(snapshot.on_battery);
    update_thermal(snapshot.thermal_level);
    update_accessibility(Some(snapshot.screen_reader), Some(snapshot.animations_disabled));
    update_metered(snapshot.metered);
}

fn start_refresh() {
    REFRESH_STARTED.call_once(|| {
        let _ = std::thread::Builder::new().name("ohos-platform-state".into()).spawn(|| {
            let Some(app) = APP.get().cloned() else { return };
            for attempt in 0..10 {
                let result = match app.bridge() {
                    Ok(bridge) => futures::executor::block_on(bridge.call_async::<PlatformStateBridgePlugin, PlatformStateSnapshotRequest, PlatformStateSnapshotResponse>(
                        "snapshot",
                        PlatformStateSnapshotRequest {},
                        BridgeCallOptions::default(),
                    )),
                    Err(error) => Err(error),
                };
                match result {
                    Ok(snapshot) => {
                        apply_snapshot(snapshot);
                        return;
                    }
                    Err(error) => {
                        if attempt == 9 {
                            log::warn!("OHOS platform-state snapshot failed: {error}");
                        } else {
                            std::thread::sleep(Duration::from_millis(200));
                        }
                    }
                }
            }
        });
    });
}

pub(crate) fn watch_power(events: UnboundedSender<PowerEvent>) {
    POWER_EVENTS.lock().unwrap().push(events);
    start_refresh();
}

pub(crate) fn watch_metered(updates: UnboundedSender<bool>) {
    let _ = updates.unbounded_send(metered());
    METERED_EVENTS.lock().unwrap().push(updates);
    start_refresh();
}

pub(crate) fn watch_accessibility(changed: UnboundedSender<()>) {
    ACCESSIBILITY_EVENTS.lock().unwrap().push(changed);
    start_refresh();
}

pub(crate) fn screen_locked() -> bool {
    SCREEN_LOCKED.load(Ordering::Relaxed)
}

pub(crate) fn screen_reader() -> bool {
    SCREEN_READER.load(Ordering::Relaxed)
}

pub(crate) fn animations_disabled() -> bool {
    ANIMATIONS_DISABLED.load(Ordering::Relaxed)
}

pub(crate) fn on_battery_power() -> bool {
    ON_BATTERY.load(Ordering::Relaxed)
}

pub(crate) fn thermal_state() -> &'static str {
    thermal_name(THERMAL_LEVEL.load(Ordering::Relaxed))
}

pub(crate) fn metered() -> bool {
    METERED.load(Ordering::Relaxed)
}

pub(crate) fn acquire_wake_lock() {
    if WAKE_LOCKS.fetch_add(1, Ordering::AcqRel) == 0 {
        gpui_ohos::set_keep_screen_on(true);
    }
}

pub(crate) fn release_wake_lock() {
    let previous = WAKE_LOCKS.fetch_sub(1, Ordering::AcqRel);
    if previous == 1 {
        gpui_ohos::set_keep_screen_on(false);
    } else if previous == 0 {
        WAKE_LOCKS.store(0, Ordering::Release);
    }
}
