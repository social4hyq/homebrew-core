//! OpenHarmony platform glue for the winit backend.

use parking_lot::Mutex;

use crate::clipboard::ClipboardContent;
use crate::Clipboard;

#[cfg(target_env = "ohos")]
static OHOS_APP: Mutex<Option<openharmony_ability::OpenHarmonyApp>> = Mutex::new(None);

#[cfg(target_env = "ohos")]
static SCREEN_READER_STATE: std::sync::atomic::AtomicU8 = std::sync::atomic::AtomicU8::new(0);

#[cfg(target_env = "ohos")]
static MICROPHONE_STATE: std::sync::atomic::AtomicU8 = std::sync::atomic::AtomicU8::new(0);

#[cfg(target_env = "ohos")]
pub(crate) fn set_microphone_enabled(enabled: bool) {
    MICROPHONE_STATE.store(
        if enabled { 2 } else { 1 },
        std::sync::atomic::Ordering::Relaxed,
    );
}

#[cfg(target_env = "ohos")]
pub(crate) fn microphone_access_state() -> Option<crate::platform::MicrophoneAccessState> {
    match MICROPHONE_STATE.load(std::sync::atomic::Ordering::Relaxed) {
        1 => Some(crate::platform::MicrophoneAccessState::Denied),
        2 => Some(crate::platform::MicrophoneAccessState::Authorized),
        _ => None,
    }
}

#[cfg(target_env = "ohos")]
pub(crate) fn set_screen_reader_enabled(enabled: bool) {
    SCREEN_READER_STATE.store(
        if enabled { 2 } else { 1 },
        std::sync::atomic::Ordering::Relaxed,
    );
    super::ohos_accessibility::on_screen_reader_state_changed(enabled);
}

#[cfg(target_env = "ohos")]
pub(crate) fn is_screen_reader_enabled() -> Option<bool> {
    match SCREEN_READER_STATE.load(std::sync::atomic::Ordering::Relaxed) {
        1 => Some(false),
        2 => Some(true),
        _ => None,
    }
}

#[cfg(target_env = "ohos")]
pub(crate) fn announce_accessibility(text: String) {
    if is_screen_reader_enabled() != Some(true) || text.trim().is_empty() {
        return;
    }
    spawn_plugin_task("Accessibility announcement", move |app| {
        let client = match super::ohos_system::WarpSystemClient::new(&app) {
            Ok(client) => client,
            Err(error) => {
                log::warn!("OHOS accessibility announcement client unavailable: {error}");
                return;
            }
        };
        match futures::executor::block_on(client.announce(text)) {
            Ok(true) => {}
            Ok(false) => log::warn!("OHOS accessibility announcement was not accepted"),
            Err(error) => log::warn!("OHOS accessibility announcement failed: {error}"),
        }
    });
}

#[cfg(target_env = "ohos")]
#[derive(Clone, Debug)]
pub enum OhosSystemAction {
    NewWindow,
    Quit,
    Shortcut(String),
    OpenUri(String),
    RootAction(String),
    MenuClick {
        id: String,
    },
    MenuOpened {
        window_id: String,
    },
    Scroll {
        raw_window_id: i64,
        x: f32,
        y: f32,
        delta_x: f32,
        delta_y: f32,
        precise: bool,
    },
}

#[cfg(target_env = "ohos")]
static SYSTEM_ACTIONS: Mutex<std::collections::VecDeque<OhosSystemAction>> =
    Mutex::new(std::collections::VecDeque::new());

#[cfg(target_env = "ohos")]
pub fn push_system_action(action: OhosSystemAction) {
    SYSTEM_ACTIONS.lock().push_back(action);
    if let Some(app) = openharmony_app() {
        app.create_waker().wake();
    }
}

#[cfg(target_env = "ohos")]
pub(crate) fn take_system_actions() -> Vec<OhosSystemAction> {
    SYSTEM_ACTIONS.lock().drain(..).collect()
}

#[cfg(target_env = "ohos")]
pub fn push_axis_scroll(
    raw_window_id: i64,
    x: f32,
    y: f32,
    delta_x: f32,
    delta_y: f32,
) {
    if delta_x == 0.0 && delta_y == 0.0 {
        return;
    }
    log::info!(
        "OHOS axis scroll window={raw_window_id} x={x:.1} y={y:.1} dx={delta_x:.2} dy={delta_y:.2}"
    );
    push_system_action(OhosSystemAction::Scroll {
        raw_window_id,
        x,
        y,
        delta_x,
        delta_y,
        precise: true,
    });
}

#[cfg(target_env = "ohos")]
pub(crate) fn hide_root_window_to_tray() -> bool {
    spawn_plugin_task("Hide to tray", |app| {
        let client = match super::ohos_system::WarpSystemClient::new(&app) {
            Ok(client) => client,
            Err(error) => {
                log::warn!("OHOS hide-to-tray client unavailable: {error}");
                return;
            }
        };
        match futures::executor::block_on(client.hide_to_tray()) {
            Ok(true) => log::info!("OHOS root window hidden to tray"),
            Ok(false) => log::warn!("OHOS hide-to-tray was not accepted"),
            Err(error) => log::warn!("OHOS hide-to-tray failed: {error}"),
        }
    })
}

#[cfg(target_env = "ohos")]
pub(crate) fn show_window_from_tray() -> bool {
    spawn_plugin_task("Show window", |app| {
        let client = match super::ohos_system::WarpSystemClient::new(&app) {
            Ok(client) => client,
            Err(error) => {
                log::warn!("OHOS show-window client unavailable: {error}");
                return;
            }
        };
        match futures::executor::block_on(client.show_window()) {
            Ok(true) => {}
            Ok(false) => log::warn!("OHOS show-window was not accepted"),
            Err(error) => log::warn!("OHOS show-window failed: {error}"),
        }
    })
}

#[cfg(target_env = "ohos")]
static IME_OPEN: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);

#[cfg(target_env = "ohos")]
struct PendingImeKeyConsumptionFix {
    window_id: i64,
    not_before: std::time::Instant,
}

#[cfg(target_env = "ohos")]
struct ImeKeyConsumptionFixState {
    pending: Vec<PendingImeKeyConsumptionFix>,
    applied: Vec<i64>,
}

#[cfg(target_env = "ohos")]
static IME_KEY_CONSUMPTION_FIX_STATE: Mutex<ImeKeyConsumptionFixState> =
    Mutex::new(ImeKeyConsumptionFixState {
        pending: Vec::new(),
        applied: Vec::new(),
    });

#[cfg(target_env = "ohos")]
pub fn set_openharmony_app(app: openharmony_ability::OpenHarmonyApp) {
    *OHOS_APP.lock() = Some(app);
    register_menu_event_listeners();
    super::ohos_display::ensure_listeners();
    super::ohos_display::refresh_and_log("initial");
}

#[cfg(target_env = "ohos")]
fn register_menu_event_listeners() {
    use std::sync::Once;
    static ONCE: Once = Once::new();
    ONCE.call_once(|| {
        let (click_tx, click_rx) = crossbeam_channel::unbounded::<String>();
        let (open_tx, open_rx) =
            crossbeam_channel::unbounded::<openharmony_ability_plugin_menu::MenuOpenEvent>();
        openharmony_ability_plugin_menu::register_menu_event_sender(click_tx);
        openharmony_ability_plugin_menu::register_menu_open_event_sender(open_tx);
        let spawn_result = std::thread::Builder::new()
            .name("ohos-menu-events".to_owned())
            .spawn(move || {
                loop {
                    crossbeam_channel::select! {
                        recv(click_rx) -> message => match message {
                            Ok(id) => push_system_action(OhosSystemAction::MenuClick { id }),
                            Err(_) => break,
                        },
                        recv(open_rx) -> message => match message {
                            Ok(event) => push_system_action(OhosSystemAction::MenuOpened {
                                window_id: event.window_id,
                            }),
                            Err(_) => break,
                        },
                    }
                }
            });
        if let Err(error) = spawn_result {
            log::warn!("OHOS menu event listener failed to start: {error}");
        }
    });
}

#[cfg(target_env = "ohos")]
static MENU_SYNC_SENDER: Mutex<Option<std::sync::mpsc::Sender<(String, String)>>> =
    Mutex::new(None);

#[cfg(target_env = "ohos")]
static WINDOW_MENU_KEYS: Mutex<Option<std::collections::HashMap<crate::WindowId, String>>> =
    Mutex::new(None);

#[cfg(target_env = "ohos")]
pub(crate) fn register_window_menu_key(
    window_id: crate::WindowId,
    winit_window_id: winit::window::WindowId,
) {
    WINDOW_MENU_KEYS
        .lock()
        .get_or_insert_with(std::collections::HashMap::new)
        .insert(window_id, super::ohos_menu::window_key(winit_window_id));
}

#[cfg(target_env = "ohos")]
pub(crate) fn unregister_window_menu_key(window_id: crate::WindowId) {
    if let Some(keys) = WINDOW_MENU_KEYS.lock().as_mut() {
        keys.remove(&window_id);
    }
}

/// Opens the native application menu popup for `window_id` at content-local
/// logical coordinates.
#[cfg(target_env = "ohos")]
pub fn popup_app_menu(window_id: crate::WindowId, x: f64, y: f64) -> bool {
    let window_key = WINDOW_MENU_KEYS
        .lock()
        .as_ref()
        .and_then(|keys| keys.get(&window_id).cloned());
    let Some(window_key) = window_key else {
        log::warn!("OHOS popup_app_menu: unknown window {window_id}");
        return false;
    };
    spawn_plugin_task("Show app menu", move |app| {
        let client = match openharmony_ability_plugin_menu::MenuClient::new(&app) {
            Ok(client) => client,
            Err(error) => {
                log::warn!("OHOS menu client unavailable: {error}");
                return;
            }
        };
        let request = openharmony_ability_plugin_menu::MenuPopupMenubarRequest {
            window_id: window_key,
            menu_name: None,
            x,
            y,
            restore_focus_id: None,
        };
        match futures::executor::block_on(client.popup_menubar(request)) {
            Ok(()) => log::info!("OHOS app menu popup requested"),
            Err(error) => log::warn!("OHOS app menu popup failed: {error}"),
        }
    })
}

/// Serialize menu bar updates through one worker thread so an older update
/// cannot overwrite a newer one on the ArkTS side.
#[cfg(target_env = "ohos")]
pub(crate) fn sync_menu_bar(window_key: String, json: String) {
    let sender = {
        let mut guard = MENU_SYNC_SENDER.lock();
        if guard.is_none() {
            let (tx, rx) = std::sync::mpsc::channel::<(String, String)>();
            let spawn_result = std::thread::Builder::new()
                .name("ohos-menu-sync".to_owned())
                .spawn(move || {
                    while let Ok((window_key, json)) = rx.recv() {
                        let Some(app) = openharmony_app() else {
                            continue;
                        };
                        let client =
                            match openharmony_ability_plugin_menu::MenuClient::new(&app) {
                                Ok(client) => client,
                                Err(error) => {
                                    log::warn!("OHOS menu client unavailable: {error}");
                                    continue;
                                }
                            };
                        let request =
                            openharmony_ability_plugin_menu::MenuSetMenubarRequest {
                                json_data: json,
                                window_id: window_key.clone(),
                            };
                        match futures::executor::block_on(client.set_menubar(request)) {
                            Ok(()) => {
                                log::info!("OHOS menu bar synced for window {window_key}");
                            }
                            Err(error) => {
                                log::warn!(
                                    "OHOS set menubar for window {window_key} failed: {error}"
                                );
                            }
                        }
                    }
                });
            match spawn_result {
                Ok(_) => *guard = Some(tx),
                Err(error) => {
                    log::warn!("OHOS menu sync worker failed to start: {error}");
                    return;
                }
            }
        }
        guard.clone()
    };
    if let Some(sender) = sender {
        let _ = sender.send((window_key, json));
    }
}

#[cfg(target_env = "ohos")]
pub(crate) fn openharmony_app() -> Option<openharmony_ability::OpenHarmonyApp> {
    OHOS_APP.lock().clone()
}

#[cfg(target_env = "ohos")]
static FORCED_ACTIVE_WINDOW: Mutex<Option<crate::WindowId>> = Mutex::new(None);

#[cfg(target_env = "ohos")]
pub(crate) fn forced_active_window() -> Option<crate::WindowId> {
    *FORCED_ACTIVE_WINDOW.lock()
}

#[cfg(target_env = "ohos")]
pub(crate) fn with_forced_active_window<T>(
    window_id: Option<crate::WindowId>,
    callback: impl FnOnce() -> T,
) -> T {
    struct RestoreGuard(Option<crate::WindowId>);
    impl Drop for RestoreGuard {
        fn drop(&mut self) {
            *FORCED_ACTIVE_WINDOW.lock() = self.0;
        }
    }
    let previous = {
        let mut guard = FORCED_ACTIVE_WINDOW.lock();
        std::mem::replace(&mut *guard, window_id)
    };
    let _restore = RestoreGuard(previous);
    callback()
}

#[cfg(target_env = "ohos")]
pub(crate) fn set_ime_open(open: bool) {
    IME_OPEN.store(open, std::sync::atomic::Ordering::Relaxed);
}

#[cfg(target_env = "ohos")]
pub(crate) fn is_ime_open() -> bool {
    IME_OPEN.load(std::sync::atomic::Ordering::Relaxed)
}

/// Queues an IME reattach with API-26 hardware key consumption disabled.
///
/// winit-ohos enables key consumption whenever it attaches (or re-attaches on
/// window focus) the native IME. On HarmonyOS PC that causes plain Enter
/// presses to be consumed by the IME without delivering an IME enter callback,
/// so the window never receives Enter. The fix runs after winit's own IME
/// attachment (asynchronously after window/surface creation and focus gain).
#[cfg(target_env = "ohos")]
pub(crate) fn request_ime_key_consumption_fix(
    window_id: i64,
    delay: std::time::Duration,
) {
    let not_before = std::time::Instant::now() + delay;
    let mut state = IME_KEY_CONSUMPTION_FIX_STATE.lock();
    if let Some(pending) = state
        .pending
        .iter_mut()
        .find(|pending| pending.window_id == window_id)
    {
        if pending.not_before < not_before {
            pending.not_before = not_before;
        }
    } else {
        state.pending.push(PendingImeKeyConsumptionFix {
            window_id,
            not_before,
        });
    }
}

#[cfg(target_env = "ohos")]
pub(crate) fn request_ime_key_consumption_fix_if_needed(
    window_id: i64,
    delay: std::time::Duration,
) {
    let applied = IME_KEY_CONSUMPTION_FIX_STATE
        .lock()
        .applied
        .contains(&window_id);
    if !applied {
        request_ime_key_consumption_fix(window_id, delay);
    }
}

#[cfg(target_env = "ohos")]
pub(crate) fn take_due_ime_key_consumption_fixes(now: std::time::Instant) -> Vec<i64> {
    let mut state = IME_KEY_CONSUMPTION_FIX_STATE.lock();
    let mut due = Vec::new();
    let mut remaining = Vec::with_capacity(state.pending.len());
    for pending in state.pending.drain(..) {
        if pending.not_before <= now {
            due.push(pending.window_id);
        } else {
            remaining.push(pending);
        }
    }
    state.pending = remaining;
    due
}

#[cfg(target_env = "ohos")]
pub(crate) fn next_ime_key_consumption_fix_deadline() -> Option<std::time::Instant> {
    IME_KEY_CONSUMPTION_FIX_STATE
        .lock()
        .pending
        .iter()
        .map(|pending| pending.not_before)
        .min()
}

#[cfg(target_env = "ohos")]
pub(crate) fn requeue_ime_key_consumption_fixes(
    window_ids: &[i64],
    delay: std::time::Duration,
) {
    let not_before = std::time::Instant::now() + delay;
    let mut state = IME_KEY_CONSUMPTION_FIX_STATE.lock();
    for &window_id in window_ids {
        if let Some(pending) = state
            .pending
            .iter_mut()
            .find(|pending| pending.window_id == window_id)
        {
            if pending.not_before > not_before {
                pending.not_before = not_before;
            }
        } else {
            state.pending.push(PendingImeKeyConsumptionFix {
                window_id,
                not_before,
            });
        }
    }
}

#[cfg(target_env = "ohos")]
pub(crate) fn disable_ime_key_consumption(window_id: i64) -> bool {
    let Some(app) = openharmony_app() else {
        return false;
    };
    if !app.is_text_input_ready_for(window_id) {
        return false;
    }
    if app
        .with_ime_for(window_id, |ime| ime.set_consume_key_events(false))
        .is_err()
    {
        return false;
    }
    if app.try_detach_ime_for(window_id).is_err() {
        return false;
    }
    if app.try_attach_ime_for(window_id).is_err() {
        return false;
    }
    if let Err(error) = app.try_show_keyboard_for(window_id) {
        log::warn!(
            "OHOS IME reattach after disabling key consumption for window {window_id}: {error}"
        );
    }
    let mut state = IME_KEY_CONSUMPTION_FIX_STATE.lock();
    if !state.applied.contains(&window_id) {
        state.applied.push(window_id);
    }
    log::info!("OHOS IME hardware key consumption disabled for window {window_id}");
    true
}

pub(crate) fn spawn_plugin_task(
    name: &'static str,
    task: impl FnOnce(openharmony_ability::OpenHarmonyApp) + Send + 'static,
) -> bool {
    let Some(app) = openharmony_app() else {
        log::warn!("OHOS {name}: OpenHarmony app handle is unavailable");
        return false;
    };
    match std::thread::Builder::new()
        .name(name.to_owned())
        .spawn(move || task(app))
    {
        Ok(_) => true,
        Err(error) => {
            log::warn!("OHOS {name}: unable to spawn worker thread: {error}");
            false
        }
    }
}

pub(crate) fn open_url_in_system(url: &str) -> bool {
    use winit_ohos::plugins::url::UrlExt;

    // Cloud/AI content (provider sign-in, billing checkout, docs links) can
    // contain arbitrary markdown URLs. Match the browser/Windows safety gate and
    // only hand browser-safe schemes to the system URL opener.
    let Some(url) = crate::browser::safe_browser_open_url(url) else {
        log::warn!("OHOS open_url rejected invalid or unsupported URL scheme");
        return false;
    };
    spawn_plugin_task("Open URL", move |app| {
        match futures::executor::block_on(app.open_url(url)) {
            Ok(()) => log::info!("OHOS open_url accepted"),
            Err(error) => log::warn!("OHOS open_url failed: {error}"),
        }
    })
}

pub(crate) fn open_file_in_system(path: &std::path::Path) {
    use winit_ohos::plugins::url::UrlExt;

    let uri = match url::Url::from_file_path(path) {
        Ok(uri) => uri.to_string(),
        Err(()) => {
            log::warn!("OHOS open_file: path is not absolute: {}", path.display());
            return;
        }
    };
    spawn_plugin_task("Open File", move |app| {
        if let Err(error) = futures::executor::block_on(app.open_file(uri)) {
            log::warn!("OHOS open_file failed: {error}");
        }
    });
}

pub(crate) fn reveal_in_file_manager(path: &std::path::Path) {
    use winit_ohos::plugins::url::UrlExt;

    let path = path.to_string_lossy().into_owned();
    spawn_plugin_task("Reveal File", move |app| {
        if let Err(error) = futures::executor::block_on(app.reveal_in_dir(path)) {
            log::warn!("OHOS reveal_in_dir failed: {error}");
        }
    });
}

pub(crate) fn system_theme() -> crate::platform::SystemTheme {
    let mode = openharmony_app()
        .map(|app| app.config().color_mode)
        .unwrap_or(openharmony_ability::ColorMode::NoSet);
    match mode {
        openharmony_ability::ColorMode::Dark => crate::platform::SystemTheme::Dark,
        _ => crate::platform::SystemTheme::Light,
    }
}

/// Converts an OHOS drag-and-drop file URI into an accessible filesystem path.
pub(crate) fn drag_uri_to_path(uri: &str) -> Option<String> {
    let uri = uri.trim();
    if uri.is_empty() {
        return None;
    }
    if uri.starts_with("file://") {
        if let Some(path) = winit_ohos::drag_drop::file_path(uri) {
            return Some(path.to_string_lossy().into_owned());
        }
        let path = file_uri_to_path(uri);
        return (!path.is_empty()).then_some(path);
    }
    uri.starts_with('/').then(|| uri.to_owned())
}

/// Converts picker URIs into paths usable by Warp's file APIs.
pub(crate) fn file_uri_to_path(uri: &str) -> String {
    if let Some(path) = uri.strip_prefix("file://docs")
        && path.starts_with('/')
    {
        return path.to_owned();
    }
    if let Ok(parsed) = url::Url::parse(uri)
        && let Ok(path) = parsed.to_file_path()
    {
        return path.to_string_lossy().into_owned();
    }
    uri.to_owned()
}

/// System clipboard backed by the OHOS pasteboard through winit-ohos's
/// clipboard plugin facade. The plugin's async methods are synchronous native
/// IPC when polled, so driving them with a one-shot executor matches the
/// blocking Clipboard trait used by Warp.
pub struct OhosClipboard {
    client: winit_ohos::plugins::clipboard::ClipboardClient,
}

impl OhosClipboard {
    pub fn new() -> anyhow::Result<Self> {
        Ok(Self {
            client: winit_ohos::plugins::clipboard::ClipboardClient::default(),
        })
    }
}

fn log_clipboard_error(operation: &str, error: impl std::fmt::Display) {
    log::warn!("OHOS clipboard {operation} failed: {error}");
}

impl Clipboard for OhosClipboard {
    fn write(&mut self, contents: ClipboardContent) {
        use winit_ohos::plugins::clipboard::ClipboardMimeContent;

        if let Some(image) = contents.images.as_ref().and_then(|images| images.first()) {
            if !image.data.is_empty() {
                if let Err(error) = futures::executor::block_on(
                    self.client.write_encoded_image(&image.data),
                ) {
                    log_clipboard_error("write image", error);
                }
                return;
            }
        }

        let plain_text = if contents.plain_text.is_empty() {
            contents
                .paths
                .as_deref()
                .map(|paths| paths.join("\n"))
                .unwrap_or_default()
        } else {
            contents.plain_text.clone()
        };

        if let Some(html) = contents.html.as_ref().filter(|html| !html.is_empty()) {
            let mut contents = vec![ClipboardMimeContent {
                mime: "text/html".to_owned(),
                data: html.as_bytes().to_vec(),
            }];
            if !plain_text.is_empty() {
                contents.push(ClipboardMimeContent {
                    mime: "text/plain".to_owned(),
                    data: plain_text.into_bytes(),
                });
            }
            if let Err(error) = futures::executor::block_on(self.client.write_mime(contents)) {
                log_clipboard_error("write html", error);
            }
            return;
        }

        if !plain_text.is_empty() {
            if let Err(error) =
                futures::executor::block_on(self.client.write_text(plain_text))
            {
                log_clipboard_error("write text", error);
            }
            return;
        }

        if let Err(error) = futures::executor::block_on(self.client.clear()) {
            log_clipboard_error("clear", error);
        }
    }

    fn read(&mut self) -> ClipboardContent {
        let requested = [
            "text/plain",
            "text/html",
            "text/uri-list",
            "image/png",
            "image/jpeg",
            "image/gif",
            "image/webp",
            "image/bmp",
            "image/tiff",
        ]
        .into_iter()
        .map(str::to_owned)
        .collect();
        let response = match futures::executor::block_on(self.client.read_mime(requested, false)) {
            Ok(response) => response,
            Err(error) => {
                log_clipboard_error("read", error);
                return ClipboardContent::default();
            }
        };

        let mut content = ClipboardContent::default();
        let mut paths = Vec::new();
        for entry in response.contents {
            let mime = entry.mime.clone();
            if mime.starts_with("image/") {
                content
                    .images
                    .get_or_insert_with(Vec::new)
                    .push(crate::clipboard::ImageData {
                        data: entry.data,
                        mime_type: mime,
                        filename: None,
                    });
                continue;
            }
            match mime.as_str() {
                "text/plain" => {
                    content.plain_text = String::from_utf8_lossy(&entry.data).into_owned();
                }
                "text/html" => {
                    content.html = Some(String::from_utf8_lossy(&entry.data).into_owned());
                }
                "text/uri-list" => {
                    let text = String::from_utf8_lossy(&entry.data);
                    for line in text.lines().map(str::trim) {
                        if line.is_empty() || line.starts_with('#') {
                            continue;
                        }
                        let path = url::Url::parse(line)
                            .ok()
                            .and_then(|url| url.to_file_path().ok())
                            .map(|path| path.to_string_lossy().into_owned())
                            .unwrap_or_else(|| line.to_owned());
                        paths.push(path);
                    }
                }
                _ => {}
            }
        }
        if !paths.is_empty() {
            content.paths = Some(paths);
        }
        content
    }
}
