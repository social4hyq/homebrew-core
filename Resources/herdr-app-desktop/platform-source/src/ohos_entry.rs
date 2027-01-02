//! HarmonyOS HAP entry point: the napi module ArkTS loads as `libherdr_app.so`.
//!
//! The ArkTS `EntryAbility` calls `init(ability)`, which forwards the ability to
//! `gpui_ohos::current_platform`; everything after that is the same startup the
//! desktop binary runs.

use gpui::Application;
use openharmony_ability::OpenHarmonyApp;

#[path = "harbor.rs"]
pub(crate) mod harbor;

const SANDBOX: &str = "/data/storage/el2/base/haps/entry/files/herdr-app";

thread_local! {
    static APPLICATION: std::cell::RefCell<Option<gpui::ApplicationHandle>> = const { std::cell::RefCell::new(None) };
}

/// The app sandbox's seccomp filter traps some syscalls (`openat2`, used by
/// cap-std through rustix) with `SECCOMP_RET_TRAP`: SIGSYS, which kills the
/// process unless handled.
mod sigsys {
    use std::os::raw::{c_int, c_void};

    extern "C" fn handler(_sig: c_int, _info: *mut libc::siginfo_t, uc: *mut c_void) {
        // SECCOMP_RET_TRAP skips the syscall but does NOT set a return value: on
        // aarch64 x0 still holds the first argument. For `openat2(dirfd, ...)` the
        // caller would see `dirfd` as the "new" fd, own it twice and close it twice
        // (std's IO-safety check aborts). Return -ENOSYS so rustix/cap-std fall back
        // to plain `openat`. Nothing else here: logging is not async-signal-safe.
        if !uc.is_null() {
            let uc = uc.cast::<libc::ucontext_t>();
            unsafe { (*uc).uc_mcontext.regs[0] = (-(libc::ENOSYS as i64)) as libc::c_ulong };
        }
    }

    pub fn install() {
        unsafe {
            // SA_SIGINFO so the handler gets a ucontext to patch x0.
            let mut sa: libc::sigaction = std::mem::zeroed();
            sa.sa_sigaction = handler as *const () as usize;
            sa.sa_flags = libc::SA_SIGINFO;
            libc::sigemptyset(&mut sa.sa_mask);
            libc::sigaction(libc::SIGSYS, &sa, std::ptr::null_mut());
        }
    }
}


/// A panic in the entry crosses the napi boundary and aborts the app, and stderr goes nowhere in a
/// HAP, so write the panic message to hilog. Straight to OH_LOG_Print: the `log` crate's default
/// level hides errors in this build.
mod panic_log {
    use std::os::raw::{c_char, c_int};
    unsafe extern "C" {
        fn OH_LOG_Print(ty: i32, level: i32, domain: u32, tag: *const c_char, fmt: *const c_char, ...) -> c_int;
    }
    pub fn install() {
        std::panic::set_hook(Box::new(|info| {
            if let Ok(text) = std::ffi::CString::new(format!("herdr-app panic: {info}")) {
                unsafe { OH_LOG_Print(0, 6, 0, c"herdr-panic".as_ptr(), c"%{public}s".as_ptr(), text.as_ptr()) };
            }
        }));
    }
}

/// The first entry of `shell = [...]` in the core's config.toml, if one is set.
fn parse_core_shell(text: &str) -> Option<String> {
    for raw in text.lines() {
        let line = raw.split('#').next().unwrap_or_default().trim();
        let Some(rest) = line.strip_prefix("shell") else { continue };
        let rest = rest.trim_start();
        let Some(value) = rest.strip_prefix('=') else { continue };
        let value = value.trim();
        let first = value.find(['"', '\''])?;
        let quote = value.as_bytes()[first] as char;
        let tail = &value[first + 1..];
        let end = tail.find(quote)?;
        let shell = tail[..end].trim();
        if !shell.is_empty() {
            return Some(shell.to_string());
        }
    }
    None
}

/// The shell people configured for Herdr terminals, else their login shell.
/// The HAP starts with the system `/bin/sh`, which isn't a person's shell and
/// doesn't read their zsh profile; agents started from the menu must use the
/// same shell as terminals so their environment is loaded.
fn configured_user_shell(host_home: Option<&str>) -> String {
    let mut configs = Vec::new();
    if let Some(home) = host_home {
        configs.push(format!("{home}/.config/herdr-core/config.toml"));
    }
    if let Ok(xdg) = std::env::var("XDG_CONFIG_HOME") {
        if !xdg.is_empty() {
            configs.push(format!("{xdg}/herdr-core/config.toml"));
        }
    }
    for path in configs {
        if let Ok(text) = std::fs::read_to_string(path) {
            if let Some(shell) = parse_core_shell(&text) {
                if std::path::Path::new(&shell).is_file() {
                    return shell;
                }
            }
        }
    }
    let inherited = std::env::var("SHELL").ok().filter(|s| !s.is_empty() && std::path::Path::new(s).is_file());
    if let Some(shell) = inherited.clone().filter(|s| s != "/bin/sh" && s != "/usr/bin/sh") {
        return shell;
    }
    for shell in ["/usr/bin/zsh", "/bin/zsh", "/usr/bin/bash", "/bin/bash"] {
        if std::path::Path::new(shell).is_file() {
            return shell.to_string();
        }
    }
    inherited.unwrap_or_else(|| "/bin/sh".into())
}

/// Copies the previous shared core state into the app's private state folder
/// once, so kept terminals created before the move are recovered too.
fn migrate_core_state(private_state: &str, host_home: Option<&str>) {
    use std::os::unix::fs::PermissionsExt;
    let Some(home) = host_home else { return };
    let legacy = std::path::Path::new(home).join(".local/state/herdr-core/default");
    let target = std::path::Path::new(private_state).join("herdr-core/default");
    let marker = std::path::Path::new(private_state).join(".core-state-v2");
    if marker.exists() {
        return;
    }
    if legacy.join("terminals.json").is_file() {
        let _ = std::fs::create_dir_all(&target);
        let _ = std::fs::set_permissions(&target, std::fs::Permissions::from_mode(0o700));
        // Older app builds may have left a private state tree from before the
        // shared-state era; the shared tree is the active one being upgraded.
        if let Ok(entries) = std::fs::read_dir(&target) {
            for entry in entries.flatten() {
                let name = entry.file_name();
                if name.to_string_lossy().starts_with("resume-") {
                    let _ = std::fs::remove_file(entry.path());
                }
            }
        }
        let copy = |name: &str, mode: u32| {
            let src = legacy.join(name);
            if src.is_file() {
                let dst = target.join(name);
                if std::fs::copy(&src, &dst).is_ok() {
                    let _ = std::fs::set_permissions(&dst, std::fs::Permissions::from_mode(mode));
                }
            }
        };
        for name in ["terminals.json", "docs.json", "core.json"] {
            copy(name, 0o600);
        }
        let src_screens = legacy.join("screens");
        if let Ok(entries) = std::fs::read_dir(&src_screens) {
            let dst_screens = target.join("screens");
            let _ = std::fs::create_dir_all(&dst_screens);
            let _ = std::fs::set_permissions(&dst_screens, std::fs::Permissions::from_mode(0o700));
            for entry in entries.flatten() {
                let name = entry.file_name();
                if std::path::Path::new(&name).extension().is_some_and(|ext| ext == std::ffi::OsStr::new("snap")) {
                    let dst = dst_screens.join(&name);
                    if std::fs::copy(entry.path(), &dst).is_ok() {
                        let _ = std::fs::set_permissions(&dst, std::fs::Permissions::from_mode(0o600));
                    }
                }
            }
        }
    }
    let _ = std::fs::write(&marker, b"1");
}

#[openharmony_ability_derive::ability]
fn openharmony_app(app: OpenHarmonyApp) {
    sigsys::install();
    ohos_hilog_binding::log::init_once(ohos_hilog_binding::log::Config::default());
    panic_log::install();
    // `tracing_subscriber::fmt` aborts inside the HAP sandbox (it touches terminal
    // handling the ArkTS runtime does not provide). Route tracing into hilog instead.
    let _ = tracing_log::LogTracer::init();

    // The HAP inherits the host HOME, which is outside the sandbox and read-only.
    // The installer writes the host home to `host-home` in the app's files
    // directory; point every Herdr config/mod path at its `.config/herdr-app`.
    // A missing or unwritable host folder keeps the app's own files directory.
    let sandbox = SANDBOX;
    let host_home = std::fs::read_to_string(format!("{sandbox}/host-home"))
        .ok()
        .map(|text| text.trim().to_string())
        .filter(|text| text.starts_with('/'))
        .or_else(|| std::env::var("HOME").ok().filter(|text| text.starts_with('/')));
    if std::path::Path::new(sandbox).join("harbor-core").is_file() {
        harbor::configure(host_home.as_deref());
    }
    let dir_is_writable = |dir: &str| {
        let probe = std::path::Path::new(dir).join(".herdr-write-probe");
        std::fs::create_dir_all(dir).is_ok()
            && std::fs::write(&probe, b"").is_ok()
            && std::fs::remove_file(&probe).is_ok()
    };
    let host_state = host_home.as_deref().and_then(|home| {
        let dir = format!("{home}/.local/state");
        dir_is_writable(&dir).then_some(dir)
    });
    let isolated = !harbor::enabled() && std::path::Path::new(sandbox).join("used-harbor").is_file();
    let private_state = if isolated {
        format!("{sandbox}/standalone-after-harbor/state")
    } else {
        format!("{sandbox}/state")
    };
    let _ = std::fs::create_dir_all(&private_state);
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = std::fs::set_permissions(&private_state, std::fs::Permissions::from_mode(0o700));
    }
    if !isolated && !harbor::enabled() {
        migrate_core_state(&private_state, host_home.as_deref());
    }
    unsafe {
        let runtime_dir = "/data/storage/el2/base/cache";
        std::env::set_var("TMPDIR", runtime_dir);
        // The core may reset TMPDIR for terminals. Pin the bundled core and
        // the installed hc wrapper to the same socket in the app runtime dir.
        std::env::set_var("XDG_RUNTIME_DIR", runtime_dir);
        std::env::set_var("HC_SOCKET", format!("{runtime_dir}/herdr-core/default.sock"));
        // herdr-core requires its state folder to be private (0700, owned by
        // this process) to keep OSC 7577 resume data. HarmonyOS shared home
        // folders can't satisfy that, so keep the core's state in the app's
        // persistent sandbox and hand terminals the host state path instead
        // (CLI tools like opencode still share state with host services).
        std::env::set_var("XDG_STATE_HOME", &private_state);
        if let Some(host_state) = &host_state {
            std::env::set_var("HERDR_APP_HOST_STATE_HOME", host_state);
        } else {
            std::env::remove_var("HERDR_APP_HOST_STATE_HOME");
        }
    }
    // The HAP starts with the system /bin/sh; use the shell configured for
    // Herdr terminals (or the user's zsh) so agents load the same environment.
    let shell = configured_user_shell(host_home.as_deref());
    unsafe { std::env::set_var("SHELL", shell) };
    {
        let mut extra = vec!["/opt/harmonybrew/bin".to_string()];
        if let Some(home) = &host_home {
            extra.push(format!("{home}/.harmonybrew/bin"));
            extra.push(format!("{home}/.local/bin"));
        }
        let current = std::env::var("PATH").unwrap_or_default();
        let combined = if current.is_empty() {
            extra.join(":")
        } else {
            format!("{}:{current}", extra.join(":"))
        };
        unsafe { std::env::set_var("PATH", combined) };
    }
    if isolated {
        unsafe { std::env::set_var("HERDR_APP_HOME", format!("{sandbox}/standalone-after-harbor")) };
    } else if std::env::var_os("HERDR_APP_HOME").is_none() {
        let mut dir = host_home.map_or_else(|| sandbox.to_string(), |home| format!("{home}/.config/herdr-app"));
        if !dir_is_writable(&dir) {
            dir = sandbox.to_string();
        }
        unsafe { std::env::set_var("HERDR_APP_HOME", dir) };
    }

    crate::sound_ohos::init(&app);
    crate::badge_ohos::init(&app);
    crate::clipboard_permission::init(&app);
    crate::settings::note_system_text_scale(app.config().font_size_scale as f32);

    let fresh = !crate::settings::path().exists();
    let person = crate::settings::load_person();
    // An ACL installation connects to Harbor. Standalone HAPs can still start their bundled core.
    let connecting = std::thread::Builder::new().name("hc-connect".into()).spawn(|| {
        let connect = || {
            match crate::hc::Core::connect() {
                Ok(core) => crate::hc::check(&core.hello).map(|()| core).map_err(crate::setup::Need::Fix),
                Err(error) => {
                    tracing::warn!("herdr-app: {error:#}");
                    Err(crate::setup::Need::connection(error))
                }
            }
        };
        if harbor::enabled() {
            return connect();
        }
        match crate::core_bin::install() {
            Ok(bin) => {
                crate::core_bin::use_core(bin);
                connect()
            }
            Err(error) => {
                tracing::warn!("herdr-app: packaged core unavailable: {error}");
                Err(crate::setup::Need::Connect(error))
            }
        }
    });
    let writing = std::thread::Builder::new().name("mods-workspace".into()).spawn(|| {
        if let Err(error) = crate::mods::write_workspace() {
            tracing::warn!("cannot write {}: {error}", crate::mods::app_dir().display());
        }
    });

    crate::update::start();
    crate::telemetry::start(crate::settings::telemetry_setting(&person));
    crate::bench::start();
    let application = Application::with_platform(gpui_ohos::current_platform(app, false))
        .with_assets(herdr_shell::AppAssets::new(crate::mods::app_dir()).following_links());
    let handle = application.run_embedded(move |cx| {
        // Mods load from the workspace, and the first window needs the core.
        match writing {
            Ok(writing) => {
                let _ = writing.join();
            }
            Err(error) => {
                tracing::warn!("cannot start the mods workspace thread: {error}; writing it here");
                if let Err(error) = crate::mods::write_workspace() {
                    tracing::warn!("cannot write {}: {error}", crate::mods::app_dir().display());
                }
            }
        }
        let core = match connecting.map_err(|e| anyhow::anyhow!("cannot start the core connection: {e}")) {
            Ok(connecting) => connecting
                .join()
                .unwrap_or_else(|_| Err(crate::setup::Need::Connect(crate::ohos_exec::unreachable_message(&anyhow::anyhow!("the core connection panicked"))))),
            Err(error) => Err(crate::setup::Need::Connect(crate::ohos_exec::unreachable_message(&error))),
        };
        crate::app_started(cx, core, fresh)
    });
    APPLICATION.with(|slot| {
        *slot.borrow_mut() = Some(handle);
    });
}
