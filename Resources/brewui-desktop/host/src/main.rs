//! BrewUI host bridge.
//!
//! Runs allowlisted Homebrew and ohos-app operations for the HarmonyOS HAP,
//! exposing the local HTTP API on 127.0.0.1:19877 used by the GPUI UI.
//! Pure Rust std: no Python or third-party crates are needed at
//! runtime.

use std::collections::{BTreeMap, BTreeSet, HashMap};
use std::env;
use std::ffi::CStr;
use std::fs::{self, File, OpenOptions};
use std::io::{self, BufRead, BufReader, Read, Seek, SeekFrom, Write};
use std::net::{TcpListener, TcpStream};
use std::os::fd::FromRawFd;
use std::os::unix::fs::{MetadataExt, OpenOptionsExt, PermissionsExt};
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const PORT: u16 = 19877;
const MAX_JOBS: usize = 24;
const MAX_OUTPUT: u64 = 32 * 1024 * 1024;
const WRITE_OUTPUT_LIMIT: u64 = 16 * 1024 * 1024;

const READ_COMMANDS: &[&[&str]] = &[
    &["info", "--installed", "--json=v2"],
    &["info", "--json=v2", "--formula"],
    &["doctor", "--json"],
    &["config"],
    &["tap"],
    &["cleanup", "--dry-run"],
    &["cleanup", "--dry-run", "--prune=all"],
];

static STOP: AtomicBool = AtomicBool::new(false);
static TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

extern "C" {
    fn kill(pid: i32, sig: i32) -> i32;
    fn umask(mask: u32) -> u32;
    fn signal(sig: i32, handler: extern "C" fn(i32)) -> usize;
    fn getuid() -> u32;
    fn posix_openpt(flags: i32) -> i32;
    fn grantpt(fd: i32) -> i32;
    fn unlockpt(fd: i32) -> i32;
    fn ptsname(fd: i32) -> *mut u8;
    fn fcntl(fd: i32, cmd: i32, ...) -> i32;
}

const O_RDWR: i32 = 2;
const O_NOCTTY: i32 = 0o400;
const O_NONBLOCK: i32 = 0o4000;
const F_GETFL: i32 = 3;
const F_SETFL: i32 = 4;

extern "C" fn handle_signal(_: i32) {
    STOP.store(true, Ordering::SeqCst);
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum JobKind {
    Read,
    Preview,
    Write,
}

fn host_port() -> u16 {
    env::var("BREWUI_HOST_PORT")
        .ok()
        .and_then(|value| value.parse::<u16>().ok())
        .unwrap_or(PORT)
}

#[derive(Clone, Debug)]
struct HostPaths {
    home: PathBuf,
    prefix: PathBuf,
    brew: PathBuf,
    ohos_app: PathBuf,
    ohos_hap: PathBuf,
    brew_services: PathBuf,
}

impl HostPaths {
    fn from_env() -> Self {
        let home = env::var_os("HOME")
            .map(PathBuf::from)
            .unwrap_or_else(|| PathBuf::from("/"));
        let prefix = env::var("HOMEBREW_PREFIX")
            .ok()
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| {
                let system = PathBuf::from("/opt/harmonybrew");
                let user = home.join(".harmonybrew");
                if system.join("bin/brew").exists() {
                    system
                } else {
                    user
                }
            });
        let brew = prefix.join("bin/brew");
        let ohos_app = prefix.join("bin/ohos-app");
        let ohos_hap = prefix.join("bin/ohos-hap");
        let brew_services = prefix.join("bin/brew-services");
        Self {
            home,
            prefix,
            brew,
            ohos_app,
            ohos_hap,
            brew_services,
        }
    }

    #[cfg(test)]
    fn for_tests() -> Self {
        Self {
            home: PathBuf::from("/home/test"),
            prefix: PathBuf::from("/opt/harmonybrew"),
            brew: PathBuf::from("/opt/harmonybrew/bin/brew"),
            ohos_app: PathBuf::from("/opt/harmonybrew/bin/ohos-app"),
            ohos_hap: PathBuf::from("/opt/harmonybrew/bin/ohos-hap"),
            brew_services: PathBuf::from("/opt/harmonybrew/bin/brew-services"),
        }
    }
}

fn is_self_managed(name: &str) -> bool {
    matches!(
        name.split('/').next_back().unwrap_or(name),
        "brewui-app" | "brewui-desktop" | "harbor-app" | "harbor-desktop"
    )
}

fn valid_package(target: &str) -> bool {
    let bytes = target.as_bytes();
    if bytes.is_empty() || bytes.len() > 256 {
        return false;
    }
    let lower = target.to_ascii_lowercase();
    if lower.ends_with(".rb") || lower.ends_with(".json") {
        return false;
    }
    let segments: Vec<&str> = target.split('/').collect();
    if segments.len() > 3 {
        return false;
    }
    for segment in &segments {
        if segment.is_empty() || *segment == "." || *segment == ".." {
            return false;
        }
        let mut chars = segment.bytes();
        let first = match chars.next() {
            Some(c) => c,
            None => return false,
        };
        if !first.is_ascii_alphanumeric() {
            return false;
        }
        if !chars
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'+' | b'_' | b'.' | b'@' | b'-'))
        {
            return false;
        }
    }
    true
}

fn valid_trust_target(target: &str, segments: usize) -> bool {
    valid_package(target) && target.split('/').count() == segments
}

fn valid_desktop_id(target: &str) -> bool {
    valid_package(target)
        && matches!(target.split('/').count(), 1 | 3)
        && target
            .split('/')
            .next_back()
            .unwrap_or("")
            .ends_with("-desktop")
}

fn valid_desktop_lifecycle_id(paths: &HostPaths, target: &str) -> bool {
    if valid_desktop_id(target) {
        return true;
    }
    if !valid_package(target) || !matches!(target.split('/').count(), 1 | 3) {
        return false;
    }
    let short = target.split('/').next_back().unwrap_or("");
    paths
        .prefix
        .join("opt")
        .join(short)
        .join("share")
        .join(short)
        .join("ohos/app.json")
        .is_file()
}

fn desktop_direct_install_allowed(paths: &HostPaths, id: &str) -> bool {
    valid_desktop_lifecycle_id(paths, id) && id.split('/').next_back() != Some("harbor-desktop")
}

fn valid_service_name(target: &str) -> bool {
    if target.is_empty() || target.len() > 128 {
        return false;
    }
    let mut chars = target.bytes();
    let first = match chars.next() {
        Some(c) => c,
        None => return false,
    };
    first.is_ascii_alphanumeric()
        && chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, b'+' | b'_' | b'.' | b'@' | b'-'))
}

fn valid_variant(target: &str) -> bool {
    if target.is_empty() {
        return false;
    }
    let mut chars = target.bytes();
    let first = match chars.next() {
        Some(c) => c,
        None => return false,
    };
    first.is_ascii_alphanumeric()
        && chars.all(|c| c.is_ascii_alphanumeric() || c == b'_' || c == b'-')
}

fn valid_bundle_file(argument: &str, home: &Path) -> bool {
    let value = match argument.strip_prefix("--file=") {
        Some(v) => v,
        None => return false,
    };
    if value.is_empty() {
        return false;
    }
    if Path::new(value).is_absolute() {
        return export_target_path(home, value).is_ok();
    }
    if value.len() > 121 {
        return false;
    }
    let mut chars = value.bytes();
    let first = chars.next().unwrap();
    first.is_ascii_alphanumeric()
        && chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, b'.' | b'_' | b'-'))
}

fn export_target_path(home: &Path, requested: &str) -> io::Result<PathBuf> {
    if requested.is_empty()
        || requested.len() > 4096
        || requested.contains('\0')
        || !Path::new(requested).is_absolute()
    {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "export path must be absolute",
        ));
    }
    let path = Path::new(requested);
    let relative = path.strip_prefix(home).map_err(|_| {
        io::Error::new(
            io::ErrorKind::PermissionDenied,
            "export path must be inside the user home",
        )
    })?;
    if relative.as_os_str().is_empty()
        || !relative
            .components()
            .all(|component| matches!(component, std::path::Component::Normal(_)))
        || path.file_name().is_none()
    {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "invalid export path",
        ));
    }
    Ok(path.to_path_buf())
}

fn is_read_command(arguments: &[String]) -> bool {
    READ_COMMANDS.iter().any(|command| {
        command.len() == arguments.len()
            && command
                .iter()
                .zip(arguments.iter())
                .all(|(left, right)| *left == right.as_str())
    })
}

fn classify_brew_command(arguments: &[String], home: &Path) -> Result<JobKind, String> {
    if arguments.is_empty() {
        return Err("Unsupported Homebrew operation".into());
    }
    if is_read_command(arguments) {
        return Ok(JobKind::Read);
    }
    let values: Vec<&str> = arguments.iter().map(String::as_str).collect();
    match values.as_slice() {
        ["update"]
        | ["update", "--quiet"]
        | ["update-if-needed"]
        | ["cleanup"]
        | ["cleanup", "--prune=all"] => return Ok(JobKind::Write),
        _ => {}
    }
    if arguments.len() == 2 && matches!(values[0], "link" | "unlink" | "pin" | "unpin") {
        let target = values[1];
        if valid_package(target) {
            return Ok(JobKind::Write);
        }
    }
    if values.len() >= 2 && values[0] == "bundle" && values[1] == "dump" {
        let rest = &values[2..];
        let files: Vec<&&str> = rest
            .iter()
            .filter(|arg| arg.starts_with("--file="))
            .collect();
        if rest.len() == 2
            && rest.contains(&"--force")
            && files.len() == 1
            && valid_bundle_file(files[0], home)
        {
            return Ok(JobKind::Write);
        }
    }
    if values.len() >= 3
        && values[0] == "bundle"
        && values[1] == "install"
        && ((values.len() == 3 && valid_bundle_file(values[2], home))
            || (values.len() == 4
                && values[2] == "--no-upgrade"
                && valid_bundle_file(values[3], home)))
    {
        return Ok(JobKind::Write);
    }
    if arguments.len() == 2
        && matches!(values[0], "tap" | "untap")
        && valid_trust_target(values[1], 2)
    {
        return Ok(JobKind::Write);
    }
    if arguments.len() == 3
        && matches!(values[0], "install" | "reinstall")
        && matches!(values[1], "--formula" | "--cask")
    {
        let target = values[2];
        if valid_package(target) && matches!(target.split('/').count(), 1 | 3) {
            if values[0] == "reinstall" && is_self_managed(target) {
                return Err(
                    "Update or uninstall BrewUI and Harbor from the Harmonybrew terminal".into(),
                );
            }
            return Ok(JobKind::Write);
        }
    }
    if values[0] == "trust" || values[0] == "untrust" {
        if arguments.len() == 2 && valid_trust_target(values[1], 2) {
            return Ok(JobKind::Write);
        }
        if arguments.len() == 3 && values[1] == "--formula" && valid_trust_target(values[2], 3) {
            return Ok(JobKind::Write);
        }
    }
    if valid_fix_argv(&values) {
        return Ok(JobKind::Write);
    }
    let prefixes: &[(&[&str], JobKind)] = &[
        (&["upgrade", "--dry-run", "--formula"], JobKind::Preview),
        (&["upgrade", "--dry-run", "--cask"], JobKind::Preview),
        (&["upgrade", "--formula"], JobKind::Write),
        (&["upgrade", "--cask"], JobKind::Write),
        (&["uninstall", "--formula"], JobKind::Write),
        (&["uninstall", "--cask"], JobKind::Write),
    ];
    for (prefix, kind) in prefixes {
        if values.len() >= prefix.len() && values[..prefix.len()] == **prefix {
            let names = &values[prefix.len()..];
            if names.is_empty() || !names.iter().all(|name| valid_package(name)) {
                continue;
            }
            if prefix[0] == "uninstall" && names.len() != 1 {
                continue;
            }
            let self_upgrade = prefix[0] == "upgrade"
                && names.len() == 1
                && matches!(
                    names[0],
                    "brewui-desktop" | "social4hyq/core/brewui-desktop"
                );
            if *kind == JobKind::Write
                && names.iter().any(|name| is_self_managed(name))
                && !self_upgrade
            {
                return Err(
                    "Update or uninstall BrewUI and Harbor from the Harmonybrew terminal".into(),
                );
            }
            return Ok(*kind);
        }
    }
    Err("Unsupported Homebrew operation".into())
}

fn valid_fix_argv(values: &[&str]) -> bool {
    let Some(sub) = values.first().copied() else {
        return false;
    };
    match sub {
        "update" => values == ["update"] || values == ["update", "--quiet"],
        "cleanup" => values == ["cleanup"] || values == ["cleanup", "--prune=all"],
        "link" | "unlink" => {
            let names = &values[1..];
            !names.is_empty() && names.len() <= 20 && names.iter().all(|n| valid_package(n))
        }
        "install" => {
            let rest = &values[1..];
            let names = match rest.first().copied() {
                Some("--formula" | "--cask") => &rest[1..],
                _ => rest,
            };
            if names.is_empty() || names.len() > 20 || !names.iter().all(|n| valid_package(n)) {
                return false;
            }
            names.iter().all(|n| matches!(n.split('/').count(), 1 | 3))
        }
        _ => false,
    }
}

fn classify_ohos_app(paths: &HostPaths, arguments: &[String]) -> Result<JobKind, String> {
    if arguments.len() < 2 || arguments[0] != "ohos-app" {
        return Err("Unsupported ohos-app operation".into());
    }
    let command = arguments[1].as_str();
    let rest = &arguments[2..];
    if command == "state" {
        if rest.is_empty() || rest == ["--json"] {
            return Ok(JobKind::Read);
        }
        if valid_desktop_lifecycle_id(paths, &rest[0])
            && (rest.len() == 1 || (rest.len() == 2 && rest[1] == "--json"))
        {
            return Ok(JobKind::Read);
        }
        return Err("Unsupported ohos-app operation".into());
    }
    if command == "doctor" {
        // Read-only environment check: doctor [<id>] [--json]
        if rest.is_empty() || rest == ["--json"] {
            return Ok(JobKind::Read);
        }
        if valid_desktop_lifecycle_id(paths, &rest[0])
            && (rest.len() == 1 || (rest.len() == 2 && rest[1] == "--json"))
        {
            return Ok(JobKind::Read);
        }
        return Err("Unsupported ohos-app operation".into());
    }
    if matches!(command, "start" | "stop" | "uninstall") {
        let valid_flags =
            rest.len() == 1 || (command != "uninstall" && rest.len() == 2 && rest[1] == "--json");
        if rest.is_empty() || !valid_flags || !valid_desktop_lifecycle_id(paths, &rest[0]) {
            return Err("Unsupported ohos-app operation".into());
        }
        let short = rest[0].split('/').next_back().unwrap_or("");
        if command != "start" && is_self_managed(short) {
            return Err("Manage this application from the Harmonybrew terminal".into());
        }
        return Ok(JobKind::Write);
    }
    if command == "install" {
        if rest.is_empty() || !desktop_direct_install_allowed(paths, &rest[0]) {
            return Err("Unsupported ohos-app operation".into());
        }
        let mut index = 1;
        while index < rest.len() {
            match rest[index].as_str() {
                "--start" | "--json" => index += 1,
                "--variant" => {
                    if index + 1 >= rest.len() || !valid_variant(&rest[index + 1]) {
                        return Err("Unsupported ohos-app operation".into());
                    }
                    index += 2;
                }
                _ => return Err("Unsupported ohos-app operation".into()),
            }
        }
        return Ok(JobKind::Write);
    }
    if command == "sync" {
        let mut dry_run = false;
        let mut seen_flag = false;
        for arg in rest {
            match arg.as_str() {
                "--dry-run" => {
                    dry_run = true;
                    seen_flag = true;
                }
                "--json" => {
                    seen_flag = true;
                }
                value if !seen_flag && valid_desktop_lifecycle_id(paths, value) => {
                    let short = value.split('/').next_back().unwrap_or("");
                    if is_self_managed(short) {
                        return Err(
                            "Manage this application from the Harmonybrew terminal".into(),
                        );
                    }
                }
                _ => return Err("Unsupported ohos-app operation".into()),
            }
        }
        return Ok(if dry_run {
            JobKind::Read
        } else {
            JobKind::Write
        });
    }
    Err("Unsupported ohos-app operation".into())
}

fn classify_ohos_hap(arguments: &[String]) -> Result<JobKind, String> {
    if arguments.len() != 3 || arguments[0] != "ohos-hap" || arguments[1] != "auth" {
        return Err("Unsupported ohos-hap operation".into());
    }
    match arguments[2].as_str() {
        "status" => Ok(JobKind::Read),
        "login" => Ok(JobKind::Write),
        _ => Err("Unsupported ohos-hap operation".into()),
    }
}

fn classify_brew_services(arguments: &[String]) -> Result<JobKind, String> {
    if arguments.len() < 2 || arguments[0] != "brew-services" {
        return Err("Unsupported brew-services operation".into());
    }
    let command = arguments[1].as_str();
    let rest = &arguments[2..];
    if command == "cleanup" && (rest.is_empty() || rest == ["--prune"]) {
        return Ok(JobKind::Write);
    }
    if matches!(command, "start" | "stop" | "restart") && rest.len() == 1 {
        let target = &rest[0];
        if target == "brewui-desktop" || target == "harbor-desktop" {
            return Err(
                "Manage the BrewUI and Harbor services from the Harmonybrew terminal".into(),
            );
        }
        if valid_service_name(target) {
            return Ok(JobKind::Write);
        }
    }
    Err("Unsupported brew-services operation".into())
}

fn resolve_command(
    paths: &HostPaths,
    arguments: &[String],
) -> Result<(PathBuf, Vec<String>, JobKind), String> {
    if arguments.is_empty() {
        return Err("Unsupported Homebrew operation".into());
    }
    if arguments[0] == "ohos-app" {
        let kind = classify_ohos_app(paths, arguments)?;
        return Ok((paths.ohos_app.clone(), arguments[1..].to_vec(), kind));
    }
    if arguments[0] == "ohos-hap" {
        let kind = classify_ohos_hap(arguments)?;
        return Ok((paths.ohos_hap.clone(), arguments[1..].to_vec(), kind));
    }
    if arguments[0] == "brew-services" {
        let kind = classify_brew_services(arguments)?;
        return Ok((paths.brew_services.clone(), arguments[1..].to_vec(), kind));
    }
    let kind = classify_brew_command(arguments, &paths.home)?;
    Ok((paths.brew.clone(), arguments.to_vec(), kind))
}

const PROXY_ENV_KEYS: &[&str] = &[
    "HTTP_PROXY",
    "HTTPS_PROXY",
    "ALL_PROXY",
    "http_proxy",
    "https_proxy",
    "all_proxy",
    "NO_PROXY",
    "no_proxy",
];

const SYSTEM_CA_PATH: &str = "/system/etc/security/certificates";

fn encode_proxy_userinfo(raw: &str) -> String {
    let mut out = String::new();
    for byte in raw.bytes() {
        if byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'.' | b'_' | b'~') {
            out.push(byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

fn proxy_environment_from_json(value: &Json) -> Vec<(String, String)> {
    let host = value
        .get("host")
        .and_then(Json::as_str)
        .unwrap_or("")
        .trim();
    if host.is_empty() {
        return Vec::new();
    }
    let port = match value.get("port") {
        Some(Json::Num(text)) => text.parse::<u32>().ok(),
        Some(Json::Str(text)) => text.parse::<u32>().ok(),
        _ => None,
    }
    .unwrap_or(0);
    if port == 0 || port > 65535 {
        return Vec::new();
    }
    let username = value.get("username").and_then(Json::as_str).unwrap_or("");
    let password = value.get("password").and_then(Json::as_str).unwrap_or("");
    let exclusions: Vec<&str> = value
        .get("exclusionList")
        .and_then(Json::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(Json::as_str)
                .map(str::trim)
                .filter(|item| !item.is_empty())
                .collect()
        })
        .unwrap_or_default();
    if exclusions.len() == 1 && exclusions[0] == "*" {
        return Vec::new();
    }
    let host_literal = if host.contains(':') && !host.starts_with('[') {
        format!("[{host}]")
    } else {
        host.to_string()
    };
    let mut userinfo = String::new();
    if !username.is_empty() || !password.is_empty() {
        userinfo.push_str(&encode_proxy_userinfo(username));
        if !password.is_empty() {
            userinfo.push(':');
            userinfo.push_str(&encode_proxy_userinfo(password));
        }
        userinfo.push('@');
    }
    let address = format!("http://{userinfo}{host_literal}:{port}");
    let mut bypass: Vec<String> = vec![
        "localhost".to_string(),
        "127.0.0.1".to_string(),
        "::1".to_string(),
    ];
    for item in exclusions {
        if item == "*" || bypass.iter().any(|existing| existing == item) {
            continue;
        }
        bypass.push(item.to_string());
    }
    let no_proxy = bypass.join(",");
    let mut env = Vec::with_capacity(8);
    for key in [
        "HTTP_PROXY",
        "HTTPS_PROXY",
        "ALL_PROXY",
        "http_proxy",
        "https_proxy",
        "all_proxy",
    ] {
        env.push((key.to_string(), address.clone()));
    }
    for key in ["NO_PROXY", "no_proxy"] {
        env.push((key.to_string(), no_proxy.clone()));
    }
    env
}

#[derive(Default)]
struct ProxyFileConfig {
    environment: Vec<(String, String)>,
    ca_cert_file: Option<String>,
}

fn ca_cert_file_from_json(value: &Json) -> Option<String> {
    value
        .get("ca_cert_file")
        .and_then(Json::as_str)
        .map(str::trim)
        .filter(|path| !path.is_empty())
        .map(str::to_string)
}

fn ca_cert_file_available(path: &str) -> bool {
    let metadata = match fs::metadata(path) {
        Ok(metadata) => metadata,
        Err(_) => return false,
    };
    if metadata.len() == 0 {
        return false;
    }
    fs::read_to_string(path)
        .map(|content| !content.trim().is_empty())
        .unwrap_or(false)
}

fn ca_environment(ca_cert_file: Option<&str>) -> Vec<(String, String)> {
    let Some(path) = ca_cert_file.map(str::trim).filter(|path| !path.is_empty()) else {
        return Vec::new();
    };
    if !ca_cert_file_available(path) {
        return Vec::new();
    }
    vec![
        ("CURL_CA_BUNDLE".to_string(), path.to_string()),
        ("SSL_CERT_FILE".to_string(), path.to_string()),
        ("SSL_CERT_DIR".to_string(), SYSTEM_CA_PATH.to_string()),
        ("GIT_SSL_CAINFO".to_string(), path.to_string()),
        ("GIT_SSL_CAPATH".to_string(), SYSTEM_CA_PATH.to_string()),
    ]
}

fn proxy_file_config_from_json(value: &Json) -> ProxyFileConfig {
    ProxyFileConfig {
        environment: proxy_environment_from_json(value),
        ca_cert_file: ca_cert_file_from_json(value),
    }
}

fn proxy_file_config_from_file(path: &Path) -> ProxyFileConfig {
    let deadline = Instant::now() + Duration::from_millis(800);
    loop {
        if let Ok(raw) = fs::read_to_string(path) {
            if let Ok(value) = JsonParser::parse(&raw) {
                return proxy_file_config_from_json(&value);
            }
        }
        if Instant::now() >= deadline {
            return ProxyFileConfig::default();
        }
        thread::sleep(Duration::from_millis(25));
    }
}

fn brew_environment(paths: &HostPaths, interactive: bool) -> Vec<(String, String)> {
    let mut envs: Vec<(String, String)> = Vec::new();
    for key in [
        "USER",
        "LOGNAME",
        "TMPDIR",
        "HOMEBREW_TEMP",
        "XDG_CONFIG_HOME",
        "HOMEBREW_XDG_CONFIG_HOME",
    ] {
        if let Ok(value) = env::var(key) {
            if !value.is_empty() {
                envs.push((key.to_string(), value));
            }
        }
    }
    let bin_dir = paths
        .brew
        .parent()
        .unwrap_or(Path::new(""))
        .to_string_lossy()
        .to_string();
    let sbin_dir = paths.prefix.join("sbin").to_string_lossy().to_string();
    envs.extend([
        ("HOME".into(), paths.home.to_string_lossy().to_string()),
        ("SHELL".into(), "/usr/bin/zsh".into()),
        ("LANG".into(), "en_US.UTF-8".into()),
        (
            "TERM".into(),
            if interactive {
                "xterm-256color".into()
            } else {
                "dumb".into()
            },
        ),
        (
            "PATH".into(),
            format!("{bin_dir}:{sbin_dir}:/usr/bin:/bin:/usr/sbin:/sbin"),
        ),
        (
            "HOMEBREW_PREFIX".into(),
            paths.prefix.to_string_lossy().to_string(),
        ),
        ("HOMEBREW_NO_AUTO_UPDATE".into(), "1".into()),
        ("HOMEBREW_NO_ANALYTICS".into(), "1".into()),
    ]);
    if !interactive {
        envs.push(("HOMEBREW_NO_COLOR".into(), "1".into()));
    }
    for key in PROXY_ENV_KEYS {
        if let Ok(value) = env::var(key) {
            if !value.is_empty() {
                envs.push((key.to_string(), value));
            }
        }
    }
    if let Some(path) = env::var_os("BREWUI_PROXY_FILE") {
        let config = proxy_file_config_from_file(Path::new(&path));
        for (key, _) in &config.environment {
            envs.retain(|(existing, _)| existing != key);
        }
        envs.extend(config.environment);
        let ca_env = ca_environment(config.ca_cert_file.as_deref());
        for (key, _) in &ca_env {
            envs.retain(|(existing, _)| existing != key);
        }
        envs.extend(ca_env);
    }
    envs
}

fn brew_user_config_home_from(
    home: &Path,
    xdg_config_home: Option<&str>,
    homebrew_xdg_config_home: Option<&str>,
) -> PathBuf {
    if let Some(path) = xdg_config_home.filter(|value| !value.is_empty()) {
        return Path::new(path).join("homebrew");
    }
    if let Some(path) = homebrew_xdg_config_home.filter(|value| !value.is_empty()) {
        return Path::new(path).join("homebrew");
    }
    home.join(".homebrew")
}

fn apply_brew_env(command: &mut Command, paths: &HostPaths, interactive: bool) {
    command.current_dir(&paths.home);
    command.env_clear();
    for (key, value) in brew_environment(paths, interactive) {
        command.env(key, value);
    }
    if command.get_program() == paths.brew.as_os_str() {
        command.env_remove("HOMEBREW_XDG_CONFIG_HOME");
    }
}

fn random_hex(bytes: usize) -> String {
    let mut buffer = vec![0u8; bytes];
    if let Ok(mut file) = File::open("/dev/urandom") {
        if file.read_exact(&mut buffer).is_ok() {
            return buffer.iter().map(|byte| format!("{byte:02x}")).collect();
        }
    }
    let mut state = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos() as u64)
        .unwrap_or(0)
        ^ (std::process::id() as u64);
    for byte in buffer.iter_mut().take(bytes) {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        *byte = (state & 0xff) as u8;
    }
    buffer.iter().map(|byte| format!("{byte:02x}")).collect()
}

fn make_temp_dir(prefix: &str) -> io::Result<PathBuf> {
    let base = env::temp_dir();
    for _ in 0..128 {
        let serial = TEMP_COUNTER.fetch_add(1, Ordering::SeqCst);
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let dir = base.join(format!(
            "{prefix}{}-{}-{}",
            std::process::id(),
            nanos,
            serial
        ));
        match fs::create_dir(&dir) {
            Ok(()) => return Ok(dir),
            Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
            Err(error) => return Err(error),
        }
    }
    Err(io::Error::new(
        io::ErrorKind::AlreadyExists,
        "could not allocate temporary directory",
    ))
}

fn read_tail(path: &Path, limit: u64) -> String {
    let mut file = match File::open(path) {
        Ok(file) => file,
        Err(_) => return String::new(),
    };
    let length = file.metadata().map(|metadata| metadata.len()).unwrap_or(0);
    if length > limit {
        let _ = file.seek(SeekFrom::Start(length - limit));
    }
    let mut buffer = Vec::new();
    let _ = file.take(limit).read_to_end(&mut buffer);
    String::from_utf8_lossy(&buffer).into_owned()
}

fn open_pty() -> io::Result<(File, File)> {
    let master_fd = unsafe { posix_openpt(O_RDWR | O_NOCTTY) };
    if master_fd < 0 {
        return Err(io::Error::last_os_error());
    }
    let master = unsafe { File::from_raw_fd(master_fd) };
    if unsafe { grantpt(master_fd) } != 0 || unsafe { unlockpt(master_fd) } != 0 {
        return Err(io::Error::last_os_error());
    }
    let name_ptr = unsafe { ptsname(master_fd) };
    if name_ptr.is_null() {
        return Err(io::Error::other("ptsname failed"));
    }
    let name = unsafe { CStr::from_ptr(name_ptr) }
        .to_string_lossy()
        .into_owned();
    let slave = OpenOptions::new()
        .read(true)
        .write(true)
        .custom_flags(O_NOCTTY)
        .open(name)?;
    let flags = unsafe { fcntl(master_fd, F_GETFL) };
    if flags >= 0 {
        unsafe {
            fcntl(master_fd, F_SETFL, flags | O_NONBLOCK);
        }
    }
    Ok((master, slave))
}

fn configured_command(
    paths: &HostPaths,
    executable: &Path,
    arguments: &[String],
    interactive: bool,
) -> Command {
    let mut command = Command::new(executable);
    command.args(arguments);
    apply_brew_env(&mut command, paths, interactive);
    if arguments.len() == 3
        && arguments[0] == "info"
        && arguments[1] == "--json=v2"
        && arguments[2] == "--formula"
    {
        command.env("HOMEBREW_NO_REQUIRE_TAP_TRUST", "1");
    }
    command.process_group(0);
    unsafe {
        command.pre_exec(|| {
            umask(0o022);
            Ok(())
        });
    }
    command
}

fn drain_pty(mut master: File, stdout_path: PathBuf, exited: Arc<AtomicBool>) {
    let mut out = match OpenOptions::new()
        .create(true)
        .append(true)
        .open(&stdout_path)
    {
        Ok(file) => file,
        Err(_) => return,
    };
    let mut buffer = [0u8; 8192];
    let mut last_data = Instant::now();
    loop {
        match master.read(&mut buffer) {
            Ok(0) => {
                if exited.load(Ordering::SeqCst) && last_data.elapsed() >= Duration::from_millis(40)
                {
                    break;
                }
                thread::sleep(Duration::from_millis(10));
            }
            Ok(count) => {
                if out.write_all(&buffer[..count]).is_err() {
                    break;
                }
                let _ = out.flush();
                last_data = Instant::now();
            }
            Err(error)
                if matches!(
                    error.kind(),
                    io::ErrorKind::WouldBlock | io::ErrorKind::Interrupted
                ) =>
            {
                if exited.load(Ordering::SeqCst) && last_data.elapsed() >= Duration::from_millis(80)
                {
                    break;
                }
                thread::sleep(Duration::from_millis(10));
            }
            Err(_) => break,
        }
    }
}

struct JobInner {
    child: Child,
    exit_code: Option<i32>,
    cancelled: bool,
    exited: Arc<AtomicBool>,
}

struct Job {
    kind: JobKind,
    directory: PathBuf,
    stdout_path: PathBuf,
    stderr_path: PathBuf,
    inner: Mutex<JobInner>,
    pty_thread: Option<thread::JoinHandle<()>>,
    exited: Arc<AtomicBool>,
}

impl Drop for Job {
    fn drop(&mut self) {
        if self.exited.load(Ordering::SeqCst) {
            if let Some(handle) = self.pty_thread.take() {
                let _ = handle.join();
            }
        }
        let _ = fs::remove_dir_all(&self.directory);
    }
}

fn read_range_utf8(path: &Path, start: u64) -> (String, u64) {
    let mut file = match File::open(path) {
        Ok(file) => file,
        Err(_) => return (String::new(), start),
    };
    let length = file.metadata().map(|metadata| metadata.len()).unwrap_or(0);
    if start >= length {
        return (String::new(), start.min(length));
    }
    let _ = file.seek(SeekFrom::Start(start));
    let mut buffer = Vec::new();
    let _ = file.read_to_end(&mut buffer);
    let mut valid = buffer.len();
    while valid > 0 && std::str::from_utf8(&buffer[..valid]).is_err() {
        valid -= 1;
    }
    let text = String::from_utf8_lossy(&buffer[..valid]).into_owned();
    (text, start + valid as u64)
}

impl Job {
    fn spawn(
        paths: &HostPaths,
        executable: &Path,
        arguments: &[String],
        kind: JobKind,
    ) -> io::Result<Arc<Job>> {
        let directory = make_temp_dir("brewui-job-")?;
        let stdout_path = directory.join("stdout");
        let stderr_path = directory.join("stderr");
        File::create(&stdout_path)?;
        let exited = Arc::new(AtomicBool::new(false));
        let interactive = kind != JobKind::Read;
        let mut pty_thread = None;

        let child_result: io::Result<Child> = if interactive {
            match open_pty() {
                Ok((master, slave)) => {
                    let mut command = configured_command(paths, executable, arguments, true);
                    command.stdin(Stdio::null());
                    command.stdout(Stdio::from(slave.try_clone()?));
                    command.stderr(Stdio::from(slave));
                    let child = command.spawn();
                    if child.is_ok() {
                        let exited_thread = Arc::clone(&exited);
                        let output_path = stdout_path.clone();
                        pty_thread = Some(thread::spawn(move || {
                            drain_pty(master, output_path, exited_thread);
                        }));
                    }
                    child
                }
                Err(_) => {
                    let stdout = OpenOptions::new().write(true).open(&stdout_path)?;
                    let stderr = stdout.try_clone()?;
                    let mut command = configured_command(paths, executable, arguments, true);
                    command.stdin(Stdio::null());
                    command.stdout(Stdio::from(stdout));
                    command.stderr(Stdio::from(stderr));
                    command.spawn()
                }
            }
        } else {
            let stdout = OpenOptions::new().write(true).open(&stdout_path)?;
            let stderr = File::create(&stderr_path)?;
            let mut command = configured_command(paths, executable, arguments, false);
            command.stdin(Stdio::null());
            command.stdout(Stdio::from(stdout));
            command.stderr(Stdio::from(stderr));
            command.spawn()
        };

        match child_result {
            Ok(child) => Ok(Arc::new(Job {
                kind,
                directory,
                stdout_path,
                stderr_path,
                inner: Mutex::new(JobInner {
                    child,
                    exit_code: None,
                    cancelled: false,
                    exited: Arc::clone(&exited),
                }),
                pty_thread,
                exited,
            })),
            Err(error) => {
                if let Some(handle) = pty_thread.take() {
                    let _ = handle.join();
                }
                let _ = fs::remove_dir_all(&directory);
                Err(error)
            }
        }
    }

    fn poll_locked(&self, inner: &mut JobInner) -> Option<i32> {
        if let Some(code) = inner.exit_code {
            inner.exited.store(true, Ordering::SeqCst);
            return Some(code);
        }
        match inner.child.try_wait() {
            Ok(Some(status)) => {
                let code = status.code().unwrap_or(-1);
                inner.exit_code = Some(code);
                inner.exited.store(true, Ordering::SeqCst);
                Some(code)
            }
            _ => None,
        }
    }

    fn is_running(&self) -> bool {
        let mut inner = self.inner.lock().unwrap();
        self.poll_locked(&mut inner).is_none()
    }

    fn status_at(&self, offset: Option<u64>) -> String {
        let mut inner = self.inner.lock().unwrap();
        let code = self.poll_locked(&mut inner);
        if self.kind == JobKind::Read && code.is_none() && offset.is_none() {
            return "{\"exitCode\":null,\"output\":\"\",\"cancelled\":false}".to_string();
        }
        let limit = if self.kind == JobKind::Read {
            MAX_OUTPUT
        } else {
            WRITE_OUTPUT_LIMIT
        };
        if self.kind == JobKind::Read {
            let size = fs::metadata(&self.stdout_path)
                .map(|m| m.len())
                .unwrap_or(0);
            if size > limit {
                return "{\"exitCode\":1,\"output\":\"Read output exceeds 16 MiB\",\"cancelled\":false}"
                    .to_string();
            }
        }
        let length = fs::metadata(&self.stdout_path)
            .map(|metadata| metadata.len())
            .unwrap_or(0);
        let (mut output, next_offset) = match offset {
            Some(start) => read_range_utf8(&self.stdout_path, start),
            None => (read_tail(&self.stdout_path, limit), length),
        };
        if self.kind == JobKind::Read && output.is_empty() && code.is_some() {
            let stderr_output = read_tail(&self.stderr_path, 64 * 1024);
            if !stderr_output.is_empty() {
                output = stderr_output;
            }
        }
        let exit = match code {
            Some(value) => value.to_string(),
            None => "null".to_string(),
        };
        let extra = match offset {
            Some(_) => format!(",\"offset\":{},\"length\":{}", next_offset, length),
            None => String::new(),
        };
        format!(
            "{{\"exitCode\":{},\"output\":\"{}\",\"cancelled\":{}{}}}",
            exit,
            json_escape(&output),
            inner.cancelled,
            extra
        )
    }

    fn cancel(&self) {
        let mut inner = self.inner.lock().unwrap();
        if self.poll_locked(&mut inner).is_some() {
            return;
        }
        let pid = inner.child.id() as i32;
        unsafe {
            kill(-pid, 15);
        }
        inner.cancelled = true;
        let deadline = Instant::now() + Duration::from_secs(1);
        while Instant::now() < deadline {
            if self.poll_locked(&mut inner).is_some() {
                return;
            }
            thread::sleep(Duration::from_millis(10));
        }
        unsafe {
            kill(-pid, 9);
        }
        let deadline = Instant::now() + Duration::from_secs(2);
        while Instant::now() < deadline {
            if self.poll_locked(&mut inner).is_some() {
                return;
            }
            thread::sleep(Duration::from_millis(10));
        }
    }
}

fn service_unit_controllable(unit: &str, home: &Path, uid: u32) -> bool {
    if unit.is_empty() || !Path::new(unit).is_absolute() {
        return false;
    }
    let home_text = home.to_string_lossy();
    if unit != home_text && !unit.starts_with(&format!("{home_text}/")) {
        return false;
    }
    match fs::metadata(unit) {
        Ok(metadata) => metadata.uid() == uid,
        Err(_) => false,
    }
}

const INSTALLED_INFO_CACHE_TTL: Duration = Duration::from_secs(20);

fn installed_info_cache_fresh(
    fetched_at: Instant,
    now: Instant,
    force: bool,
    ttl: Duration,
) -> bool {
    !force && now.duration_since(fetched_at) < ttl
}

struct ServerState {
    paths: HostPaths,
    token: String,
    harbor: bool,
    jobs: Mutex<HashMap<String, Arc<Job>>>,
    info_cache: Mutex<Option<(Instant, String)>>,
    info_lock: Mutex<()>,
}

impl ServerState {
    fn installed_info(&self, force: bool) -> Result<String, ApiError> {
        let _single_flight = self.info_lock.lock().unwrap();
        let cached = {
            let cache = self.info_cache.lock().unwrap();
            cache.as_ref().and_then(|(fetched_at, body)| {
                if installed_info_cache_fresh(
                    *fetched_at,
                    Instant::now(),
                    force,
                    INSTALLED_INFO_CACHE_TTL,
                ) {
                    Some(body.clone())
                } else {
                    None
                }
            })
        };
        if let Some(body) = cached {
            return Ok(body);
        }
        let args = vec![
            "info".to_string(),
            "--installed".to_string(),
            "--json=v2".to_string(),
        ];
        let (code, stdout, stderr) = run_sync(
            &self.paths.brew,
            &args,
            &self.paths,
            Duration::from_secs(45),
        )
        .map_err(|_| ApiError::Internal("Could not read installed Homebrew inventory".into()))?;
        if code != 0 || !stdout.trim_start().starts_with('{') {
            let detail = stderr.trim();
            let message = if detail.is_empty() {
                "Could not read installed Homebrew inventory".to_string()
            } else {
                detail.chars().take(300).collect()
            };
            return Err(ApiError::Internal(message));
        }
        *self.info_cache.lock().unwrap() = Some((Instant::now(), stdout.clone()));
        Ok(stdout)
    }

    fn start_job(self: &Arc<Self>, arguments: &[String]) -> Result<String, ApiError> {
        let (executable, argv, kind) =
            resolve_command(&self.paths, arguments).map_err(ApiError::Bad)?;
        if kind != JobKind::Read {
            *self.info_cache.lock().unwrap() = None;
        }
        if arguments.len() >= 3
            && arguments[0] == "brew-services"
            && matches!(arguments[1].as_str(), "start" | "stop" | "restart")
        {
            let name = &arguments[2];
            let info_args = vec!["info".to_string(), name.clone()];
            let (code, stdout, _) = run_sync(
                &self.paths.brew_services,
                &info_args,
                &self.paths,
                Duration::from_secs(4),
            )
            .map_err(|_| ApiError::Bad("Could not inspect service ownership".into()))?;
            if code != 0 {
                return Err(ApiError::Bad(format!("Service not found: {name}")));
            }
            let details = parse_service_info(&stdout);
            let unit = details.get("unit").cloned().unwrap_or_default();
            let uid = unsafe { getuid() };
            if !service_unit_controllable(&unit, &self.paths.home, uid) {
                return Err(ApiError::Bad(
                    "Only services owned by the current user can be managed here".into(),
                ));
            }
        }
        let mut jobs = self.jobs.lock().unwrap();
        if kind != JobKind::Read
            && jobs
                .values()
                .any(|job| job.kind != JobKind::Read && job.is_running())
        {
            return Err(ApiError::Bad(
                "Another Homebrew operation is already running".into(),
            ));
        }
        if jobs.len() >= MAX_JOBS {
            let finished = jobs
                .iter()
                .find(|(_, job)| !job.is_running())
                .map(|(id, _)| id.clone());
            if let Some(id) = finished {
                jobs.remove(&id);
            } else {
                return Err(ApiError::Bad("Too many running Homebrew jobs".into()));
            }
        }
        let id = random_hex(16);
        let job = Job::spawn(&self.paths, &executable, &argv, kind).map_err(|_| {
            ApiError::Internal("Could not run or stop Harmonybrew on the host".into())
        })?;
        jobs.insert(id.clone(), job);
        Ok(id)
    }
}

#[derive(Debug)]
enum ApiError {
    Bad(String),
    NotFound(String),
    MethodNotAllowed(String),
    Internal(String),
}

fn json_escape(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 8);
    for ch in text.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            '\u{08}' => out.push_str("\\b"),
            '\u{0c}' => out.push_str("\\f"),
            ch if (ch as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", ch as u32)),
            ch => out.push(ch),
        }
    }
    out
}

// ---- Minimal JSON parser/serializer ----

#[derive(Clone, Debug, PartialEq)]
enum Json {
    Null,
    Bool(bool),
    Num(String),
    Str(String),
    Arr(Vec<Json>),
    Obj(Vec<(String, Json)>),
}

impl Json {
    fn get(&self, key: &str) -> Option<&Json> {
        match self {
            Json::Obj(entries) => entries.iter().find(|(k, _)| k == key).map(|(_, v)| v),
            _ => None,
        }
    }

    fn as_str(&self) -> Option<&str> {
        match self {
            Json::Str(value) => Some(value),
            _ => None,
        }
    }

    fn as_array(&self) -> Option<&Vec<Json>> {
        match self {
            Json::Arr(values) => Some(values),
            _ => None,
        }
    }

    fn to_compact(&self) -> String {
        let mut out = String::new();
        self.write_json(&mut out, false, 0);
        out
    }

    fn write_json(&self, out: &mut String, pretty: bool, indent: usize) {
        match self {
            Json::Null => out.push_str("null"),
            Json::Bool(value) => out.push_str(if *value { "true" } else { "false" }),
            Json::Num(value) => out.push_str(value),
            Json::Str(value) => {
                out.push('"');
                out.push_str(&json_escape(value));
                out.push('"');
            }
            Json::Arr(values) => {
                if values.is_empty() {
                    out.push_str("[]");
                    return;
                }
                out.push('[');
                for (index, value) in values.iter().enumerate() {
                    if index > 0 {
                        out.push(',');
                    }
                    if pretty {
                        out.push('\n');
                        out.push_str(&" ".repeat(indent + 2));
                    }
                    value.write_json(out, pretty, indent + 2);
                }
                if pretty {
                    out.push('\n');
                    out.push_str(&" ".repeat(indent));
                }
                out.push(']');
            }
            Json::Obj(entries) => {
                if entries.is_empty() {
                    out.push_str("{}");
                    return;
                }
                out.push('{');
                for (index, (key, value)) in entries.iter().enumerate() {
                    if index > 0 {
                        out.push(',');
                    }
                    if pretty {
                        out.push('\n');
                        out.push_str(&" ".repeat(indent + 2));
                    }
                    out.push('"');
                    out.push_str(&json_escape(key));
                    out.push('"');
                    out.push(':');
                    if pretty {
                        out.push(' ');
                    }
                    value.write_json(out, pretty, indent + 2);
                }
                if pretty {
                    out.push('\n');
                    out.push_str(&" ".repeat(indent));
                }
                out.push('}');
            }
        }
    }
}

struct JsonParser<'a> {
    bytes: &'a [u8],
    position: usize,
}

impl<'a> JsonParser<'a> {
    fn parse(text: &'a str) -> Result<Json, String> {
        let mut parser = Self {
            bytes: text.as_bytes(),
            position: 0,
        };
        let value = parser.parse_value()?;
        parser.skip_ws();
        if parser.position != parser.bytes.len() {
            return Err("trailing JSON content".into());
        }
        Ok(value)
    }

    fn skip_ws(&mut self) {
        while self.position < self.bytes.len() {
            match self.bytes[self.position] {
                b' ' | b'\t' | b'\n' | b'\r' => self.position += 1,
                _ => break,
            }
        }
    }

    fn parse_value(&mut self) -> Result<Json, String> {
        self.skip_ws();
        let byte = *self
            .bytes
            .get(self.position)
            .ok_or_else(|| "unexpected end of JSON".to_string())?;
        match byte {
            b'n' => {
                self.expect_literal("null")?;
                Ok(Json::Null)
            }
            b't' => {
                self.expect_literal("true")?;
                Ok(Json::Bool(true))
            }
            b'f' => {
                self.expect_literal("false")?;
                Ok(Json::Bool(false))
            }
            b'"' => Ok(Json::Str(self.parse_string()?)),
            b'[' => self.parse_array(),
            b'{' => self.parse_object(),
            b'-' | b'0'..=b'9' => self.parse_number(),
            _ => Err("invalid JSON value".into()),
        }
    }

    fn expect_literal(&mut self, literal: &str) -> Result<(), String> {
        if self.bytes[self.position..].starts_with(literal.as_bytes()) {
            self.position += literal.len();
            Ok(())
        } else {
            Err("invalid JSON literal".into())
        }
    }

    fn parse_number(&mut self) -> Result<Json, String> {
        let start = self.position;
        while self.position < self.bytes.len() {
            match self.bytes[self.position] {
                b'-' | b'+' | b'.' | b'e' | b'E' | b'0'..=b'9' => self.position += 1,
                _ => break,
            }
        }
        let text = std::str::from_utf8(&self.bytes[start..self.position])
            .map_err(|_| "invalid number".to_string())?;
        Ok(Json::Num(text.to_string()))
    }

    fn parse_string(&mut self) -> Result<String, String> {
        if self.bytes.get(self.position) != Some(&b'"') {
            return Err("expected string".into());
        }
        self.position += 1;
        let mut out = String::new();
        while self.position < self.bytes.len() {
            let byte = self.bytes[self.position];
            self.position += 1;
            match byte {
                b'"' => return Ok(out),
                b'\\' => {
                    let escape = *self
                        .bytes
                        .get(self.position)
                        .ok_or_else(|| "invalid escape".to_string())?;
                    self.position += 1;
                    match escape {
                        b'"' => out.push('"'),
                        b'\\' => out.push('\\'),
                        b'/' => out.push('/'),
                        b'b' => out.push('\u{08}'),
                        b'f' => out.push('\u{0c}'),
                        b'n' => out.push('\n'),
                        b'r' => out.push('\r'),
                        b't' => out.push('\t'),
                        b'u' => {
                            let code = self.parse_hex4()?;
                            if (0xD800..=0xDBFF).contains(&code) {
                                if self.bytes.get(self.position) == Some(&b'\\')
                                    && self.bytes.get(self.position + 1) == Some(&b'u')
                                {
                                    self.position += 2;
                                    let low = self.parse_hex4()?;
                                    if (0xDC00..=0xDFFF).contains(&low) {
                                        let combined =
                                            0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00);
                                        if let Some(ch) = char::from_u32(combined) {
                                            out.push(ch);
                                        }
                                    }
                                }
                            } else if let Some(ch) = char::from_u32(code) {
                                out.push(ch);
                            }
                        }
                        _ => return Err("invalid escape".into()),
                    }
                }
                _ => {
                    let start = self.position - 1;
                    while self.position < self.bytes.len()
                        && self.bytes[self.position] != b'"'
                        && self.bytes[self.position] != b'\\'
                    {
                        self.position += 1;
                    }
                    let text = std::str::from_utf8(&self.bytes[start..self.position])
                        .map_err(|_| "invalid UTF-8 in string".to_string())?;
                    out.push_str(text);
                }
            }
        }
        Err("unterminated string".into())
    }

    fn parse_hex4(&mut self) -> Result<u32, String> {
        if self.position + 4 > self.bytes.len() {
            return Err("short unicode escape".into());
        }
        let text = std::str::from_utf8(&self.bytes[self.position..self.position + 4])
            .map_err(|_| "invalid unicode escape".to_string())?;
        self.position += 4;
        u32::from_str_radix(text, 16).map_err(|_| "invalid unicode escape".into())
    }

    fn parse_array(&mut self) -> Result<Json, String> {
        self.position += 1;
        let mut values = Vec::new();
        self.skip_ws();
        if self.bytes.get(self.position) == Some(&b']') {
            self.position += 1;
            return Ok(Json::Arr(values));
        }
        loop {
            values.push(self.parse_value()?);
            self.skip_ws();
            match self.bytes.get(self.position) {
                Some(b',') => self.position += 1,
                Some(b']') => {
                    self.position += 1;
                    return Ok(Json::Arr(values));
                }
                _ => return Err("invalid JSON array".into()),
            }
        }
    }

    fn parse_object(&mut self) -> Result<Json, String> {
        self.position += 1;
        let mut entries = Vec::new();
        self.skip_ws();
        if self.bytes.get(self.position) == Some(&b'}') {
            self.position += 1;
            return Ok(Json::Obj(entries));
        }
        loop {
            self.skip_ws();
            let key = self.parse_string()?;
            self.skip_ws();
            if self.bytes.get(self.position) != Some(&b':') {
                return Err("expected colon".into());
            }
            self.position += 1;
            let value = self.parse_value()?;
            if let Some(existing) = entries
                .iter_mut()
                .find(|(k, _): &&mut (String, Json)| k == &key)
            {
                existing.1 = value;
            } else {
                entries.push((key, value));
            }
            self.skip_ws();
            match self.bytes.get(self.position) {
                Some(b',') => self.position += 1,
                Some(b'}') => {
                    self.position += 1;
                    return Ok(Json::Obj(entries));
                }
                _ => return Err("invalid JSON object".into()),
            }
        }
    }
}

// ---- HTTP handling ----

fn send_json(stream: &mut TcpStream, status: u16, body: &str) {
    let reason = match status {
        200 => "OK",
        201 => "Created",
        400 => "Bad Request",
        401 => "Unauthorized",
        404 => "Not Found",
        405 => "Method Not Allowed",
        500 => "Internal Server Error",
        _ => "Error",
    };
    let payload = body.as_bytes();
    let header = format!(
        "HTTP/1.0 {} {}\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        status,
        reason,
        payload.len()
    );
    let _ = stream.write_all(header.as_bytes());
    let _ = stream.write_all(payload);
    let _ = stream.flush();
}

fn send_error(stream: &mut TcpStream, error: ApiError) {
    match error {
        ApiError::Bad(message) => send_json(
            stream,
            400,
            &format!("{{\"error\":\"{}\"}}", json_escape(&message)),
        ),
        ApiError::NotFound(message) => send_json(
            stream,
            404,
            &format!("{{\"error\":\"{}\"}}", json_escape(&message)),
        ),
        ApiError::MethodNotAllowed(message) => send_json(
            stream,
            405,
            &format!("{{\"error\":\"{}\"}}", json_escape(&message)),
        ),
        ApiError::Internal(message) => send_json(
            stream,
            500,
            &format!("{{\"error\":\"{}\"}}", json_escape(&message)),
        ),
    }
}

fn constant_time_eq(left: &str, right: &str) -> bool {
    let left = left.as_bytes();
    let right = right.as_bytes();
    let mut diff = left.len() ^ right.len();
    let max = left.len().max(right.len());
    for index in 0..max {
        let a = left.get(index).copied().unwrap_or(0);
        let b = right.get(index).copied().unwrap_or(0);
        diff |= (a ^ b) as usize;
    }
    diff == 0
}

fn run_sync(
    executable: &Path,
    arguments: &[String],
    paths: &HostPaths,
    timeout: Duration,
) -> io::Result<(i32, String, String)> {
    let directory = make_temp_dir("brewui-sync-")?;
    let stdout_path = directory.join("stdout");
    let stderr_path = directory.join("stderr");
    let stdout = File::create(&stdout_path)?;
    let stderr = File::create(&stderr_path)?;
    let mut command = Command::new(executable);
    command.args(arguments);
    apply_brew_env(&mut command, paths, false);
    command.stdin(Stdio::null());
    command.stdout(Stdio::from(stdout));
    command.stderr(Stdio::from(stderr));
    let mut child = command.spawn()?;
    let deadline = Instant::now() + timeout;
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status.code().unwrap_or(-1),
            Ok(None) => {
                if Instant::now() >= deadline {
                    let _ = child.kill();
                    let _ = child.wait();
                    let _ = fs::remove_dir_all(&directory);
                    return Err(io::Error::new(io::ErrorKind::TimedOut, "command timed out"));
                }
                thread::sleep(Duration::from_millis(20));
            }
            Err(error) => {
                let _ = fs::remove_dir_all(&directory);
                return Err(error);
            }
        }
    };
    let stdout = fs::read_to_string(&stdout_path).unwrap_or_default();
    let stderr = fs::read_to_string(&stderr_path).unwrap_or_default();
    let _ = fs::remove_dir_all(&directory);
    Ok((status, stdout, stderr))
}

fn parse_service_info(output: &str) -> BTreeMap<String, String> {
    let mut details = BTreeMap::new();
    for line in output.lines() {
        if let Some((key, value)) = line.split_once(':') {
            details.insert(key.trim().to_ascii_lowercase(), value.trim().to_string());
        }
    }
    details
}

fn clean_brew_env(raw: &str) -> Result<String, String> {
    let mut cleaned: Vec<String> = Vec::new();
    for line in raw.lines() {
        let stripped = line.trim();
        if stripped.is_empty() || stripped.starts_with('#') {
            cleaned.push(stripped.to_string());
            continue;
        }
        let valid = stripped
            .split_once('=')
            .map(|(key, _)| {
                key.starts_with("HOMEBREW_")
                    && key.len() > "HOMEBREW_".len()
                    && key
                        .bytes()
                        .all(|c| c.is_ascii_uppercase() || c.is_ascii_digit() || c == b'_')
            })
            .unwrap_or(false);
        if !valid {
            return Err(format!(
                "Only HOMEBREW_*=value entries are allowed: {stripped}"
            ));
        }
        cleaned.push(stripped.to_string());
    }
    let mut content = cleaned.join("\n");
    if !cleaned.is_empty() {
        content.push('\n');
    }
    Ok(content)
}

fn handle_services(
    state: &ServerState,
    stream: &mut TcpStream,
    method: &str,
    path: &str,
) -> Result<(), ApiError> {
    if method != "GET" {
        return Err(ApiError::MethodNotAllowed(
            "Unsupported request method".into(),
        ));
    }
    if path == "/services" {
        let arguments = vec!["list".to_string(), "--json".to_string()];
        let (code, stdout, stderr) = run_sync(
            &state.paths.brew_services,
            &arguments,
            &state.paths,
            Duration::from_secs(4),
        )
        .map_err(|_| ApiError::Internal("Could not run or stop Harmonybrew on the host".into()))?;
        if code != 0 {
            return Err(ApiError::Internal(
                "Could not run or stop Harmonybrew on the host".into(),
            ));
        }
        let parsed = JsonParser::parse(stdout.trim()).map_err(|_| {
            ApiError::Internal("Could not run or stop Harmonybrew on the host".into())
        })?;
        let _ = stderr;
        send_json(stream, 200, &parsed.to_compact());
        return Ok(());
    }
    let rest = match path.strip_prefix("/services/") {
        Some(rest) => rest,
        None => return Err(ApiError::NotFound("Unknown Homebrew job".into())),
    };
    let parts: Vec<&str> = rest.split('/').collect();
    if parts.len() != 2 || !valid_service_name(parts[0]) || !matches!(parts[1], "info" | "log") {
        return Err(ApiError::NotFound("Service not found".into()));
    }
    let name = parts[0];
    let action = parts[1];
    let arguments = vec!["info".to_string(), name.to_string()];
    let (code, stdout, stderr) = run_sync(
        &state.paths.brew_services,
        &arguments,
        &state.paths,
        Duration::from_secs(4),
    )
    .map_err(|_| ApiError::Internal("Could not run or stop Harmonybrew on the host".into()))?;
    if code != 0 {
        let detail = stderr.trim();
        let message = if detail.is_empty() {
            format!("Service not found: {name}")
        } else {
            detail.to_string()
        };
        return Err(ApiError::NotFound(message));
    }
    let mut details = parse_service_info(&stdout);
    let unit = details.get("unit").cloned().unwrap_or_default();
    let uid = unsafe { getuid() };
    let controllable = service_unit_controllable(&unit, &state.paths.home, uid);
    details.insert("controllable".into(), controllable.to_string());
    if action == "info" {
        let object = Json::Obj(
            details
                .into_iter()
                .map(|(k, v)| (k, Json::Str(v)))
                .collect(),
        );
        send_json(stream, 200, &object.to_compact());
        return Ok(());
    }
    let log_path = details.get("log").cloned().unwrap_or_default();
    let content = if !log_path.is_empty() && Path::new(&log_path).is_file() {
        read_tail(Path::new(&log_path), 64 * 1024)
    } else {
        String::new()
    };
    let reply = Json::Obj(vec![
        ("path".into(), Json::Str(log_path)),
        ("content".into(), Json::Str(content)),
    ]);
    send_json(stream, 200, &reply.to_compact());
    Ok(())
}

fn handle_brew_env(
    state: &ServerState,
    stream: &mut TcpStream,
    method: &str,
    body: &[u8],
) -> Result<(), ApiError> {
    let env_path = brew_env_path(&state.paths.home);
    if method == "GET" {
        let content = fs::read_to_string(&env_path).unwrap_or_default();
        let reply = Json::Obj(vec![
            (
                "path".into(),
                Json::Str(env_path.to_string_lossy().to_string()),
            ),
            ("content".into(), Json::Str(content)),
        ]);
        send_json(stream, 200, &reply.to_compact());
        return Ok(());
    }
    if body.is_empty() || body.len() > 64 * 1024 {
        return Err(ApiError::Bad("Invalid request length".into()));
    }
    let text =
        std::str::from_utf8(body).map_err(|_| ApiError::Bad("Invalid request body".into()))?;
    let parsed =
        JsonParser::parse(text).map_err(|_| ApiError::Bad("Invalid request body".into()))?;
    let raw_content = parsed
        .get("content")
        .and_then(Json::as_str)
        .ok_or_else(|| ApiError::Bad("Invalid brew.env content".into()))?;
    let content = clean_brew_env(raw_content).map_err(ApiError::Bad)?;
    if let Some(parent) = env_path.parent() {
        fs::create_dir_all(parent).map_err(|_| {
            ApiError::Internal("Could not run or stop Harmonybrew on the host".into())
        })?;
    }
    fs::write(&env_path, content)
        .map_err(|_| ApiError::Internal("Could not run or stop Harmonybrew on the host".into()))?;
    let reply = Json::Obj(vec![
        (
            "path".into(),
            Json::Str(env_path.to_string_lossy().to_string()),
        ),
        ("saved".into(), Json::Bool(true)),
    ]);
    send_json(stream, 200, &reply.to_compact());
    Ok(())
}

fn console_export_stem(label: &str) -> String {
    let mut stem = String::new();
    let mut separator = false;
    for character in label.chars() {
        if character.is_ascii_alphanumeric() || matches!(character, '-' | '_') {
            stem.push(character.to_ascii_lowercase());
            separator = false;
        } else if !stem.is_empty() && !separator {
            stem.push('-');
            separator = true;
        }
    }
    let stem = stem.trim_matches(['-', '_']).to_string();
    let stem = if stem.is_empty() {
        "console".to_string()
    } else {
        stem
    };
    stem.chars().take(48).collect()
}

fn write_export_file(
    directory: &Path,
    stem: &str,
    timestamp: u64,
    content: &str,
) -> io::Result<PathBuf> {
    fs::create_dir_all(directory)?;
    for sequence in 0..100u8 {
        let suffix = if sequence == 0 {
            String::new()
        } else {
            format!("-{sequence}")
        };
        let path = directory.join(format!("{stem}-{timestamp}{suffix}.log"));
        if !path.exists() {
            fs::write(&path, content)?;
            return Ok(path);
        }
    }
    Err(io::Error::new(
        io::ErrorKind::AlreadyExists,
        "could not allocate console export filename",
    ))
}

fn write_console_export(home: &Path, label: &str, content: &str) -> io::Result<PathBuf> {
    let stem = console_export_stem(label);
    let timestamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs();
    write_export_file(&home.join("Downloads/BrewUI"), &stem, timestamp, content)
}

fn handle_prepare_save_path(
    state: &ServerState,
    stream: &mut TcpStream,
    body: &[u8],
) -> Result<(), ApiError> {
    if body.is_empty() || body.len() > 8192 {
        return Err(ApiError::Bad("Invalid request length".into()));
    }
    let text =
        std::str::from_utf8(body).map_err(|_| ApiError::Bad("Invalid request body".into()))?;
    let parsed =
        JsonParser::parse(text).map_err(|_| ApiError::Bad("Invalid request body".into()))?;
    let requested = parsed
        .get("path")
        .and_then(Json::as_str)
        .ok_or_else(|| ApiError::Bad("Invalid save path".into()))?;
    let path = export_target_path(&state.paths.home, requested)
        .map_err(|error| ApiError::Bad(format!("Invalid save path: {error}")))?;
    let parent = path
        .parent()
        .ok_or_else(|| ApiError::Bad("Invalid save path".into()))?;
    fs::create_dir_all(parent)
        .map_err(|error| ApiError::Bad(format!("Could not create save directory: {error}")))?;
    let reply = Json::Obj(vec![(
        "path".into(),
        Json::Str(path.to_string_lossy().to_string()),
    )]);
    send_json(stream, 200, &reply.to_compact());
    Ok(())
}

fn handle_console_export(
    state: &ServerState,
    stream: &mut TcpStream,
    body: &[u8],
) -> Result<(), ApiError> {
    if body.is_empty() || body.len() > 4 * 1024 * 1024 {
        return Err(ApiError::Bad("Invalid request length".into()));
    }
    let text =
        std::str::from_utf8(body).map_err(|_| ApiError::Bad("Invalid request body".into()))?;
    let parsed =
        JsonParser::parse(text).map_err(|_| ApiError::Bad("Invalid request body".into()))?;
    let label = parsed
        .get("label")
        .and_then(Json::as_str)
        .ok_or_else(|| ApiError::Bad("Invalid console label".into()))?;
    let content = parsed
        .get("content")
        .and_then(Json::as_str)
        .ok_or_else(|| ApiError::Bad("Invalid console output".into()))?;
    let path = match parsed.get("path").and_then(Json::as_str) {
        Some(requested) => {
            let target = export_target_path(&state.paths.home, requested)
                .map_err(|error| ApiError::Bad(format!("Invalid console export path: {error}")))?;
            if let Some(parent) = target.parent() {
                fs::create_dir_all(parent).map_err(|error| {
                    ApiError::Bad(format!(
                        "Could not create console export directory: {error}"
                    ))
                })?;
            }
            fs::write(&target, content).map_err(|error| {
                ApiError::Bad(format!("Could not write console export: {error}"))
            })?;
            target
        }
        None => write_console_export(&state.paths.home, label, content)
            .map_err(|error| ApiError::Bad(format!("Could not write console export: {error}")))?,
    };
    let reply = Json::Obj(vec![
        ("path".into(), Json::Str(path.to_string_lossy().to_string())),
        ("saved".into(), Json::Bool(true)),
    ]);
    send_json(stream, 200, &reply.to_compact());
    Ok(())
}

fn brew_env_path(home: &Path) -> PathBuf {
    brew_user_config_home_from(
        home,
        env::var("XDG_CONFIG_HOME").ok().as_deref(),
        env::var("HOMEBREW_XDG_CONFIG_HOME").ok().as_deref(),
    )
    .join("brew.env")
}

fn scan_desktop_formula_dir(directory: &Path, tap: &str, ids: &mut BTreeSet<String>) {
    let Ok(entries) = fs::read_dir(directory) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let Ok(file_type) = entry.file_type() else {
            continue;
        };
        if file_type.is_dir() {
            scan_desktop_formula_dir(&path, tap, ids);
            continue;
        }
        if !file_type.is_file() || path.extension().and_then(|value| value.to_str()) != Some("rb") {
            continue;
        }
        let Ok(source) = fs::read_to_string(&path) else {
            continue;
        };
        if !source.contains("pkgshare") || !source.contains("ohos/app.json") {
            continue;
        }
        let Some(formula) = path.file_stem().and_then(|value| value.to_str()) else {
            continue;
        };
        let id = format!("{tap}/{formula}");
        if valid_package(&id) {
            ids.insert(id);
        }
    }
}

fn desktop_formula_ids(paths: &HostPaths) -> BTreeSet<String> {
    let mut ids = BTreeSet::new();
    let taps_dir = paths.prefix.join("Homebrew/Library/Taps");
    let Ok(users) = fs::read_dir(taps_dir) else {
        return ids;
    };
    for user in users.flatten() {
        let Ok(repositories) = fs::read_dir(user.path()) else {
            continue;
        };
        let user_name = user.file_name().to_string_lossy().to_ascii_lowercase();
        for repository in repositories.flatten() {
            let repository_name = repository
                .file_name()
                .to_string_lossy()
                .to_ascii_lowercase();
            let Some(tap_name) = repository_name.strip_prefix("homebrew-") else {
                continue;
            };
            let tap = format!("{user_name}/{tap_name}");
            scan_desktop_formula_dir(&repository.path().join("Formula"), &tap, &mut ids);
        }
    }
    ids
}

fn desktop_apps_reply(paths: &HostPaths) -> String {
    let mut formula_ids = desktop_formula_ids(paths);
    let mut apps: Vec<(String, Json)> = Vec::new();
    let opt_dir = paths.prefix.join("opt");
    if let Ok(entries) = fs::read_dir(&opt_dir) {
        for entry in entries.flatten() {
            let formula = entry.file_name().to_string_lossy().to_string();
            let descriptor = entry
                .path()
                .join("share")
                .join(&formula)
                .join("ohos")
                .join("app.json");
            let raw = match fs::read_to_string(&descriptor) {
                Ok(raw) => raw,
                Err(_) => continue,
            };
            let doc = match JsonParser::parse(&raw) {
                Ok(doc) => doc,
                Err(_) => continue,
            };
            let id = match doc.get("id").and_then(Json::as_str) {
                Some(value) if !value.is_empty() => value.to_string(),
                _ => continue,
            };
            let artifact = doc.get("artifact");
            let bundle_id = artifact
                .and_then(|value| value.get("bundle_id"))
                .and_then(Json::as_str)
                .unwrap_or("")
                .to_string();
            let version_name = artifact
                .and_then(|value| value.get("version_name"))
                .and_then(Json::as_str)
                .unwrap_or("")
                .to_string();
            let version_code = match artifact
                .and_then(|value| value.get("version_code"))
                .and_then(|value| match value {
                    Json::Num(number) => Some(number.clone()),
                    _ => None,
                }) {
                Some(number) => number,
                None => "0".to_string(),
            };
            let variant = doc
                .get("variants")
                .and_then(|value| value.get("default"))
                .and_then(Json::as_str)
                .unwrap_or("basic")
                .to_string();
            let delivered = Json::Obj(vec![
                ("version_name".into(), Json::Str(version_name)),
                ("version_code".into(), Json::Num(version_code)),
            ]);
            let can_install = desktop_direct_install_allowed(paths, &id);
            let app = Json::Obj(vec![
                ("id".into(), Json::Str(id.clone())),
                ("bundle_id".into(), Json::Str(bundle_id)),
                ("delivered".into(), delivered),
                ("installed".into(), Json::Null),
                ("device".into(), Json::Null),
                ("running".into(), Json::Null),
                ("variant".into(), Json::Str(variant)),
                ("state".into(), Json::Str("unknown".into())),
                ("can_install".into(), Json::Bool(can_install)),
                ("error".into(), Json::Null),
            ]);
            apps.push((id, app));
        }
    }
    formula_ids.extend(apps.iter().map(|(id, _)| id.clone()));
    apps.sort_by(|left, right| left.0.cmp(&right.0));
    let reply = Json::Obj(vec![
        ("pending".into(), Json::Num("0".into())),
        (
            "apps".into(),
            Json::Arr(apps.into_iter().map(|(_, app)| app).collect()),
        ),
        (
            "formula_ids".into(),
            Json::Arr(formula_ids.into_iter().map(Json::Str).collect()),
        ),
    ]);
    reply.to_compact()
}

fn handle_request(
    state: &Arc<ServerState>,
    stream: &mut TcpStream,
    method: &str,
    path: &str,
    query: &str,
    headers: &HashMap<String, String>,
    body: &[u8],
) -> Result<(), ApiError> {
    let header = headers
        .get("authorization")
        .map(String::as_str)
        .unwrap_or("");
    let expected = format!("Bearer {}", state.token);
    if !constant_time_eq(header, &expected) {
        return Err(ApiError::Bad(
            "BrewUI host pairing token did not match".into(),
        ));
    }
    if method == "GET" && path == "/ready" {
        let reply = format!("{{\"ready\":true,\"harbor\":{}}}", state.harbor);
        send_json(stream, 200, &reply);
        return Ok(());
    }
    if method == "GET" && path == "/desktop-apps" {
        send_json(stream, 200, &desktop_apps_reply(&state.paths));
        return Ok(());
    }
    if method == "GET" && path == "/installed-info" {
        let force = query.split('&').any(|part| part == "refresh=1");
        let body = state.installed_info(force)?;
        send_json(stream, 200, &body);
        return Ok(());
    }
    if path == "/services" || path.starts_with("/services/") {
        return handle_services(state, stream, method, path);
    }
    if (path == "/brew-env" || path.starts_with("/brew-env?")) && matches!(method, "GET" | "POST") {
        return handle_brew_env(state, stream, method, body);
    }
    if method == "POST" && path == "/prepare-save-path" {
        return handle_prepare_save_path(state, stream, body);
    }
    if method == "POST" && path == "/console-export" {
        return handle_console_export(state, stream, body);
    }
    if method == "POST" && path == "/jobs" {
        if body.is_empty() || body.len() > 64 * 1024 {
            return Err(ApiError::Bad("Invalid request length".into()));
        }
        let text =
            std::str::from_utf8(body).map_err(|_| ApiError::Bad("Invalid request body".into()))?;
        let parsed =
            JsonParser::parse(text).map_err(|_| ApiError::Bad("Invalid request body".into()))?;
        if !matches!(parsed, Json::Obj(_)) {
            return Err(ApiError::Bad("Invalid request body".into()));
        }
        let arguments = parsed
            .get("arguments")
            .and_then(Json::as_array)
            .ok_or_else(|| ApiError::Bad("Invalid Homebrew arguments".into()))?;
        let mut args: Vec<String> = Vec::new();
        for value in arguments {
            match value.as_str() {
                Some(text) => args.push(text.to_string()),
                None => return Err(ApiError::Bad("Invalid Homebrew arguments".into())),
            }
        }
        let id = state.start_job(&args)?;
        let reply = Json::Obj(vec![("id".into(), Json::Str(id))]);
        send_json(stream, 201, &reply.to_compact());
        return Ok(());
    }
    if let Some(id) = path.strip_prefix("/jobs/") {
        let valid_id = id.len() == 32 && id.bytes().all(|b| b.is_ascii_hexdigit());
        let job = if valid_id {
            state.jobs.lock().unwrap().get(id).cloned()
        } else {
            None
        };
        let job = match job {
            Some(job) => job,
            None => return Err(ApiError::NotFound("Unknown Homebrew job".into())),
        };
        if method == "DELETE" {
            job.cancel();
        } else if method != "GET" {
            return Err(ApiError::MethodNotAllowed(
                "Unsupported request method".into(),
            ));
        }
        let offset = if method == "GET" {
            query
                .split('&')
                .find_map(|pair| pair.strip_prefix("offset="))
                .and_then(|value| value.parse::<u64>().ok())
        } else {
            None
        };
        send_json(stream, 200, &job.status_at(offset));
        return Ok(());
    }
    Err(ApiError::NotFound("Unknown Homebrew job".into()))
}

fn handle_connection(mut stream: TcpStream, state: Arc<ServerState>) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(5)));
    let clone = match stream.try_clone() {
        Ok(clone) => clone,
        Err(_) => return,
    };
    let mut reader = BufReader::new(clone);
    let mut request_line = String::new();
    if reader.read_line(&mut request_line).ok().unwrap_or(0) == 0 {
        return;
    }
    let parts: Vec<&str> = request_line.split_whitespace().collect();
    if parts.len() < 2 {
        return;
    }
    let method = parts[0].to_string();
    let raw_target = parts[1].to_string();
    let (path, query) = match raw_target.split_once('?') {
        Some((path, query)) => (path.to_string(), query.to_string()),
        None => (raw_target, String::new()),
    };
    let mut headers = HashMap::new();
    let mut content_length = 0usize;
    loop {
        let mut line = String::new();
        match reader.read_line(&mut line) {
            Ok(0) | Err(_) => break,
            Ok(_) => {}
        }
        if line == "\r\n" || line == "\n" || line.trim().is_empty() {
            break;
        }
        if let Some((key, value)) = line.split_once(':') {
            let key = key.trim().to_ascii_lowercase();
            let value = value.trim().to_string();
            if key == "content-length" {
                content_length = value.parse().unwrap_or(0);
            }
            headers.insert(key, value);
        }
    }
    let mut body = vec![0u8; content_length];
    if content_length > 0 && reader.read_exact(&mut body).is_err() {
        return;
    }
    match handle_request(&state, &mut stream, &method, &path, &query, &headers, &body) {
        Ok(()) => {}
        Err(error) => {
            if matches!(error, ApiError::Bad(ref message) if message == "BrewUI host pairing token did not match")
            {
                send_json(
                    &mut stream,
                    401,
                    "{\"error\":\"BrewUI host pairing token did not match\"}",
                );
            } else {
                send_error(&mut stream, error);
            }
        }
    }
}

// ---- Local pairing ----

fn pairing_file(paths: &HostPaths) -> Result<(PathBuf, String), String> {
    let path = paths.home.join(".config").join("brewui-host").join("token");
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|error| error.to_string())?;
        let _ = fs::set_permissions(parent, fs::Permissions::from_mode(0o700));
    }
    match OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)
    {
        Ok(mut file) => {
            let mut bytes = [0; 32];
            let write_result = (|| -> io::Result<()> {
                File::open("/dev/urandom")?.read_exact(&mut bytes)?;
                let token: String = bytes.iter().map(|byte| format!("{byte:02x}")).collect();
                writeln!(file, "{token}")
            })();
            if let Err(error) = write_result {
                let _ = fs::remove_file(&path);
                return Err(error.to_string());
            }
        }
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => {}
        Err(error) => return Err(error.to_string()),
    }
    // The debug personalizer and host can start at once.
    for attempt in 0..=5 {
        let raw = fs::read_to_string(&path).map_err(|error| error.to_string())?;
        if let Ok(token) = validate_token(&raw) {
            return Ok((path, token));
        }
        if attempt < 5 {
            thread::sleep(Duration::from_millis(20));
        }
    }
    Err("Invalid local BrewUI pairing file".into())
}

fn usage() -> String {
    "Run BrewUI's fixed Homebrew and ohos-app operations for the desktop app.\n\n\
Allowlisted Homebrew package operations and the desktop HAP deployment subset\nof ohos-app (state / install / start / stop / uninstall) share one job model.\n\n\
Usage: brewui-host [OPTIONS]\n\nOptions:\n  -h, --help  show this help\n\n\
Environment:\n  BREWUI_HOST_TOKEN  optional 64-hex pairing token supplied by the HAP\n  BREWUI_HOST_PORT   optional localhost port override\n"
        .to_string()
}

#[derive(Default)]
struct Cli {
    help: bool,
}

fn parse_cli(args: &[String]) -> Result<Cli, String> {
    let mut cli = Cli::default();
    for arg in args {
        match arg.as_str() {
            "-h" | "--help" => cli.help = true,
            other => return Err(format!("unrecognized arguments: {other}")),
        }
    }
    Ok(cli)
}

fn validate_token(raw: &str) -> Result<String, String> {
    let token = raw.trim().to_string();
    if token.len() == 64
        && token
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
    {
        Ok(token)
    } else {
        Err("invalid BrewUI host token".into())
    }
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    let cli = match parse_cli(&args) {
        Ok(cli) => cli,
        Err(error) => {
            eprintln!("brewui-host: {error}");
            std::process::exit(2);
        }
    };
    if cli.help {
        print!("{}", usage());
        return;
    }
    unsafe {
        umask(0o002);
    }
    let paths = HostPaths::from_env();
    let token = match env::var("BREWUI_HOST_TOKEN") {
        Ok(raw) if !raw.trim().is_empty() => match validate_token(&raw) {
            Ok(token) => token,
            Err(error) => {
                eprintln!("brewui-host: {error}");
                std::process::exit(2);
            }
        },
        _ => match pairing_file(&paths) {
            Ok((_, token)) => token,
            Err(error) => {
                eprintln!("brewui-host: {error}");
                std::process::exit(1);
            }
        },
    };
    unsafe {
        signal(15, handle_signal);
        signal(2, handle_signal);
    }
    let port = host_port();
    let listener = match TcpListener::bind(("127.0.0.1", port)) {
        Ok(listener) => listener,
        Err(error) => {
            eprintln!("brewui-host: could not bind 127.0.0.1:{port}: {error}");
            std::process::exit(1);
        }
    };
    let _ = listener.set_nonblocking(true);
    let state = Arc::new(ServerState {
        paths,
        token,
        harbor: false,
        jobs: Mutex::new(HashMap::new()),
        info_cache: Mutex::new(None),
        info_lock: Mutex::new(()),
    });
    println!("BrewUI host listening on 127.0.0.1:{port}");
    let _ = io::stdout().flush();
    while !STOP.load(Ordering::SeqCst) {
        match listener.accept() {
            Ok((stream, _)) => {
                let state = Arc::clone(&state);
                thread::spawn(move || handle_connection(stream, state));
            }
            Err(error) if error.kind() == io::ErrorKind::WouldBlock => {
                thread::sleep(Duration::from_millis(100));
            }
            Err(_) => thread::sleep(Duration::from_millis(100)),
        }
    }
    let jobs: Vec<Arc<Job>> = state.jobs.lock().unwrap().values().cloned().collect();
    for job in jobs {
        job.cancel();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn args(values: &[&str]) -> Vec<String> {
        values.iter().map(|value| value.to_string()).collect()
    }

    #[test]
    fn installed_info_cache_respects_force_and_ttl() {
        let now = Instant::now();
        let ttl = Duration::from_secs(20);
        assert!(installed_info_cache_fresh(now, now, false, ttl));
        assert!(!installed_info_cache_fresh(now, now, true, ttl));
        assert!(!installed_info_cache_fresh(
            now - Duration::from_secs(20),
            now,
            false,
            ttl
        ));
    }

    #[test]
    fn read_commands_are_read_jobs() {
        for command in [
            &["info", "--installed", "--json=v2"][..],
            &["info", "--json=v2", "--formula"][..],
            &["doctor", "--json"][..],
            &["config"][..],
            &["tap"][..],
            &["cleanup", "--dry-run"][..],
            &["cleanup", "--dry-run", "--prune=all"][..],
        ] {
            let paths = HostPaths::for_tests();
            let (executable, argv, kind) = resolve_command(&paths, &args(command)).unwrap();
            assert_eq!(executable, paths.brew);
            assert_eq!(argv, args(command));
            assert_eq!(kind, JobKind::Read);
        }
    }

    #[test]
    fn trust_bypass_is_limited_to_desktop_catalogue_reads() {
        let paths = HostPaths::for_tests();
        let read = configured_command(
            &paths,
            &paths.brew,
            &args(&["info", "--json=v2", "--formula"]),
            false,
        );
        let trust = read
            .get_envs()
            .find(|(key, _)| key.to_string_lossy() == "HOMEBREW_NO_REQUIRE_TAP_TRUST")
            .map(|(_, value)| value.unwrap().to_string_lossy().to_string());
        assert_eq!(trust.as_deref(), Some("1"));
        for (arguments, interactive) in [
            (args(&["info", "--installed", "--json=v2"]), false),
            (args(&["install", "--formula", "demo-desktop"]), true),
        ] {
            let command = configured_command(&paths, &paths.brew, &arguments, interactive);
            assert!(
                command
                    .get_envs()
                    .all(|(key, _)| key.to_string_lossy() != "HOMEBREW_NO_REQUIRE_TAP_TRUST")
            );
        }
    }

    #[test]
    fn write_and_preview_commands_are_allowlisted() {
        let paths = HostPaths::for_tests();
        for command in [
            &["install", "--formula", "wget"][..],
            &["reinstall", "--formula", "wget"][..],
            &["upgrade", "--formula", "wget"][..],
            &["upgrade", "--cask", "demo"][..],
            &["uninstall", "--formula", "wget"][..],
            &["uninstall", "--cask", "demo"][..],
            &["pin", "wget"][..],
            &["unpin", "wget"][..],
            &["tap", "user/repo"][..],
            &["untap", "user/repo"][..],
            &["update"][..],
            &["update", "--quiet"][..],
            &["update-if-needed"][..],
            &["cleanup"][..],
            &["cleanup", "--prune=all"][..],
            &["link", "openssl@3"][..],
            &["unlink", "openssl@3"][..],
            &["bundle", "dump", "--file=Brewfile", "--force"][..],
            &["bundle", "install", "--file=Brewfile"][..],
            &["bundle", "install", "--no-upgrade", "--file=Brewfile"][..],
            &["install", "wget"][..],
            &["install", "eigen", "icu4c@79", "libunwind"][..],
            &["install", "--formula", "libnghttp2", "libngtcp2"][..],
            &["link", "dotnet@11", "lunasvg"][..],
            &[
                "bundle",
                "install",
                "--file=/home/test/Downloads/BrewUI/Brewfile",
            ][..],
            &[
                "bundle",
                "dump",
                "--file=/home/test/Downloads/BrewUI/Brewfile",
                "--force",
            ][..],
        ] {
            let (_, _, kind) = resolve_command(&paths, &args(command)).unwrap();
            assert_eq!(kind, JobKind::Write, "{command:?}");
        }
        for command in [
            &["upgrade", "--dry-run", "--formula", "wget"][..],
            &["upgrade", "--dry-run", "--cask", "demo"][..],
        ] {
            let (_, _, kind) = resolve_command(&paths, &args(command)).unwrap();
            assert_eq!(kind, JobKind::Preview, "{command:?}");
        }
    }

    #[test]
    fn self_management_stays_in_terminal_except_brewui_upgrade() {
        let paths = HostPaths::for_tests();
        for name in ["brewui-desktop", "harbor-app", "harbor-desktop"] {
            assert!(resolve_command(&paths, &args(&["uninstall", "--formula", name])).is_err());
            assert!(resolve_command(&paths, &args(&["reinstall", "--formula", name])).is_err());
        }
        for name in ["harbor-app", "harbor-desktop"] {
            assert!(resolve_command(&paths, &args(&["upgrade", "--formula", name])).is_err());
        }
        let (_, _, kind) =
            resolve_command(&paths, &args(&["upgrade", "--formula", "brewui-desktop"]))
                .expect("explicit BrewUI self-upgrade is allowlisted");
        assert_eq!(kind, JobKind::Write);
        let (_, _, kind) =
            resolve_command(&paths, &args(&["ohos-app", "install", "brewui-desktop"]))
                .expect("explicit BrewUI self-deploy is allowlisted");
        assert_eq!(kind, JobKind::Write);
    }

    #[test]
    fn service_ownership_is_limited_to_user_home() {
        let root = make_temp_dir("brewui-host-test-").unwrap();
        let home = root.join("home");
        fs::create_dir_all(&home).unwrap();
        let unit = home.join("sh.brew.demo.service");
        fs::write(&unit, "[Unit]\n").unwrap();
        let uid = unsafe { getuid() };
        assert!(service_unit_controllable(
            &unit.to_string_lossy(),
            &home,
            uid
        ));
        assert!(!service_unit_controllable(
            "/etc/systemd/system/demo.service",
            &home,
            uid
        ));
        assert!(!service_unit_controllable(
            &home.join("missing.service").to_string_lossy(),
            &home,
            uid
        ));
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn service_and_ohos_operations_are_allowlisted() {
        let paths = HostPaths::for_tests();
        for action in ["start", "stop", "restart"] {
            let (exe, argv, kind) =
                resolve_command(&paths, &args(&["brew-services", action, "mihomo"])).unwrap();
            assert_eq!(exe, paths.brew_services);
            assert_eq!(argv, args(&[action, "mihomo"]));
            assert_eq!(kind, JobKind::Write);
        }
        assert!(resolve_command(&paths, &args(&["brew-services", "cleanup"])).is_ok());
        assert!(
            resolve_command(&paths, &args(&["brew-services", "stop", "brewui-desktop"])).is_err()
        );
        assert!(resolve_command(&paths, &args(&["brew-services", "start", "--all"])).is_err());

        for command in [
            &["ohos-app", "state"][..],
            &["ohos-app", "state", "--json"][..],
            &["ohos-app", "doctor"][..],
            &["ohos-app", "doctor", "--json"][..],
        ] {
            let (exe, argv, kind) = resolve_command(&paths, &args(command)).unwrap();
            assert_eq!(exe, paths.ohos_app);
            assert_eq!(argv, args(&command[1..]));
            assert_eq!(kind, JobKind::Read);
        }
        for target in ["demo-desktop", "social4hyq/core/demo-desktop"] {
            let (_, argv, kind) =
                resolve_command(&paths, &args(&["ohos-app", "state", target])).unwrap();
            assert_eq!(argv, args(&["state", target]));
            assert_eq!(kind, JobKind::Read);
            let (_, argv, kind) =
                resolve_command(&paths, &args(&["ohos-app", "doctor", target, "--json"])).unwrap();
            assert_eq!(argv, args(&["doctor", target, "--json"]));
            assert_eq!(kind, JobKind::Read);
        }
        let (exe, argv, kind) = resolve_command(
            &paths,
            &args(&[
                "ohos-app",
                "install",
                "social4hyq/core/demo-desktop",
                "--variant",
                "acl",
                "--start",
                "--json",
            ]),
        )
        .unwrap();
        assert_eq!(exe, paths.ohos_app);
        assert_eq!(
            argv,
            args(&[
                "install",
                "social4hyq/core/demo-desktop",
                "--variant",
                "acl",
                "--start",
                "--json"
            ])
        );
        assert_eq!(kind, JobKind::Write);
        for command in [
            &["ohos-app", "start", "demo-desktop", "--json"][..],
            &["ohos-app", "stop", "demo-desktop", "--json"][..],
            &["ohos-app", "uninstall", "demo-desktop"][..],
            &["ohos-app", "sync"][..],
            &["ohos-app", "sync", "demo-desktop", "--json"][..],
        ] {
            let (_, argv, kind) = resolve_command(&paths, &args(command)).unwrap();
            assert_eq!(argv, args(&command[1..]));
            assert_eq!(kind, JobKind::Write);
        }
        let (exe, argv, kind) =
            resolve_command(&paths, &args(&["ohos-app", "sync", "--dry-run", "--json"])).unwrap();
        assert_eq!(exe, paths.ohos_app);
        assert_eq!(argv, args(&["sync", "--dry-run", "--json"]));
        assert_eq!(kind, JobKind::Read);

        let (exe, argv, kind) =
            resolve_command(&paths, &args(&["ohos-hap", "auth", "status"])).unwrap();
        assert_eq!(exe, paths.ohos_hap);
        assert_eq!(argv, args(&["auth", "status"]));
        assert_eq!(kind, JobKind::Read);

        let (exe, argv, kind) =
            resolve_command(&paths, &args(&["ohos-hap", "auth", "login"])).unwrap();
        assert_eq!(exe, paths.ohos_hap);
        assert_eq!(argv, args(&["auth", "login"]));
        assert_eq!(kind, JobKind::Write);
    }

    #[test]
    fn unsafe_operations_are_rejected() {
        let paths = HostPaths::for_tests();
        for command in [
            &["ohos-app-not-a-command"][..],
            &["search", "wget"][..],
            &["bundle", "dump", "--file=../Brewfile", "--force"][..],
            &["bundle", "dump", "--file=/tmp/Brewfile", "--force"][..],
            &["bundle", "dump", "--file=Brewfile"][..],
            &["bundle", "dump", "--file=Brewfile", "--force", "--describe"][..],
            &["bundle", "install"][..],
            &["bundle", "install", "--file=../Brewfile"][..],
            &["bundle", "install", "--file=/tmp/Brewfile"][..],
            &["bundle", "install", "--file=Brewfile", "--force"][..],
            &["bundle", "install", "--no-upgrade", "--file=../Brewfile"][..],
            &["install", "--force", "foo"][..],
            &["install", "foo/bar"][..],
            &["link"][..],
            &["link", "--overwrite", "openssl@3"][..],
            &["unlink", "--force", "openssl@3"][..],
            &["link", "a/b/c/d"][..],
            &["ohos-app", "state", "demo-desktop", "--device", "tablet-1"][..],
            &["ohos-app", "state", "wget"][..],
            &["ohos-app", "doctor", "demo-desktop", "--device", "tablet-1"][..],
            &["ohos-app", "doctor", "wget"][..],
            &[
                "ohos-app",
                "install",
                "demo-desktop",
                "--device",
                "tablet-1",
            ][..],
            &["ohos-app", "install", "demo-desktop", "--variant", "../etc"][..],
            &["ohos-app", "install", "harbor-desktop"][..],
            &["ohos-app", "uninstall", "demo-desktop", "--purge"][..],
            &["ohos-app", "stop", "brewui-desktop"][..],
            &["ohos-app", "uninstall", "brewui-desktop"][..],
            &["ohos-app", "sync", "brewui-desktop"][..],
            &["ohos-hap", "auth", "logout"][..],
            &["ohos-hap", "profile", "remove", "demo-desktop"][..],
        ] {
            assert!(
                resolve_command(&paths, &args(command)).is_err(),
                "{command:?}"
            );
        }
    }

    #[test]
    fn brew_env_validation_and_json_roundtrip() {
        assert_eq!(
            clean_brew_env("# note\nHOMEBREW_NO_AUTO_UPDATE=1").unwrap(),
            "# note\nHOMEBREW_NO_AUTO_UPDATE=1\n"
        );
        assert!(clean_brew_env("PATH=/bin").is_err());
        assert!(clean_brew_env("export HOMEBREW_X=1").is_err());
        let parsed =
            JsonParser::parse("{\"arguments\":[\"install\",\"--formula\",\"wget\"],\"count\":2}")
                .unwrap();
        assert_eq!(
            parsed
                .get("arguments")
                .and_then(Json::as_array)
                .unwrap()
                .len(),
            3
        );
        let pretty = Json::Obj(vec![(
            "apps".into(),
            Json::Arr(vec![Json::Str("a\"b\\n".into())]),
        )]);
        assert!(JsonParser::parse(&pretty.to_compact()).is_ok());
    }

    #[test]
    fn brew_user_config_home_matches_homebrew_precedence() {
        let home = Path::new("/home/test");
        assert_eq!(
            brew_user_config_home_from(home, Some("/xdg"), Some("/homebrew-xdg")).join("brew.env"),
            PathBuf::from("/xdg/homebrew/brew.env")
        );
        assert_eq!(
            brew_user_config_home_from(home, Some(""), Some("/homebrew-xdg")).join("brew.env"),
            PathBuf::from("/homebrew-xdg/homebrew/brew.env")
        );
        assert_eq!(
            brew_user_config_home_from(home, None, Some("")).join("brew.env"),
            PathBuf::from("/home/test/.homebrew/brew.env")
        );
    }

    #[test]
    fn brew_jobs_keep_app_xdg_home_without_trust_overrides_or_injection() {
        let paths = HostPaths::for_tests();
        let brew_command = configured_command(
            &paths,
            &paths.brew,
            &args(&["upgrade", "--formula", "wget"]),
            false,
        );
        assert_eq!(
            lookup_env(&brew_command, "XDG_CONFIG_HOME"),
            env::var("XDG_CONFIG_HOME").ok()
        );
        assert!(lookup_env(&brew_command, "HOMEBREW_XDG_CONFIG_HOME").is_none());
        assert!(lookup_env(&brew_command, "HOMEBREW_USER_CONFIG_HOME").is_none());
        assert!(lookup_env(&brew_command, "HOMEBREW_NO_REQUIRE_TAP_TRUST").is_none());

        let app_command =
            configured_command(&paths, &paths.ohos_app, &args(&["state", "--json"]), false);
        assert_eq!(
            lookup_env(&app_command, "HOMEBREW_XDG_CONFIG_HOME"),
            env::var("HOMEBREW_XDG_CONFIG_HOME").ok()
        );
    }

    fn lookup_env(command: &Command, key: &str) -> Option<String> {
        command
            .get_envs()
            .find(|(name, _)| name.to_string_lossy() == key)
            .and_then(|(_, value)| value.map(|v| v.to_string_lossy().to_string()))
    }

    #[test]
    fn desktop_apps_are_scanned_without_hdc() {
        let root = make_temp_dir("brewui-desktop-apps-test-").unwrap();
        let home = root.join("home");
        let prefix = root.join("prefix");
        let app_dir = prefix.join("opt/demo-desktop/share/demo-desktop/ohos");
        fs::create_dir_all(&app_dir).unwrap();
        fs::write(
            app_dir.join("app.json"),
            r#"{"schema_version":1,"id":"social4hyq/core/demo-desktop","artifact":{"bundle_id":"com.example.demo","version_name":"1.2.3","version_code":10203},"variants":{"default":"acl","definitions":{}}}"#,
        )
        .unwrap();
        let harbor_dir = prefix.join("opt/harbor-desktop/share/harbor-desktop/ohos");
        fs::create_dir_all(&harbor_dir).unwrap();
        fs::write(
            harbor_dir.join("app.json"),
            r#"{"schema_version":1,"id":"social4hyq/core/harbor-desktop","artifact":{"bundle_id":"com.example.harbor","version_name":"0.1.0","version_code":1000},"variants":{"default":"acl","definitions":{}}}"#,
        )
        .unwrap();
        let formula_root = prefix.join("Homebrew/Library/Taps/social4hyq/homebrew-core/Formula");
        fs::create_dir_all(formula_root.join("d")).unwrap();
        fs::create_dir_all(formula_root.join("a")).unwrap();
        fs::create_dir_all(formula_root.join("o")).unwrap();
        fs::create_dir_all(formula_root.join("w")).unwrap();
        fs::write(
            formula_root.join("d/demo-desktop.rb"),
            "(pkgshare/\"ohos/app.json\").write descriptor",
        )
        .unwrap();
        fs::write(
            formula_root.join("a/available-desktop.rb"),
            "(pkgshare / \"ohos/app.json\").write descriptor",
        )
        .unwrap();
        fs::write(
            formula_root.join("a/avalonia-openharmony.rb"),
            "(pkgshare/\"ohos/app.json\").write descriptor",
        )
        .unwrap();
        fs::write(
            formula_root.join("o/ohos-app.rb"),
            "ohos-app install demo-desktop",
        )
        .unwrap();
        fs::write(formula_root.join("w/wget.rb"), "desc \"Downloader\"").unwrap();
        let paths = HostPaths {
            home,
            prefix,
            brew: PathBuf::from("/unused"),
            ohos_app: PathBuf::from("/unused"),
            ohos_hap: PathBuf::from("/unused"),
            brew_services: PathBuf::from("/unused"),
        };
        let reply = desktop_apps_reply(&paths);
        let nonstandard_dir = paths
            .prefix
            .join("opt/avalonia-openharmony/share/avalonia-openharmony/ohos");
        fs::create_dir_all(&nonstandard_dir).unwrap();
        fs::write(nonstandard_dir.join("app.json"), "{}").unwrap();
        assert!(valid_desktop_lifecycle_id(&paths, "avalonia-openharmony"));
        assert!(!valid_desktop_lifecycle_id(&paths, "wget"));
        let parsed = JsonParser::parse(&reply).unwrap();
        assert_eq!(
            parsed.get("pending").and_then(|v| match v {
                Json::Num(number) => Some(number.as_str()),
                _ => None,
            }),
            Some("0")
        );
        let apps = parsed.get("apps").and_then(Json::as_array).unwrap();
        assert_eq!(apps.len(), 2);
        let demo = apps
            .iter()
            .find(|app| {
                app.get("id").and_then(Json::as_str) == Some("social4hyq/core/demo-desktop")
            })
            .unwrap();
        let harbor = apps
            .iter()
            .find(|app| {
                app.get("id").and_then(Json::as_str) == Some("social4hyq/core/harbor-desktop")
            })
            .unwrap();
        assert_eq!(demo.get("state").and_then(Json::as_str), Some("unknown"));
        assert_eq!(demo.get("can_install"), Some(&Json::Bool(true)));
        assert_eq!(harbor.get("can_install"), Some(&Json::Bool(false)));
        assert_eq!(
            demo.get("delivered")
                .and_then(|v| v.get("version_name"))
                .and_then(Json::as_str),
            Some("1.2.3")
        );
        let formula_ids: Vec<&str> = parsed
            .get("formula_ids")
            .and_then(Json::as_array)
            .unwrap()
            .iter()
            .filter_map(Json::as_str)
            .collect();
        assert_eq!(
            formula_ids,
            vec![
                "social4hyq/core/available-desktop",
                "social4hyq/core/avalonia-openharmony",
                "social4hyq/core/demo-desktop",
                "social4hyq/core/harbor-desktop",
            ]
        );
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn embedded_token_is_validated() {
        assert!(
            validate_token("e488dfdffd52940a4cd6b5a2d5f4c4b6be7b5d18f3df12a29e96f5b8b8d0d0f9")
                .is_ok()
        );
        assert!(validate_token("short").is_err());
        assert!(validate_token("z".repeat(64).as_str()).is_err());
    }

    #[test]
    fn console_export_is_sanitized_and_written() {
        let root = make_temp_dir("brewui-console-export-test-").unwrap();
        let first = write_console_export(&root, "../升级 opencode/desktop", "first\n").unwrap();
        let second = write_console_export(&root, "../升级 opencode/desktop", "second\n").unwrap();
        assert_eq!(
            console_export_stem("../升级 opencode/desktop"),
            "opencode-desktop"
        );
        let explicit = root.join("Notes/export.log");
        assert_eq!(
            export_target_path(&root, explicit.to_str().unwrap()).unwrap(),
            explicit
        );
        assert!(export_target_path(&root, "/tmp/export.log").is_err());
        assert!(export_target_path(&root, root.join("../escape.log").to_str().unwrap()).is_err());
        assert_eq!(first.parent().unwrap(), root.join("Downloads/BrewUI"));
        assert_ne!(first, second);
        assert_eq!(fs::read_to_string(first).unwrap(), "first\n");
        assert_eq!(fs::read_to_string(second).unwrap(), "second\n");
        let _ = fs::remove_dir_all(&root);
    }

    #[test]
    fn system_proxy_json_maps_to_proxy_environment() {
        let value = JsonParser::parse(
            r#"{"host":"proxy.corp.example","port":8080,"username":"u@corp","password":"p:s","exclusionList":["*.internal","localhost"]}"#,
        )
        .unwrap();
        let env = proxy_environment_from_json(&value);
        let lookup = |key: &str| env.iter().find(|(k, _)| k == key).map(|(_, v)| v.as_str());
        assert_eq!(
            lookup("HTTPS_PROXY"),
            Some("http://u%40corp:p%3As@proxy.corp.example:8080")
        );
        assert_eq!(
            lookup("NO_PROXY"),
            Some("localhost,127.0.0.1,::1,*.internal")
        );
        let direct = JsonParser::parse(r#"{"host":"","port":0}"#).unwrap();
        assert!(proxy_environment_from_json(&direct).is_empty());
        let wildcard =
            JsonParser::parse(r#"{"host":"proxy","port":8080,"exclusionList":["*"]}"#).unwrap();
        assert!(proxy_environment_from_json(&wildcard).is_empty());
    }

    #[test]
    fn proxy_config_carries_ca_bundle_environment() {
        let value = JsonParser::parse(
            r#"{"host":"proxy.corp.example","port":8080,"ca_cert_file":"/tmp/brewui-test-ca.pem"}"#,
        )
        .unwrap();
        assert_eq!(
            ca_cert_file_from_json(&value).as_deref(),
            Some("/tmp/brewui-test-ca.pem")
        );
        assert!(ca_environment(Some("/tmp/brewui-nonexistent-ca.pem")).is_empty());
        let path = env::temp_dir().join(format!("brewui-host-ca-{}.pem", std::process::id()));
        fs::write(
            &path,
            "-----BEGIN CERTIFICATE-----\nTEST\n-----END CERTIFICATE-----\n",
        )
        .unwrap();
        let env = ca_environment(Some(path.to_str().unwrap()));
        let lookup = |key: &str| env.iter().find(|(k, _)| k == key).map(|(_, v)| v.as_str());
        assert_eq!(lookup("CURL_CA_BUNDLE"), path.to_str());
        assert_eq!(lookup("SSL_CERT_FILE"), path.to_str());
        assert_eq!(lookup("SSL_CERT_DIR"), Some(SYSTEM_CA_PATH));
        assert_eq!(lookup("GIT_SSL_CAINFO"), path.to_str());
        let _ = fs::remove_file(&path);
    }

    #[test]
    fn brew_environment_keeps_prefix_and_path() {
        let paths = HostPaths::for_tests();
        let env = brew_environment(&paths, false);
        let lookup = |key: &str| env.iter().find(|(k, _)| k == key).map(|(_, v)| v.clone());
        assert_eq!(
            lookup("HOMEBREW_PREFIX").as_deref(),
            Some("/opt/harmonybrew")
        );
        assert!(lookup("PATH").unwrap().starts_with("/opt/harmonybrew/bin"));
        assert_eq!(lookup("HOME").as_deref(), Some("/home/test"));
    }
}
