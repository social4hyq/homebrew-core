//! BrewUI GPUI interface for HarmonyOS PC.

mod app;
mod commands;
mod console;
mod desktop;
mod edit;
mod host;
mod icons;
mod inventory;
mod l10n;
mod layout;
mod links;
mod pages;
mod proxy;
mod render;
mod save_path;
mod terminal;
mod theme;

use app::BrewUi;
use gpui::{
    App, AppContext, Application, Bounds, WindowBounds, WindowDecorations, WindowOptions, px, size,
};
use openharmony_ability::OpenHarmonyApp;
use std::cell::RefCell;

#[cfg(all(target_os = "linux", target_env = "ohos"))]
use gpui_ohos as platform;

thread_local! {
    static APPLICATION: RefCell<Option<gpui::ApplicationHandle>> = const { RefCell::new(None) };
}

/// The app sandbox's seccomp filter traps `openat2` with SECCOMP_RET_TRAP. Rustix
/// and cap-std expect ENOSYS to fall back to `openat`.
mod sigsys {
    use std::os::raw::{c_int, c_void};

    extern "C" fn handler(_sig: c_int, _info: *mut libc::siginfo_t, uc: *mut c_void) {
        if !uc.is_null() {
            let uc = uc.cast::<libc::ucontext_t>();
            unsafe {
                (*uc).uc_mcontext.regs[0] = (-(libc::ENOSYS as i64)) as libc::c_ulong;
            }
        }
    }

    pub fn install() {
        unsafe {
            let mut sa: libc::sigaction = std::mem::zeroed();
            sa.sa_sigaction = handler as *const () as usize;
            sa.sa_flags = libc::SA_SIGINFO;
            libc::sigemptyset(&mut sa.sa_mask);
            libc::sigaction(libc::SIGSYS, &sa, std::ptr::null_mut());
        }
    }
}

mod panic_log {
    use std::os::raw::{c_char, c_int};

    unsafe extern "C" {
        fn OH_LOG_Print(
            ty: i32,
            level: i32,
            domain: u32,
            tag: *const c_char,
            fmt: *const c_char,
            ...
        ) -> c_int;
    }

    pub fn install() {
        std::panic::set_hook(Box::new(|info| {
            if let Ok(text) = std::ffi::CString::new(format!("brewui-gpui panic: {info}")) {
                unsafe {
                    OH_LOG_Print(
                        0,
                        6,
                        0,
                        c"BrewUI-Panic".as_ptr(),
                        c"%{public}s".as_ptr(),
                        text.as_ptr(),
                    )
                };
            }
        }));
    }
}

#[openharmony_ability_derive::ability]
fn openharmony_app(app: OpenHarmonyApp) {
    sigsys::install();
    ohos_hilog_binding::log::init_once(ohos_hilog_binding::log::Config::default());
    panic_log::install();

    unsafe {
        std::env::set_var("TMPDIR", "/data/storage/el2/base/haps/entry/cache");
        std::env::set_var("XDG_CACHE_HOME", "/data/storage/el2/base/haps/entry/cache");
        std::env::set_var("XDG_CONFIG_HOME", "/data/storage/el2/base/haps/entry/files");
    }

    let application = Application::with_platform(platform::current_platform(app, false));
    let handle = application.run_embedded(move |cx| {
        let bounds = initial_window_bounds(cx);
        let options = WindowOptions {
            window_bounds: Some(bounds),
            titlebar: Some(gpui::TitlebarOptions {
                title: Some("BrewUI".into()),
                ..Default::default()
            }),
            window_min_size: Some(size(px(1000.0), px(680.0))),
            app_id: Some("brewui-desktop".into()),
            // Keep the system window decoration hidden: GPUI draws the page
            // header and the native menu bar hosts the window controls.
            window_decorations: Some(WindowDecorations::Client),
            ..Default::default()
        };
        let open_task = cx.open_window(options, |_window, cx| cx.new(BrewUi::new));
        cx.spawn(async move |_cx| {
            if let Err(error) = open_task.await {
                log::error!("failed to open BrewUI window: {error}");
            }
        })
        .detach();
        cx.activate(true);
    });
    APPLICATION.with(|slot| {
        *slot.borrow_mut() = Some(handle);
    });
}

fn initial_window_bounds(cx: &App) -> WindowBounds {
    let default_size = size(px(1100.0), px(760.0));
    let saved = std::fs::read_to_string(app::WINDOW_PREFS_PATH)
        .ok()
        .and_then(|raw| serde_json::from_str::<app::SavedWindow>(&raw).ok());
    if let Some(saved) = saved {
        let w = saved.width;
        let h = saved.height;
        if w >= 960.0 && h >= 640.0 {
            let at = gpui::point(px(saved.left), px(saved.top));
            let candidate = Bounds::new(at, size(px(w), px(h)));
            let on_screen = cx
                .primary_display()
                .map(|display| display.bounds().intersects(&candidate))
                .unwrap_or(true);
            if on_screen {
                return match saved.state.as_str() {
                    "maximized" => WindowBounds::Maximized(candidate),
                    "fullscreen" => WindowBounds::Fullscreen(candidate),
                    _ => WindowBounds::Windowed(candidate),
                };
            }
        }
    }
    WindowBounds::Windowed(Bounds::centered(None, default_size, cx))
}
