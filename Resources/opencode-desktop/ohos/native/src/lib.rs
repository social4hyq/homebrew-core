//! OpenHarmony NAPI host for OpenCode Desktop (native Rune application).
//!
//! Mirrors the `#[openharmony_ability_derive::ability]` entry point on the
//! `openharmony-ability` 1.0.0-beta.6 API used by the Rune OHOS window backend.

use std::cell::RefCell;
use std::collections::HashMap;
use std::sync::{LazyLock, OnceLock};

use napi_ohos::bindgen_prelude::{Object, ObjectRef, Unknown};
use openharmony_ability::arkui::ArkUIHandle;
use openharmony_ability::{ApplicationLifecycle, OpenHarmonyApp};

// Keep the vendored mimalloc allocator (and the `mi_*` C symbols opencode-desktop calls)
// linked into this cdylib, matching the desktop binary's `main.rs`.
#[global_allocator]
static GLOBAL_ALLOC: mimalloc::MiMalloc = mimalloc::MiMalloc;

static APP: LazyLock<OpenHarmonyApp> = LazyLock::new(OpenHarmonyApp::new);
static APP_CONFIGURED: OnceLock<()> = OnceLock::new();

thread_local! {
    static ROOT_NODES: RefCell<HashMap<u32, (String, openharmony_ability::arkui::RootNode)>> =
        RefCell::new(HashMap::new());
}

fn opencode_app(app: OpenHarmonyApp) {
    ohos_hilog_binding::log::init_once(
        ohos_hilog_binding::log::Config::default()
            .with_max_level(log::LevelFilter::Info)
            .with_tag("OpenCode"),
    );
    // On this HarmonyPC device the host user profile is shared with the local `opencode` service
    // and the user's projects. Keep Rune's config/data/cache/state and default Documents/Default
    // Project in the host home so the sidecar server sees the same paths; fall back to the
    // Ability sandbox only when the host home is not available/writable.
    let host_home = std::path::Path::new("/storage/Users/currentUser");
    let sandbox_base = app.init_context().base_path.filter(|base| !base.is_empty());
    let host_ok = host_home.is_dir()
        && std::fs::create_dir_all(host_home.join(".local/share/rune-opencode")).is_ok()
        && std::fs::create_dir_all(host_home.join("Documents")).is_ok();
    // SAFETY: called once on the ArkTS UI thread before Rune resolves its dirs or spawns threads.
    unsafe {
        if host_ok {
            log::info!("OpenCode Desktop: using host home {}", host_home.display());
            std::env::set_var("HOME", host_home);
            std::env::remove_var("RUNE_DIRS_ROOT");
            let data = std::env::var_os("XDG_DATA_HOME")
                .filter(|value| !value.is_empty())
                .map(std::path::PathBuf::from)
                .filter(|path| path.is_absolute())
                .unwrap_or_else(|| host_home.join(".local/share"));
            std::env::set_var("HEX_APPLICATION_SUPPORT_DIR", data.join("rune-opencode/hex"));
            // Avoid partial-damage swapchain artifacts on the OHOS Vulkan backend.
            if std::env::var_os("RUNE_WHOLE_FRAMES").is_none() {
                std::env::set_var("RUNE_WHOLE_FRAMES", "1");
            }
            let brew = "/storage/Users/currentUser/.harmonybrew/bin:/storage/Users/currentUser/.harmonybrew/sbin";
            let path = std::env::var_os("PATH").unwrap_or_default();
            let path = path.to_string_lossy();
            if !path.split(':').any(|p| p == "/storage/Users/currentUser/.harmonybrew/bin") {
                std::env::set_var("PATH", format!("{brew}:{path}"));
            }
        } else if let Some(base) = sandbox_base {
            log::info!("OpenCode Desktop: host home unavailable; using sandbox root {base}");
            std::env::set_var("HEX_APPLICATION_SUPPORT_DIR", std::path::Path::new(&base).join("data/hex"));
            std::env::set_var("RUNE_DIRS_ROOT", base);
        }
    }
    log::info!(
        "OpenCode Desktop: env HOME={:?} PATH={:?} RUNE_DIRS_ROOT={:?} BUNDLED_CLI={:?} BUNDLED_HEX={:?} HEX_SUPPORT={:?}",
        std::env::var("HOME").ok(),
        std::env::var("PATH").ok(),
        std::env::var("RUNE_DIRS_ROOT").ok(),
        std::env::var("OPENCODE_DESKTOP_BUNDLED_CLI").ok(),
        std::env::var("OPENCODE_DESKTOP_BUNDLED_HEX").ok(),
        std::env::var("HEX_APPLICATION_SUPPORT_DIR").ok(),
    );
    log::info!("OpenCode Desktop: installing Rune OHOS app");
    rune::ohos::install_app(app);
    log::info!("OpenCode Desktop: run_native start");
    opencode_desktop::run_native();
    log::info!("OpenCode Desktop: run_native returned to ArkTS");
}

#[napi_derive_ohos::napi]
pub fn on_back_press_intercept() -> bool {
    (*APP).get_back_press_interceptor()
}

#[napi_derive_ohos::napi]
pub fn init<'a>(
    env: &'a napi_ohos::Env,
    bindings: ObjectRef,
    bridge_owner: String,
    #[napi(ts_arg_type = "AbilityInitContext")] context: Option<Object<'a>>,
) -> napi_ohos::Result<ApplicationLifecycle<'a>> {
    let init_context = openharmony_ability::AbilityInitContext::from_object(context.as_ref())?;
    log::info!("OpenCode Desktop: init bridge session");
    openharmony_ability::attach_bridge_session(env, bindings, &bridge_owner, &APP)?;
    (*APP).set_init_context(init_context);
    let lifecycle_handle = openharmony_ability::create_lifecycle_handle(env, (*APP).clone())?;
    Ok(lifecycle_handle)
}

#[napi_derive_ohos::napi]
pub fn start_desktop(bundled_cli: String, bundled_hex: String) {
    APP_CONFIGURED.get_or_init(|| {
        // SAFETY: the initial ArkTS call sets these before spawning Rune threads.
        unsafe {
            if !bundled_cli.is_empty() {
                std::env::set_var("OPENCODE_DESKTOP_BUNDLED_CLI", bundled_cli);
            }
            if !bundled_hex.is_empty() {
                std::env::set_var("OPENCODE_DESKTOP_BUNDLED_HEX", bundled_hex);
            }
        }
        opencode_app((*APP).clone());
    });
}

#[napi_derive_ohos::napi]
pub fn hex_enabled() -> bool {
    std::env::var_os("HEX_APPLICATION_SUPPORT_DIR")
        .is_some_and(|dir| std::path::Path::new(&dir).join("enabled").is_file())
}

#[napi_derive_ohos::napi]
pub fn dispose_bridge(bridge_owner: String) {
    (*APP).release_bridge_session(&bridge_owner);
}

#[napi_derive_ohos::napi]
pub fn on_bridge_sync_event<'a>(
    env: &'a napi_ohos::Env,
    plugin_id: String,
    event: String,
    request_type_name: String,
    response_type_name: String,
    value: Unknown<'a>,
) -> napi_ohos::Result<Unknown<'a>> {
    let event = openharmony_ability::BridgeMainThreadEvent::new(
        env,
        plugin_id,
        event,
        request_type_name,
        response_type_name,
        value,
    )?;
    (*APP).dispatch_bridge_main_thread_event(event)
}

#[napi_derive_ohos::napi]
pub fn on_bridge_lifecycle(kind: String) -> napi_ohos::Result<()> {
    let event = openharmony_ability::PluginLifecycleEvent::from_arkts(&kind)?;
    (*APP).dispatch_plugin_lifecycle(event)
}

#[napi_derive_ohos::napi]
pub fn render<'a>(
    env: &'a napi_ohos::Env,
    #[napi(ts_arg_type = "NodeContent")] slot: ArkUIHandle,
    render_owner: String,
    native_window_id: Option<i32>,
) -> napi_ohos::Result<()> {
    if render_owner.is_empty() {
        return Err(napi_ohos::Error::from_reason("renderOwner must not be empty"));
    }
    log::info!("render: start owner={render_owner} native_window_id={native_window_id:?}");
    if ROOT_NODES.with(|nodes| nodes.borrow().contains_key(&0)) {
        return Err(napi_ohos::Error::from_reason(
            "This native module is already rendered by another DefaultXComponent",
        ));
    }
    let root = openharmony_ability::render(
        env,
        slot,
        render_owner.clone(),
        (*APP).clone(),
        native_window_id.unwrap_or(0),
    )?;
    log::info!("render: ability render returned");
    ROOT_NODES.with(|nodes| {
        nodes.borrow_mut().insert(0, (render_owner, root));
    });
    log::info!("render: root stored, returning");
    Ok(())
}

#[napi_derive_ohos::napi]
pub fn render_window<'a>(
    env: &'a napi_ohos::Env,
    #[napi(ts_arg_type = "NodeContent")] slot: ArkUIHandle,
    render_owner: String,
    window_id: u32,
    native_window_id: Option<i32>,
) -> napi_ohos::Result<()> {
    if window_id == 0 || render_owner.is_empty() {
        return Err(napi_ohos::Error::from_reason(
            "A sub-window needs a positive window ID and render owner",
        ));
    }
    if ROOT_NODES.with(|nodes| nodes.borrow().contains_key(&window_id)) {
        return Err(napi_ohos::Error::from_reason("This sub-window is already rendered"));
    }
    let root = openharmony_ability::render_for_window(
        env,
        slot,
        render_owner.clone(),
        (*APP).clone(),
        i64::from(window_id),
        native_window_id.unwrap_or(0),
    )?;
    ROOT_NODES.with(|nodes| {
        nodes.borrow_mut().insert(window_id, (render_owner, root));
    });
    Ok(())
}

#[napi_derive_ohos::napi]
pub fn notify_native_window_close(window_id: u32) {
    if window_id > 0 {
        (*APP).dispatch_sub_window_closed(i64::from(window_id));
    }
}

#[napi_derive_ohos::napi]
pub fn dispose_render(render_owner: String) {
    let removed = ROOT_NODES.with(|nodes| {
        let mut nodes = nodes.borrow_mut();
        let mut ids: Vec<u32> = nodes
            .iter()
            .filter_map(|(&id, (owner, _))| (owner == &render_owner).then_some(id))
            .collect();
        ids.sort_unstable();
        ids.into_iter()
            .filter_map(|id| nodes.remove(&id))
            .collect::<Vec<_>>()
    });
    for (owner, root) in removed {
        (*APP).release_render(&owner);
        drop(root);
    }
}

#[napi_derive_ohos::napi]
pub fn dispose_all_renders() {
    let removed = ROOT_NODES.with(|nodes| {
        let mut nodes = nodes.borrow_mut();
        let mut removed = Vec::with_capacity(nodes.len());
        if let Some(main) = nodes.remove(&0) {
            removed.push(main);
        }
        removed.extend(nodes.drain().map(|(_, entry)| entry));
        removed
    });
    for (owner, root) in removed {
        (*APP).release_render(&owner);
        drop(root);
    }
}

static UC_MENU_JSON: std::sync::LazyLock<std::sync::Arc<std::sync::Mutex<Option<String>>>> =
    std::sync::LazyLock::new(|| std::sync::Arc::new(std::sync::Mutex::new(None)));

#[napi_derive_ohos::napi]
pub fn request_uc_menu_model() -> bool {
    let Some(handle) = opencode_desktop::ohos_menubar_handle() else {
        return false;
    };
    let slot = std::sync::Arc::clone(&UC_MENU_JSON);
    handle.update(move |s, _tx| {
        let json = opencode_desktop::ohos_menu_json(s);
        if let Ok(mut guard) = slot.lock() {
            *guard = Some(json);
        }
    });
    handle.wake();
    true
}

#[napi_derive_ohos::napi]
pub fn take_uc_menu_model() -> String {
    UC_MENU_JSON
        .lock()
        .ok()
        .and_then(|mut guard| guard.take())
        .unwrap_or_default()
}

#[napi_derive_ohos::napi]
pub fn run_uc_menu_item(item_id: String) -> bool {
    let Some(handle) = opencode_desktop::ohos_menubar_handle() else {
        return false;
    };
    handle.update(move |s, tx| {
        opencode_desktop::ohos_menu_pick(s, &item_id, tx);
    });
    handle.wake();
    true
}

static UC_THEME_JSON: std::sync::LazyLock<std::sync::Arc<std::sync::Mutex<Option<String>>>> =
    std::sync::LazyLock::new(|| std::sync::Arc::new(std::sync::Mutex::new(None)));

#[napi_derive_ohos::napi]
pub fn request_uc_theme() -> bool {
    let Some(handle) = opencode_desktop::ohos_menubar_handle() else {
        return false;
    };
    let slot = std::sync::Arc::clone(&UC_THEME_JSON);
    handle.update(move |s, _tx| {
        let json = opencode_desktop::ohos_theme_json(s);
        if let Ok(mut guard) = slot.lock() {
            *guard = Some(json);
        }
    });
    handle.wake();
    true
}

#[napi_derive_ohos::napi]
pub fn take_uc_theme() -> String {
    UC_THEME_JSON
        .lock()
        .ok()
        .and_then(|mut guard| guard.take())
        .unwrap_or_default()
}

#[napi_derive_ohos::napi]
pub fn set_system_dark(dark: bool) {
    rune::runtime::system_settings::RUNTIME_SYSTEM_DARK
        .store(dark, std::sync::atomic::Ordering::Relaxed);
    rune::ohos::set_system_dark(dark);
}
