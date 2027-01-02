//! OpenHarmony HAP entry point: the napi module ArkTS loads as librscode_app.so.

use openharmony_ability::OpenHarmonyApp;
use std::cell::RefCell;

thread_local! {
    static APP: RefCell<Option<OpenHarmonyApp>> = const { RefCell::new(None) };
    static APP_HANDLE: RefCell<Option<OpenHarmonyApp>> = const { RefCell::new(None) };
    static APPLICATION: RefCell<Option<gpui::ApplicationHandle>> = const { RefCell::new(None) };
    static LAUNCH_WANT: RefCell<String> = const { RefCell::new(String::new()) };
}

/// Stores the cold-start Want parameters before `init` runs the workbench. ArkTS calls this from
/// `EntryAbility.onCreate` (the ability framework only dispatches `onAbilityCreateWithWant`
/// after the native module's `init`, which is already too late to choose the initial window).
#[napi_derive_ohos::napi]
pub fn set_launch_want(json: String) {
    LAUNCH_WANT.with(|slot| *slot.borrow_mut() = json);
}

pub(crate) fn take_launch_want() -> String {
    LAUNCH_WANT.with(|slot| std::mem::take(&mut *slot.borrow_mut()))
}

pub(crate) struct LaunchCli {
    pub args: Vec<String>,
    pub cwd: Option<String>,
}

/// The `rscodeCli` Want parameter written by `resources/app/bin/rscode`:
/// `{"args": [...], "cwd": "..."}`, stored as a JSON string inside `want.parameters`.
pub(crate) fn parse_launch_want(parameters_json: &str) -> Option<LaunchCli> {
    let serde_json::Value::Object(parameters) = serde_json::from_str::<serde_json::Value>(parameters_json).ok()? else {
        return None;
    };
    let cli = parameters.get("rscodeCli")?.as_str()?;
    let serde_json::Value::Object(cli) = serde_json::from_str::<serde_json::Value>(cli).ok()? else {
        return None;
    };
    let cwd = cli.get("cwd").and_then(|value| value.as_str()).filter(|cwd| !cwd.is_empty()).map(str::to_owned);
    let args = cli
        .get("args")
        .and_then(|value| value.as_array())
        .map(|values| values.iter().filter_map(|value| value.as_str().map(str::to_owned)).collect())
        .unwrap_or_default();
    Some(LaunchCli { args, cwd })
}

/// A warm launch while the app is starting may arrive as `onNewWant` before or after the launcher's
/// socket is listening. Re-send its command line over that socket until the running instance takes it.
#[napi_derive_ohos::napi]
pub fn handle_new_want(json: String) {
    let Some(cli) = parse_launch_want(&json) else { return };
    let Some(user_data) = std::env::var_os("RSCODE_USER_DATA").map(std::path::PathBuf::from) else { return };
    let socket = crate::launch::socket_path(&user_data);
    let mut args = vec!["rscode".to_owned()];
    args.extend(cli.args);
    let cwd = cli.cwd.unwrap_or_else(|| std::env::current_dir().map(|path| path.to_string_lossy().into_owned()).unwrap_or_default());
    let message = serde_json::json!({ "args": args, "cwd": cwd, "launchedFromCli": true });
    let _ = std::thread::Builder::new().name("ohos-new-want".into()).spawn(move || {
        use std::io::{BufRead, BufReader, Write};
        for _ in 0..600 {
            if let Ok(mut stream) = std::os::unix::net::UnixStream::connect(&socket) {
                if writeln!(stream, "{message}").is_ok() {
                    let mut answer = String::new();
                    if BufReader::new(stream).read_line(&mut answer).is_ok_and(|read| read > 0) {
                        return;
                    }
                }
            }
            std::thread::sleep(std::time::Duration::from_millis(100));
        }
    });
}

pub(crate) fn take_app() -> Option<OpenHarmonyApp> {
    APP.with(|slot| slot.borrow_mut().take())
}

pub(crate) fn dialog_app() -> Option<OpenHarmonyApp> {
    APP_HANDLE.with(|slot| slot.borrow().clone())
}

pub(crate) fn app_handle() -> Option<OpenHarmonyApp> {
    APP_HANDLE.with(|slot| slot.borrow().clone())
}

/// Host user's home. The HAP requests the weak sandbox permissions
/// (CUSTOM_SANDBOX + READ_WRITE_USER_FILE), so this directory and host
/// toolchains are available outside the application's private data dir.
pub(crate) fn host_home() -> Option<std::path::PathBuf> {
    let home = std::path::PathBuf::from("/storage/Users/currentUser");
    home.is_dir().then_some(home)
}

/// Environment for child commands (terminal, tasks, language servers):
/// use the host HOME and host toolchain PATH while RSCode's own config and
/// state remain in the application sandbox.
pub(crate) fn apply_command_environment(env: &mut std::collections::HashMap<String, String>) {
    if let Some(home) = host_home() {
        env.insert("HOME".into(), home.to_string_lossy().into_owned());
    }
    env.remove("XDG_CONFIG_HOME");
    env.remove("XDG_CACHE_HOME");
    env.remove("XDG_DATA_HOME");
}

fn hnp_org_roots(org: &str) -> Vec<std::path::PathBuf> {
    let mut roots = Vec::new();
    if let Some(home) = std::env::var_os("HNP_PRIVATE_HOME") {
        roots.push(std::path::PathBuf::from(home).join(org));
    }
    for base in ["/data/app", "/data/app/el1/bundle/100/hnp/com.social4hyq.rscode", "/data/service/hnp"] {
        let root = std::path::Path::new(base).join(org);
        if !roots.contains(&root) {
            roots.push(root);
        }
    }
    roots
}

/// Stage the package's PCRE2 shared library into app data. Bundle/HNP library
/// paths are not readable by child processes (git/extension host), which makes
/// host tools fail with relocation errors; an app-data copy is readable by all
/// children and keeps the app independent of host Homebrew libraries.
fn stage_runtime_library(base: &str) -> Option<String> {
    use std::os::unix::fs::PermissionsExt as _;
    let lib_dir = std::path::PathBuf::from(base).join("lib");
    std::fs::create_dir_all(&lib_dir).ok()?;
    for hnp_root in hnp_org_roots("rscode-rg.org") {
        let Ok(entries) = std::fs::read_dir(hnp_root) else { continue };
        let mut sources: Vec<_> = entries
            .filter_map(|entry| entry.ok())
            .map(|entry| entry.path().join("lib/libpcre2-8.so.0"))
            .filter(|path| path.is_file())
            .collect();
        sources.sort();
        let Some(source) = sources.pop() else { continue };
        let Ok(bytes) = std::fs::read(&source) else { continue };
        let dest = lib_dir.join("libpcre2-8.so.0");
        let same = std::fs::read(&dest).is_ok_and(|existing| existing == bytes);
        if !same {
            let tmp = lib_dir.join(format!("libpcre2-8.so.0-{}.tmp", std::process::id()));
            let ok = std::fs::write(&tmp, &bytes).is_ok()
                && std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o755)).is_ok()
                && std::fs::rename(&tmp, &dest).is_ok();
            if !ok {
                let _ = std::fs::remove_file(&tmp);
            }
        }
        if std::fs::read(&dest).is_ok_and(|existing| existing == bytes) {
            log::info!("rscode runtime library: {}", dest.display());
            return Some(lib_dir.to_string_lossy().into_owned());
        }
    }
    None
}

fn configure_host_path() {
    let Some(host_home) = host_home() else { return };
    let mut paths: Vec<std::path::PathBuf> = vec![
        std::path::PathBuf::from("/data/app/bin"),
        host_home.join(".harmonybrew/bin"),
        host_home.join(".harmonybrew/opt/ohos-sdk/native/llvm/bin"),
        host_home.join(".harmonybrew/sbin"),
        host_home.join(".cargo/bin"),
        host_home.join(".local/bin"),
        host_home.join("usr/local/bin"),
    ];
    if let Some(current) = std::env::var_os("PATH") {
        paths.extend(std::env::split_paths(&current));
    }
    for entry in ["/usr/local/bin", "/usr/bin", "/bin", "/system/bin", "/vendor/bin", "/data/service/hnp/bin"] {
        paths.push(std::path::PathBuf::from(entry));
    }
    let mut seen = std::collections::HashSet::new();
    paths.retain(|path| !path.as_os_str().is_empty() && seen.insert(path.clone()));
    if let Ok(path) = std::env::join_paths(paths) {
        // SAFETY: entry runs before any worker thread starts.
        unsafe { std::env::set_var("PATH", path) };
    }
    for (name, suffix) in [
        ("HOMEBREW_PREFIX", ".harmonybrew"),
        ("HOMEBREW_CELLAR", ".harmonybrew/Cellar"),
        ("HOMEBREW_REPOSITORY", ".harmonybrew/Homebrew"),
    ] {
        if std::env::var_os(name).is_none() {
            // SAFETY: entry runs before any worker thread starts.
            unsafe { std::env::set_var(name, host_home.join(suffix)) };
        }
    }
}

pub(crate) fn store_handle(handle: gpui::ApplicationHandle) {
    APPLICATION.with(|slot| *slot.borrow_mut() = Some(handle));
}

mod sigsys {
    use std::os::raw::{c_int, c_void};
    extern "C" fn handler(_sig: c_int, _info: *mut libc::siginfo_t, uc: *mut c_void) {
        if !uc.is_null() {
            let uc = uc.cast::<libc::ucontext_t>();
            unsafe { (*uc).uc_mcontext.regs[0] = (-(libc::ENOSYS as i64)) as libc::c_ulong };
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
        fn OH_LOG_Print(ty: i32, level: i32, domain: u32, tag: *const c_char, fmt: *const c_char, ...) -> c_int;
    }
    pub fn install() {
        std::panic::set_hook(Box::new(|info| {
            if let Ok(text) = std::ffi::CString::new(format!("rscode panic: {info}")) {
                unsafe { OH_LOG_Print(0, 3, 0, c"rscode".as_ptr(), c"%{public}s".as_ptr(), text.as_ptr()) };
            }
        }));
    }
}

fn prepare_environment(app: &OpenHarmonyApp) {
    // Keep all mutable state inside the application sandbox and expose the bundled app files.
    let mut runtime_lib_dir: Option<String> = None;
    if let Some(base) = app.base_path() {
        let home = format!("{base}/home");
        let tmp = format!("{base}/tmp");
        for dir in [
            home.clone(),
            tmp.clone(),
            format!("{home}/.config"),
            format!("{home}/.cache"),
            format!("{home}/.local/share"),
        ] {
            let _ = std::fs::create_dir_all(&dir);
        }
        // SAFETY: called after the permission gate, before any worker thread starts.
        unsafe { std::env::set_var("HOME", &home) };
        unsafe { std::env::set_var("TMPDIR", &tmp) };
        unsafe { std::env::set_var("XDG_CONFIG_HOME", format!("{home}/.config")) };
        unsafe { std::env::set_var("XDG_CACHE_HOME", format!("{home}/.cache")) };
        unsafe { std::env::set_var("XDG_DATA_HOME", format!("{home}/.local/share")) };
        runtime_lib_dir = stage_runtime_library(&base);
    }
    let mut lib_entries = Vec::new();
    if let Some(dir) = runtime_lib_dir {
        lib_entries.push(dir);
    } else {
        for hnp_root in hnp_org_roots("rscode-rg.org") {
            if let Ok(dirs) = std::fs::read_dir(hnp_root) {
                let mut libs: Vec<String> = dirs.flatten().map(|entry| entry.path().join("lib")).filter(|lib| lib.is_dir()).map(|lib| lib.to_string_lossy().into_owned()).collect();
                libs.sort();
                lib_entries.extend(libs);
            }
        }
    }
    if !lib_entries.is_empty() {
        if let Some(existing) = std::env::var_os("LD_LIBRARY_PATH") {
            lib_entries.push(existing.to_string_lossy().into_owned());
        }
        // SAFETY: called after the permission gate, before any worker thread starts.
        unsafe { std::env::set_var("LD_LIBRARY_PATH", lib_entries.join(":")) };
    }
    configure_host_path();
    let packaged_shell = ["/data/app/bin/rscode-sh", "/data/service/hnp/bin/rscode-sh"]
        .into_iter()
        .find(|path| std::path::Path::new(path).is_file());
    if let Some(shell) = packaged_shell {
        // SAFETY: called after the permission gate, before any worker thread starts.
        unsafe { std::env::set_var("SHELL", shell) };
    } else if std::env::var_os("SHELL").is_none() {
        let shell = if std::path::Path::new("/system/bin/sh").is_file() {
            "/system/bin/sh"
        } else if std::path::Path::new("/bin/sh").is_file() {
            "/bin/sh"
        } else {
            ""
        };
        if !shell.is_empty() {
            // SAFETY: called after the permission gate, before any worker thread starts.
            unsafe { std::env::set_var("SHELL", shell) };
        }
    }
    if std::env::var_os("SSL_CERT_FILE").is_none() && std::path::Path::new("/etc/ssl/certs/cacert.pem").is_file() {
        // SAFETY: called after the permission gate, before any worker thread starts.
        unsafe { std::env::set_var("SSL_CERT_FILE", "/etc/ssl/certs/cacert.pem") };
    }
    if std::env::var_os("SSL_CERT_DIR").is_none() && std::path::Path::new("/etc/security/certificates").is_dir() {
        // SAFETY: called after the permission gate, before any worker thread starts.
        unsafe { std::env::set_var("SSL_CERT_DIR", "/etc/security/certificates") };
    }

    // The bundled Bun ships as the private rscode-bun HNP; give the extension
    // host launcher its verified package path instead of resolving PATH (a
    // host ~/.harmonybrew/bin/bun must never win).
    for hnp_root in hnp_org_roots("rscode-bun.org") {
        let Ok(entries) = std::fs::read_dir(hnp_root) else { continue };
        let mut bins: Vec<_> = entries
            .filter_map(|entry| entry.ok())
            .map(|entry| entry.path().join("bin/bun"))
            .filter(|path| path.is_file())
            .collect();
        bins.sort();
        if let Some(bun) = bins.pop() {
            log::info!("rscode bun: {}", bun.display());
            // SAFETY: called after the permission gate, before any worker thread starts.
            unsafe { std::env::set_var("RSCODE_BUN_PATH", &bun) };
            break;
        }
    }

    // The app files ship as the private rscode-app HNP, installed under /data/app/rscode-app.org/rscode-app_<version>/resources/app.
    let app_roots = hnp_org_roots("rscode-app.org");
    let app_root = std::env::var_os("RSCODE_APP_ROOT").map(std::path::PathBuf::from).or_else(|| {
        for hnp_root in &app_roots {
            let Ok(entries) = std::fs::read_dir(hnp_root) else { continue };
            let mut dirs: Vec<_> = entries.filter_map(|entry| entry.ok()).map(|entry| entry.path()).filter(|path| {
                path.file_name().and_then(|name| name.to_str()).is_some_and(|name| name.starts_with("rscode-app_"))
                    && path.join("resources/app/product.json").is_file()
            }).collect();
            dirs.sort();
            if let Some(dir) = dirs.pop() {
                return Some(dir.join("resources/app"));
            }
        }
        None
    });
    if let Some(root) = app_root {
        log::info!("rscode app root: {}", root.display());
        // SAFETY: called after the permission gate, before any worker thread starts.
        unsafe { std::env::set_var("RSCODE_APP_ROOT", &root) };
    } else {
        log::warn!("rscode app root not found under {:?}", app_roots);
    }
}

#[openharmony_ability_derive::ability]
fn openharmony_app(app: OpenHarmonyApp) {
    sigsys::install();
    ohos_hilog_binding::log::init_once(
        ohos_hilog_binding::log::Config::default().with_max_level(log::LevelFilter::Info),
    );
    panic_log::install();
    let _ = tracing_log::LogTracer::init();
    crate::ohos_platform::install(&app);
    if let Err(error) = app.register_plugin(openharmony_ability_plugin_global_shortcut::GlobalShortcutBridgePlugin) {
        log::warn!("Failed to register OHOS global-shortcut plugin: {error}");
    }
    APP_HANDLE.with(|slot| *slot.borrow_mut() = Some(app.clone()));
    APP.with(|slot| *slot.borrow_mut() = Some(app));
}

/// Starts the RSCode workbench after ArkTS confirms weak-sandbox access. NAPI init only registers
/// plugins and stores the ability handle; a Developer ID sideload .app must show its permission
/// guide before touching the host filesystem or bundled HNPs.
#[napi_derive_ohos::napi]
pub fn start_desktop() {
    static STARTED: std::sync::Once = std::sync::Once::new();
    STARTED.call_once(|| {
        if let Some(app) = APP_HANDLE.with(|slot| slot.borrow().clone()) {
            prepare_environment(&app);
        }
        log::info!("rscode desktop starting");
        if let Err(error) = crate::run_app() {
            log::error!("rscode startup failed: {error:#}");
        }
    });
}
