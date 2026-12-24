//! OpenHarmony Ability entry point for the Warp OSS desktop client.

use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use openharmony_ability_plugin_notification::NotificationBridgePlugin;
use warp_core::AppId;
use warp_core::channel::{Channel, ChannelConfig, ChannelState, OzConfig, WarpServerConfig};
use winit_ohos::ability::{OpenHarmonyApp, ability};

const DIAGNOSTICS_FILE_NAME: &str = "warp-oss.log.diagnostics";
const DIAGNOSTICS_MAX_BYTES: u64 = 512 * 1024;

static DIAGNOSTICS_PATH: OnceLock<PathBuf> = OnceLock::new();
static DIAGNOSTICS_LOCK: std::sync::Mutex<()> = std::sync::Mutex::new(());
static PANIC_COUNTER: AtomicU64 = AtomicU64::new(0);

fn timestamp() -> String {
    match SystemTime::now().duration_since(UNIX_EPOCH) {
        Ok(duration) => format!("{}.{:03}", duration.as_secs(), duration.subsec_millis()),
        Err(_) => "0.000".to_owned(),
    }
}

fn init_diagnostics(state_dir: &Path) {
    let _ = std::fs::create_dir_all(state_dir);
    let path = state_dir.join(DIAGNOSTICS_FILE_NAME);
    if let Ok(metadata) = std::fs::metadata(&path)
        && metadata.len() > DIAGNOSTICS_MAX_BYTES
    {
        let _ = std::fs::rename(&path, path.with_file_name(format!("{DIAGNOSTICS_FILE_NAME}.old")));
    }
    let _ = DIAGNOSTICS_PATH.set(path);
}

fn append_diagnostics(message: &str) {
    let Some(path) = DIAGNOSTICS_PATH.get() else {
        return;
    };
    let _guard = DIAGNOSTICS_LOCK
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner());
    let Ok(mut file) = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
    else {
        return;
    };
    let _ = writeln!(file, "{} [pid {}] {}", timestamp(), std::process::id(), message);
    let _ = file.flush();
    let _ = file.sync_data();
}

fn diag_info(message: impl AsRef<str>) {
    let message = message.as_ref();
    append_diagnostics(&format!("INFO {message}"));
    ohos_hilog_binding::info(format!("warp-ohos: {message}"));
}

fn diag_error(message: impl AsRef<str>) {
    let message = message.as_ref();
    append_diagnostics(&format!("ERROR {message}"));
    ohos_hilog_binding::error(format!("warp-ohos: {message}"));
}

#[ability]
fn warp_ohos_ability(app: OpenHarmonyApp) {
    ohos_hilog_binding::set_global_options(ohos_hilog_binding::LogOptions {
        domain: 0xd0000,
        tag: "WarpOHOS",
    });
    let root = app
        .pref_path()
        .or_else(|| app.base_path())
        .map(PathBuf::from);

    if let Some(root) = &root {
        let state_dir = root.join("warp-home/.local/state/warp-oss");
        init_diagnostics(&state_dir);
    }

    diag_info(format!(
        "ability init base={:?} pref={:?} module={:?} sdk_api={} diagnostics={:?}",
        app.base_path(),
        app.pref_path(),
        app.module_name(),
        openharmony_ability::version::sdk_api_version(),
        DIAGNOSTICS_PATH.get()
    ));

    let previous_hook = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        let panic_number = PANIC_COUNTER.fetch_add(1, Ordering::Relaxed);
        let location = info
            .location()
            .map(|location| format!("{}:{}:{}", location.file(), location.line(), location.column()))
            .unwrap_or_else(|| "<unknown>".to_owned());
        let payload = if let Some(payload) = info.payload().downcast_ref::<&str>() {
            (*payload).to_owned()
        } else if let Some(payload) = info.payload().downcast_ref::<String>() {
            payload.clone()
        } else {
            "<non-string panic payload>".to_owned()
        };
        let thread_name = std::thread::current()
            .name()
            .unwrap_or("<unnamed>")
            .to_owned();
        let backtrace = std::backtrace::Backtrace::force_capture();
        let record = format!(
            "PANIC #{panic_number} thread={thread_name} location={location} payload={payload}\n{backtrace}"
        );
        append_diagnostics(&record);
        ohos_hilog_binding::fatal(format!("warp-ohos: {record}"));
        previous_hook(info);
    }));

    if let Some(root) = root {
        let _ = std::fs::create_dir_all(&root);
        let home = root.join("warp-home");
        let resources = root.join("warp-resources");
        let _ = std::fs::create_dir_all(&home);
        let _ = std::fs::create_dir_all(&resources);
        let _ = std::fs::create_dir_all(home.join(".config"));
        let _ = std::fs::create_dir_all(home.join(".local/share"));
        let _ = std::fs::create_dir_all(home.join(".local/state"));
        let _ = std::fs::create_dir_all(home.join(".cache"));
        unsafe {
            std::env::set_var("HOME", &home);
            std::env::set_var("WARP_RESOURCES_DIR", &resources);
            std::env::set_var("XDG_CONFIG_HOME", home.join(".config"));
            std::env::set_var("XDG_DATA_HOME", home.join(".local/share"));
            std::env::set_var("XDG_STATE_HOME", home.join(".local/state"));
            std::env::set_var("XDG_CACHE_HOME", home.join(".cache"));
            let shell_dir = "/storage/Users/currentUser/.harmonybrew/bin";
            let path = std::env::var("PATH").unwrap_or_default();
            if !path.split(':').any(|p| p == shell_dir) {
                std::env::set_var("PATH", format!("{shell_dir}:{path}:/system/bin:/bin"));
            }
            let zsh = format!("{shell_dir}/zsh");
            if std::path::Path::new(&zsh).exists() {
                std::env::set_var("SHELL", &zsh);
                std::env::set_var("WARP_SHELL_PATH", &zsh);
                let libs = [
                    "/storage/Users/currentUser/.harmonybrew/opt/pcre2/lib",
                    "/storage/Users/currentUser/.harmonybrew/opt/ncurses/lib",
                ]
                .into_iter()
                .filter(|p| std::path::Path::new(p).exists())
                .collect::<Vec<_>>()
                .join(":");
                if !libs.is_empty() {
                    let old = std::env::var("LD_LIBRARY_PATH").unwrap_or_default();
                    std::env::set_var(
                        "LD_LIBRARY_PATH",
                        if old.is_empty() { libs } else { format!("{libs}:{old}") },
                    );
                }
            } else if std::path::Path::new("/system/bin/sh").exists() {
                std::env::set_var("SHELL", "/system/bin/sh");
            }
            std::env::set_var("TERM", "xterm-256color");
            std::env::set_var("COLORTERM", "truecolor");
        }
        diag_info(format!("HOME set to {}", home.display()));
    }

    let default_working_dir = Path::new("/storage/Users/currentUser");
    if default_working_dir.is_dir() {
        unsafe {
            std::env::set_var("WARP_INITIAL_WORKING_DIR", default_working_dir);
        }
        diag_info(format!(
            "default shell working directory set to {}",
            default_working_dir.display()
        ));
    } else {
        diag_error("default shell working directory /storage/Users/currentUser is unavailable");
    }

    if let Err(error) = app.set_touch_input_delivery(
        winit_ohos::ability::TouchInputDelivery::ArkUiGestures,
    ) {
        diag_error(format!("failed to configure touch input delivery: {error}"));
    }

    if let Err(error) = app.register_plugin(NotificationBridgePlugin) {
        diag_error(format!("failed to register notification plugin: {error}"));
    }
    if let Err(error) =
        app.register_plugin(warpui::windowing::winit::ohos_system::WarpSystemBridgePlugin)
    {
        diag_error(format!("failed to register warp system plugin: {error}"));
    }
    warpui::windowing::winit::set_openharmony_app(app);

    let mut state = ChannelState::new(
        Channel::Oss,
        ChannelConfig {
            app_id: AppId::new("dev", "warp", "WarpOss"),
            logfile_name: "warp-oss.log".into(),
            server_config: WarpServerConfig::production(),
            oz_config: OzConfig::production(),
            telemetry_config: None,
            crash_reporting_config: None,
            autoupdate_config: None,
            mcp_static_config: None,
        },
    );
    if cfg!(debug_assertions) {
        state = state.with_additional_features(warp_features::DEBUG_FLAGS);
    }
    ChannelState::set(state);

    if let Ok(resources) = std::env::var("WARP_RESOURCES_DIR") {
        let resources = std::path::PathBuf::from(resources);
        let schema_path = resources.join("settings_schema.json");
        let version_marker = resources.join(".settings-schema-version");
        let bundled_version =
            std::fs::read_to_string(resources.join(".bundled-version")).unwrap_or_default();
        let schema_is_current = schema_path
            .metadata()
            .map(|metadata| metadata.len() > 0)
            .unwrap_or(false)
            && !bundled_version.is_empty()
            && std::fs::read_to_string(&version_marker).ok().as_deref()
                == Some(bundled_version.as_str());
        if schema_is_current {
            diag_info("settings schema is current; skipping regeneration");
        } else {
            match warp::write_settings_schema(&schema_path) {
                Ok(()) => {
                    let _ = std::fs::write(&version_marker, bundled_version);
                    diag_info(format!("wrote settings schema to {}", schema_path.display()));
                }
                Err(err) => diag_error(format!("failed to write settings schema: {err:#}")),
            }
        }
    }

    diag_info("starting warp::run");
    match warp::run() {
        Ok(()) => diag_info("warp::run returned"),
        Err(err) => diag_error(format!("warp::run failed: {err:#}")),
    }
}

/// Forward ArkUI axis events (touchpad two-finger scroll and mouse wheel)
/// captured by the hosting page into Warp's winit event loop.
#[napi_derive_ohos::napi]
pub fn dispatch_axis_scroll(window_id: i32, x: f64, y: f64, vertical: f64, horizontal: f64) {
    warpui::windowing::winit::ohos::push_axis_scroll(
        i64::from(window_id),
        x as f32,
        y as f32,
        -horizontal as f32,
        -vertical as f32,
    );
}
