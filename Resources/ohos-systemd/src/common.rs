use libc::c_char;
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::env;
use std::fs::{self, OpenOptions};
use std::io::{Read, Write};
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::os::unix::io::FromRawFd;
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub const HAP_BUNDLE: &str = "com.social4hyq.harbor";
pub const REAL_HOME: &str = "/storage/Users/currentUser";

#[derive(Clone, Debug)]
pub struct Paths {
    pub home: PathBuf,
    pub prefix: PathBuf,
    pub config_home: PathBuf,
    pub environment_d: PathBuf,
    pub user_units: PathBuf,
    pub wants_dir: PathBuf,
    pub daemonbox_units: PathBuf,
    pub brew_exec_d: PathBuf,
    pub brew_opt: PathBuf,
    pub state_dir: PathBuf,
    pub log_dir: PathBuf,
    pub runtime_dir: PathBuf,
    pub sock_addr: String,
    pub daemon_pid: PathBuf,
    pub daemon_owner: PathBuf,
    pub daemon_log: PathBuf,
}

#[derive(Clone, Debug)]
pub struct UnitSpec {
    pub name: String,
    pub source: String,
    pub override_path: Option<String>,
    pub template: bool,
    pub kind: String,
    pub on_active_sec: Option<f64>,
    pub on_boot_sec: Option<f64>,
    pub on_unit_active_sec: Option<f64>,
    pub timer_unit: Option<String>,
    pub description: String,
    pub after: Vec<String>,
    pub requires: Vec<String>,
    pub service_type: String,
    pub exec_start_pre: Vec<Vec<String>>,
    pub exec_start: Vec<String>,
    pub exec_start_post: Vec<Vec<String>>,
    pub exec_reload: Vec<String>,
    pub exec_stop: Vec<String>,
    pub pid_file: Option<String>,
    pub remain_after_exit: bool,
    pub working_directory: Option<String>,
    pub environment: BTreeMap<String, String>,
    pub restart: String,
    pub restart_sec: f64,
    pub timeout_stop_sec: f64,
    pub start_limit_interval_sec: f64,
    pub start_limit_burst: u32,
    pub nice: Option<i32>,
    pub standard_input: Option<String>,
    pub standard_output: Option<String>,
    pub standard_error: Option<String>,
    pub wanted_by: Vec<String>,
}

impl UnitSpec {
    fn new(path: &Path, unit_name: String) -> Self {
        let name = normalize_unit_name(&unit_name);
        Self {
            description: name.clone(),
            name,
            source: path.to_string_lossy().to_string(),
            override_path: None,
            template: false,
            kind: "service".to_string(),
            on_active_sec: None,
            on_boot_sec: None,
            on_unit_active_sec: None,
            timer_unit: None,
            after: Vec::new(),
            requires: Vec::new(),
            service_type: "simple".to_string(),
            exec_start_pre: Vec::new(),
            exec_start: Vec::new(),
            exec_start_post: Vec::new(),
            exec_reload: Vec::new(),
            exec_stop: Vec::new(),
            pid_file: None,
            remain_after_exit: false,
            working_directory: None,
            environment: BTreeMap::new(),
            restart: "no".to_string(),
            restart_sec: 1.0,
            timeout_stop_sec: 5.0,
            start_limit_interval_sec: 60.0,
            start_limit_burst: 5,
            nice: None,
            standard_input: None,
            standard_output: None,
            standard_error: None,
            wanted_by: Vec::new(),
        }
    }
}

fn env_home() -> PathBuf {
    match env::var("HOME") {
        Ok(value) if !value.is_empty() => PathBuf::from(value),
        _ => PathBuf::from(REAL_HOME),
    }
}

fn env_path(key: &str, default: PathBuf) -> PathBuf {
    match env::var(key) {
        Ok(value) if !value.is_empty() => expanduser(&value),
        _ => expanduser(&default.to_string_lossy()),
    }
}

pub fn expanduser(raw: &str) -> PathBuf {
    if raw == "~" {
        return env_home();
    }
    if let Some(rest) = raw.strip_prefix("~/") {
        return env_home().join(rest);
    }
    PathBuf::from(raw)
}

pub fn get_paths() -> Paths {
    let home = env_home();
    let prefix = match env::var("HOMEBREW_PREFIX") {
        Ok(value) if !value.is_empty() => PathBuf::from(value),
        _ => {
            if Path::new("/opt/harmonybrew/opt").is_dir() {
                PathBuf::from("/opt/harmonybrew")
            } else {
                home.join(".harmonybrew")
            }
        }
    };
    let config_home = env_path("XDG_CONFIG_HOME", home.join(".config"));
    let state_home = env_path("XDG_STATE_HOME", home.join(".local").join("state"));
    let runtime_base = env_path("XDG_RUNTIME_DIR", state_home.clone());
    let user_units = config_home.join("systemd").join("user");
    let state_dir = state_home.join("ohos-systemd");
    let runtime_dir = runtime_base.join("ohos-systemd");
    let mut hasher = Sha256::new();
    hasher.update(state_dir.to_string_lossy().as_bytes());
    let digest = format!("{:x}", hasher.finalize());
    let sock_addr = format!("\0ohos-systemd-{}", &digest[..16]);
    Paths {
        prefix: prefix.clone(),
        brew_opt: prefix.join("opt"),
        environment_d: config_home.join("environment.d"),
        wants_dir: user_units.join("default.target.wants"),
        user_units,
        daemonbox_units: config_home.join("daemonbox").join("units"),
        brew_exec_d: config_home.join("brew-services").join("exec.d"),
        home,
        config_home,
        state_dir: state_dir.clone(),
        log_dir: state_dir.join("log"),
        runtime_dir: runtime_dir.clone(),
        sock_addr,
        daemon_pid: runtime_dir.join("systemd-userd.pid"),
        daemon_owner: runtime_dir.join("systemd-userd.owner"),
        daemon_log: state_dir.join("systemd-userd.log"),
    }
}

pub fn normalize_unit_name(name: &str) -> String {
    let trimmed = name.trim();
    if trimmed.is_empty() {
        return String::new();
    }
    if trimmed.contains('.') {
        trimmed.to_string()
    } else {
        format!("{trimmed}.service")
    }
}

pub fn is_valid_env_name(name: &str) -> bool {
    let mut chars = name.chars();
    match chars.next() {
        Some(first) if first.is_ascii_alphabetic() || first == '_' => {}
        _ => return false,
    }
    chars.all(|ch| ch.is_ascii_alphanumeric() || ch == '_')
}

fn parse_env_value(raw: &str) -> String {
    let val = raw.trim();
    if val.len() >= 2 {
        let bytes = val.as_bytes();
        let first = bytes[0] as char;
        let last = bytes[val.len() - 1] as char;
        if first == last && (first == '"' || first == '\'') {
            let inner = &val[1..val.len() - 1];
            if first == '\'' {
                return inner.to_string();
            }
            let mut out = String::new();
            let chars: Vec<char> = inner.chars().collect();
            let mut i = 0;
            while i < chars.len() {
                let ch = chars[i];
                if ch == '\\' && i + 1 < chars.len() {
                    let next = chars[i + 1];
                    let escaped = match next {
                        'n' => Some('\n'),
                        'r' => Some('\r'),
                        't' => Some('\t'),
                        '\\' => Some('\\'),
                        '"' => Some('"'),
                        _ => None,
                    };
                    if let Some(value) = escaped {
                        out.push(value);
                        i += 2;
                        continue;
                    }
                }
                out.push(ch);
                i += 1;
            }
            return out;
        }
    }
    val.to_string()
}

pub fn parse_env_text(text: &str, target: &mut BTreeMap<String, String>) {
    for raw_line in text.lines() {
        let mut line = raw_line.trim();
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') {
            continue;
        }
        if let Some(rest) = line.strip_prefix("export ") {
            line = rest.trim_start();
        }
        let Some((key, val)) = line.split_once('=') else {
            continue;
        };
        let key = key.trim();
        if !is_valid_env_name(key) {
            continue;
        }
        target.insert(key.to_string(), parse_env_value(val));
    }
}

pub fn read_env_file(path: &Path) -> BTreeMap<String, String> {
    let mut env = BTreeMap::new();
    match fs::read(path) {
        Ok(bytes) => {
            let text = String::from_utf8_lossy(&bytes);
            parse_env_text(&text, &mut env);
        }
        Err(_) => {}
    }
    env
}

fn format_env_value(value: &str) -> String {
    let needs_quote = value != value.trim()
        || value
            .chars()
            .any(|ch| ch.is_whitespace() || matches!(ch, '"' | '\'' | '\\' | '#' | ';'));
    if !needs_quote {
        return value.to_string();
    }
    let escaped = value
        .replace('\\', "\\\\")
        .replace('"', "\\\"")
        .replace('\n', "\\n")
        .replace('\r', "\\r")
        .replace('\t', "\\t");
    format!("\"{escaped}\"")
}

pub fn write_env_file(
    path: &Path,
    env: &BTreeMap<String, String>,
    header: Option<&str>,
    mode: u32,
) -> std::io::Result<()> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent)?;
    }
    let mut lines = Vec::new();
    if let Some(text) = header {
        lines.push(format!("# {text}"));
    }
    for (key, value) in env {
        if !is_valid_env_name(key) {
            continue;
        }
        lines.push(format!("{key}={}", format_env_value(value)));
    }
    let text = format!("{}\n", lines.join("\n"));
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let temp = path.with_file_name(format!(".env-{}-{now}", std::process::id()));
    let mut file = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(mode)
        .open(&temp)?;
    let result = (|| -> std::io::Result<()> {
        file.write_all(text.as_bytes())?;
        file.sync_all().ok();
        fs::set_permissions(&temp, fs::Permissions::from_mode(mode))?;
        fs::rename(&temp, path)?;
        Ok(())
    })();
    if result.is_err() {
        let _ = fs::remove_file(&temp);
    }
    result
}

pub fn load_env_file(path_str: &str, target: &mut BTreeMap<String, String>) {
    let raw = path_str.strip_prefix('-').unwrap_or(path_str);
    let path = expanduser(raw);
    if path.is_file() {
        target.extend(read_env_file(&path));
    }
}

pub fn environment_d_dirs(paths: &Paths) -> Vec<PathBuf> {
    vec![
        PathBuf::from("/usr/lib/environment.d"),
        PathBuf::from("/run/environment.d"),
        PathBuf::from("/etc/environment.d"),
        paths.environment_d.clone(),
    ]
}

pub fn load_environment_d(paths: &Paths) -> BTreeMap<String, String> {
    let mut env = BTreeMap::new();
    for directory in environment_d_dirs(paths) {
        let Ok(entries) = fs::read_dir(&directory) else {
            continue;
        };
        let mut files: Vec<PathBuf> = entries
            .filter_map(|entry| entry.ok().map(|item| item.path()))
            .filter(|path| {
                path.is_file()
                    && path
                        .file_name()
                        .and_then(|name| name.to_str())
                        .map(|name| name.ends_with(".conf"))
                        .unwrap_or(false)
            })
            .collect();
        files.sort();
        for path in files {
            env.extend(read_env_file(&path));
        }
    }
    env
}

pub fn shlex_split(input: &str) -> Vec<String> {
    let mut tokens = Vec::new();
    let mut current = String::new();
    let mut has_token = false;
    let mut in_single = false;
    let mut in_double = false;
    let mut escaped = false;
    for ch in input.chars() {
        if escaped {
            current.push(ch);
            escaped = false;
            has_token = true;
            continue;
        }
        if in_single {
            if ch == '\'' {
                in_single = false;
            } else {
                current.push(ch);
            }
            has_token = true;
            continue;
        }
        if in_double {
            if ch == '"' {
                in_double = false;
            } else if ch == '\\' {
                escaped = true;
            } else {
                current.push(ch);
            }
            has_token = true;
            continue;
        }
        match ch {
            '\\' => {
                escaped = true;
                has_token = true;
            }
            '\'' => {
                in_single = true;
                has_token = true;
            }
            '"' => {
                in_double = true;
                has_token = true;
            }
            c if c.is_whitespace() => {
                if has_token {
                    tokens.push(std::mem::take(&mut current));
                    has_token = false;
                }
            }
            other => {
                current.push(other);
                has_token = true;
            }
        }
    }
    if escaped {
        current.push('\\');
    }
    if has_token {
        tokens.push(current);
    }
    tokens
}

fn parse_env_assignments(raw: &str, target: &mut BTreeMap<String, String>) {
    for token in shlex_split(raw) {
        if let Some((key, val)) = token.split_once('=') {
            target.insert(key.to_string(), val.to_string());
        }
    }
}

pub fn parse_time_span(raw: &str) -> Option<f64> {
    let text = raw.trim().to_lowercase();
    if text.is_empty() {
        return None;
    }
    let mut total = 0.0f64;
    let mut matched = false;
    let mut number = String::new();
    let chars: Vec<char> = text.chars().collect();
    let mut i = 0;
    while i < chars.len() {
        let ch = chars[i];
        if ch.is_ascii_digit() || ch == '.' {
            number.push(ch);
            i += 1;
            continue;
        }
        if ch.is_whitespace() {
            i += 1;
            continue;
        }
        let mut unit = String::new();
        while i < chars.len() && chars[i].is_ascii_alphabetic() {
            unit.push(chars[i]);
            i += 1;
        }
        if number.is_empty() || unit.is_empty() {
            return None;
        }
        let value: f64 = number.parse().ok()?;
        number.clear();
        let factor = match unit.as_str() {
            "ms" | "msec" | "millisecond" | "milliseconds" => 0.001,
            "s" | "sec" | "second" | "seconds" => 1.0,
            "m" | "min" | "minute" | "minutes" => 60.0,
            "h" | "hr" | "hour" | "hours" => 3600.0,
            "d" | "day" | "days" => 86400.0,
            "w" | "week" | "weeks" => 604800.0,
            _ => return None,
        };
        total += value * factor;
        matched = true;
    }
    if !number.is_empty() {
        let value: f64 = number.parse().ok()?;
        total += value;
        matched = true;
    }
    if matched {
        Some(total.max(0.0))
    } else {
        None
    }
}

pub fn template_instance_parts(instance_name: &str) -> Option<(String, String)> {
    let (prefix, rest) = instance_name.split_once('@')?;
    if prefix.is_empty() || rest.starts_with('.') {
        return None;
    }
    let (instance, suffix) = rest.rsplit_once('.')?;
    if instance.is_empty() || suffix.is_empty() {
        return None;
    }
    Some((format!("{prefix}@.{suffix}"), instance.to_string()))
}

fn apply_unit_tokens(text: &str, instance: Option<&str>, full_name: &str) -> String {
    let short_name = full_name.strip_suffix(".service").unwrap_or(full_name);
    let home = env_home().to_string_lossy().to_string();
    let user = env::var("USER").unwrap_or_else(|_| "currentUser".to_string());
    let runtime = env::var("OHOS_SYSTEMD_CHILD_RUNTIME_DIR")
        .ok()
        .filter(|v| !v.is_empty())
        .or_else(|| env::var("XDG_RUNTIME_DIR").ok().filter(|v| !v.is_empty()))
        .unwrap_or_else(|| format!("{home}/.local/state"));
    let mut out = text
        .replace("%N", short_name)
        .replace("%n", full_name)
        .replace("%h", &home)
        .replace("%u", &user)
        .replace("%t", &runtime);
    if let Some(inst) = instance {
        out = out.replace("%I", inst).replace("%i", inst);
    }
    out
}

fn parse_bool_flag(raw: &str) -> Option<bool> {
    match raw.trim().to_lowercase().as_str() {
        "1" | "yes" | "true" | "on" => Some(true),
        "0" | "no" | "false" | "off" => Some(false),
        _ => None,
    }
}

pub fn apply_unit_text(unit: &mut UnitSpec, text: &str, instance: Option<&str>) {
    let mut section = String::new();
    for raw_line in text.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') {
            continue;
        }
        if line.starts_with('[') && line.ends_with(']') {
            section = line[1..line.len() - 1].trim().to_lowercase();
            continue;
        }
        let Some((key, val)) = line.split_once('=') else {
            continue;
        };
        let key = key.trim();
        let raw_val = val.trim();
        let substituted = apply_unit_tokens(raw_val, instance, &unit.name);
        let val = substituted.as_str();
        match section.as_str() {
            "unit" => match key {
                "Description" => unit.description = val.to_string(),
                "After" => {
                    if val.is_empty() {
                        unit.after.clear();
                    } else {
                        unit.after
                            .extend(val.split_whitespace().map(normalize_unit_name));
                    }
                }
                "Requires" => {
                    if val.is_empty() {
                        unit.requires.clear();
                    } else {
                        unit.requires
                            .extend(val.split_whitespace().map(normalize_unit_name));
                    }
                }
                "StartLimitIntervalSec" | "StartLimitInterval" => {
                    if let Some(seconds) = parse_time_span(val) {
                        unit.start_limit_interval_sec = seconds;
                    }
                }
                "StartLimitBurst" => {
                    if let Ok(burst) = val.parse::<u32>() {
                        unit.start_limit_burst = burst;
                    }
                }
                _ => {}
            },
            "service" => match key {
                "Type" => unit.service_type = val.to_lowercase(),
                "ExecStartPre" => {
                    if val.is_empty() {
                        unit.exec_start_pre.clear();
                    } else {
                        let cmd = shlex_split(val);
                        if !cmd.is_empty() {
                            unit.exec_start_pre.push(cmd);
                        }
                    }
                }
                "ExecStart" => {
                    if val.is_empty() {
                        unit.exec_start.clear();
                    } else {
                        unit.exec_start = shlex_split(val);
                    }
                }
                "ExecStartPost" => {
                    if val.is_empty() {
                        unit.exec_start_post.clear();
                    } else {
                        let cmd = shlex_split(val);
                        if !cmd.is_empty() {
                            unit.exec_start_post.push(cmd);
                        }
                    }
                }
                "ExecReload" => {
                    if val.is_empty() {
                        unit.exec_reload.clear();
                    } else {
                        unit.exec_reload = shlex_split(val);
                    }
                }
                "ExecStop" => {
                    if val.is_empty() {
                        unit.exec_stop.clear();
                    } else {
                        unit.exec_stop = shlex_split(val);
                    }
                }
                "PIDFile" => {
                    unit.pid_file = if val.is_empty() {
                        None
                    } else {
                        Some(expanduser(val).to_string_lossy().to_string())
                    };
                }
                "RemainAfterExit" => {
                    if let Some(flag) = parse_bool_flag(val) {
                        unit.remain_after_exit = flag;
                    }
                }
                "WorkingDirectory" => {
                    unit.working_directory = if val.is_empty() {
                        None
                    } else {
                        Some(expanduser(val).to_string_lossy().to_string())
                    };
                }
                "Environment" => {
                    if val.is_empty() {
                        unit.environment.clear();
                    } else {
                        parse_env_assignments(val, &mut unit.environment);
                    }
                }
                "EnvironmentFile" => load_env_file(val, &mut unit.environment),
                "Restart" => unit.restart = val.to_lowercase(),
                "RestartSec" => {
                    if let Some(seconds) = parse_time_span(val) {
                        unit.restart_sec = seconds.max(0.1);
                    }
                }
                "TimeoutStopSec" => {
                    if let Some(seconds) = parse_time_span(val) {
                        unit.timeout_stop_sec = seconds.max(0.5);
                    }
                }
                "Nice" => {
                    if let Ok(level) = val.parse::<i32>() {
                        unit.nice = Some(level.clamp(-20, 19));
                    }
                }
                "StandardInput" => {
                    unit.standard_input = if val.is_empty() {
                        None
                    } else {
                        Some(val.to_string())
                    };
                }
                "StandardOutput" => {
                    unit.standard_output = if val.is_empty() {
                        None
                    } else {
                        Some(val.to_string())
                    };
                }
                "StandardError" => {
                    unit.standard_error = if val.is_empty() {
                        None
                    } else {
                        Some(val.to_string())
                    };
                }
                "StartLimitIntervalSec" | "StartLimitInterval" => {
                    if let Some(seconds) = parse_time_span(val) {
                        unit.start_limit_interval_sec = seconds;
                    }
                }
                "StartLimitBurst" => {
                    if let Ok(burst) = val.parse::<u32>() {
                        unit.start_limit_burst = burst;
                    }
                }
                _ => {}
            },
            "timer" => match key {
                "OnActiveSec" => unit.on_active_sec = parse_time_span(val),
                "OnBootSec" => unit.on_boot_sec = parse_time_span(val),
                "OnUnitActiveSec" => unit.on_unit_active_sec = parse_time_span(val),
                "Unit" => unit.timer_unit = Some(normalize_unit_name(val)),
                _ => {}
            },
            "install" => {
                if key == "WantedBy" {
                    unit.wanted_by
                        .extend(val.split_whitespace().map(|item| item.to_string()));
                }
            }
            _ => {}
        }
    }
}

pub fn apply_dropins(unit: &mut UnitSpec, paths: &Paths, instance: Option<&str>) {
    let dropin_dir = paths.user_units.join(format!("{}.d", unit.name));
    if !dropin_dir.is_dir() {
        return;
    }
    for conf_path in sorted_paths(&dropin_dir) {
        let is_conf = conf_path
            .file_name()
            .and_then(|name| name.to_str())
            .map(|name| name.ends_with(".conf"))
            .unwrap_or(false);
        if !is_conf || !conf_path.is_file() {
            continue;
        }
        if let Ok(bytes) = fs::read(&conf_path) {
            let text = String::from_utf8_lossy(&bytes);
            apply_unit_text(unit, &text, instance);
            unit.override_path = Some(conf_path.to_string_lossy().to_string());
        }
    }
}

pub fn parse_service_file(path: &Path, unit_name: Option<String>) -> UnitSpec {
    parse_service_file_with_instance(path, unit_name, None)
}

pub fn parse_service_file_with_instance(
    path: &Path,
    unit_name: Option<String>,
    instance: Option<&str>,
) -> UnitSpec {
    let default_name = unit_name.unwrap_or_else(|| {
        path.file_name()
            .and_then(|name| name.to_str())
            .unwrap_or("")
            .to_string()
    });
    let mut unit = UnitSpec::new(path, default_name);
    let text = match fs::read(path) {
        Ok(bytes) => String::from_utf8_lossy(&bytes).to_string(),
        Err(_) => return unit,
    };
    apply_unit_text(&mut unit, &text, instance);
    let filename = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("");
    if filename.ends_with(".timer") {
        unit.kind = "timer".to_string();
        if unit.timer_unit.is_none() {
            let stem = unit.name.strip_suffix(".timer").unwrap_or(&unit.name);
            unit.timer_unit = Some(format!("{stem}.service"));
        }
    }
    if instance.is_none() {
        unit.template = filename.contains("@.");
    }
    unit
}

fn parse_exec_json(path: &Path) -> Option<UnitSpec> {
    let text = fs::read_to_string(path).ok()?;
    let data: Value = serde_json::from_str(&text).ok()?;
    let stem = path
        .file_stem()
        .and_then(|name| name.to_str())
        .unwrap_or("");
    let raw_name = data
        .get("name")
        .and_then(|value| value.as_str())
        .unwrap_or(stem);
    let name = normalize_unit_name(raw_name);
    let mut exec_start = Vec::new();
    if let Some(bin) = data.get("bin").and_then(|value| value.as_str()) {
        exec_start.push(bin.to_string());
        if let Some(args) = data.get("args").and_then(|value| value.as_array()) {
            for arg in args {
                if let Some(text) = arg.as_str() {
                    exec_start.push(text.to_string());
                } else if !arg.is_null() {
                    exec_start.push(arg.to_string());
                }
            }
        }
    }
    let mut environment = BTreeMap::new();
    if let Some(obj) = data.get("env").and_then(|value| value.as_object()) {
        for (key, value) in obj {
            environment.insert(
                key.to_string(),
                value
                    .as_str()
                    .map(|text| text.to_string())
                    .unwrap_or_else(|| value.to_string()),
            );
        }
    }
    let description = data
        .get("description")
        .and_then(|value| value.as_str())
        .unwrap_or(&name)
        .to_string();
    let keep_alive = data
        .get("keep_alive")
        .and_then(|value| value.as_bool())
        .unwrap_or(false);
    let log_spec = data
        .get("log")
        .and_then(|value| value.as_str())
        .map(|text| format!("append:{text}"));
    let mut unit = UnitSpec::new(path, name);
    unit.description = description;
    unit.exec_start = exec_start;
    unit.working_directory = data
        .get("working_dir")
        .and_then(|value| value.as_str())
        .map(|text| text.to_string());
    unit.environment = environment;
    unit.restart = if keep_alive { "always" } else { "no" }.to_string();
    unit.standard_output = log_spec.clone();
    unit.standard_error = log_spec;
    unit.wanted_by = vec!["default.target".to_string()];
    Some(unit)
}

fn brew_service_unit_name(path: &Path) -> String {
    let filename = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("");
    let stem = filename.strip_suffix(".service").unwrap_or(filename);
    let stem = stem.strip_prefix("sh.brew.").unwrap_or(stem);
    let stem = stem.strip_prefix("homebrew.").unwrap_or(stem);
    normalize_unit_name(stem)
}

fn sorted_paths(directory: &Path) -> Vec<PathBuf> {
    let Ok(entries) = fs::read_dir(directory) else {
        return Vec::new();
    };
    let mut paths: Vec<PathBuf> = entries
        .filter_map(|entry| entry.ok().map(|item| item.path()))
        .collect();
    paths.sort();
    paths
}

pub fn discover_units_with_paths(paths: &Paths) -> BTreeMap<String, UnitSpec> {
    let mut units = BTreeMap::new();

    for path in sorted_paths(&paths.brew_exec_d) {
        let is_json = path
            .file_name()
            .and_then(|name| name.to_str())
            .map(|name| name.ends_with(".json"))
            .unwrap_or(false);
        if is_json && path.is_file() {
            if let Some(unit) = parse_exec_json(&path) {
                if !unit.exec_start.is_empty() {
                    units.insert(unit.name.clone(), unit);
                }
            }
        }
    }

    for path in sorted_paths(&paths.daemonbox_units) {
        let is_unit = path
            .file_name()
            .and_then(|name| name.to_str())
            .map(|name| name.ends_with(".service") || name.ends_with(".timer"))
            .unwrap_or(false);
        if is_unit && path.is_file() {
            let unit = parse_service_file(&path, None);
            if !unit.exec_start.is_empty() || unit.kind == "timer" {
                units.insert(unit.name.clone(), unit);
            }
        }
    }

    for opt_dir in sorted_paths(&paths.brew_opt) {
        if !opt_dir.is_dir() {
            continue;
        }
        for path in sorted_paths(&opt_dir) {
            let Some(filename) = path.file_name().and_then(|name| name.to_str()) else {
                continue;
            };
            let matches = filename.ends_with(".service")
                && (filename.starts_with("sh.brew.") || filename.starts_with("homebrew."));
            if matches && path.is_file() {
                let unit = parse_service_file(&path, Some(brew_service_unit_name(&path)));
                if !unit.exec_start.is_empty() {
                    units.insert(unit.name.clone(), unit);
                }
            }
        }
    }

    for path in sorted_paths(&paths.user_units) {
        let is_unit = path
            .file_name()
            .and_then(|name| name.to_str())
            .map(|name| name.ends_with(".service") || name.ends_with(".timer"))
            .unwrap_or(false);
        if is_unit && path.is_file() {
            let unit = parse_service_file(&path, None);
            if !unit.exec_start.is_empty() || unit.kind == "timer" {
                units.insert(unit.name.clone(), unit);
            }
        }
    }

    for path in sorted_paths(&paths.wants_dir) {
        let Some(filename) = path.file_name().and_then(|name| name.to_str()) else {
            continue;
        };
        let name = normalize_unit_name(filename);
        let Some((template_name, instance)) = template_instance_parts(&name) else {
            continue;
        };
        if units.contains_key(&name) {
            continue;
        }
        let Some(template) = units.get(&template_name) else {
            continue;
        };
        if !template.template {
            continue;
        }
        let source = PathBuf::from(&template.source);
        let mut unit = parse_service_file_with_instance(&source, Some(name.clone()), Some(&instance));
        apply_dropins(&mut unit, paths, Some(&instance));
        if !unit.exec_start.is_empty() {
            units.insert(name, unit);
        }
    }

    for unit in units.values_mut() {
        if unit.override_path.is_none() {
            let inst = template_instance_parts(&unit.name).map(|(_, i)| i);
            apply_dropins(unit, paths, inst.as_deref());
        }
    }

    units
}

pub fn discover_units() -> BTreeMap<String, UnitSpec> {
    discover_units_with_paths(&get_paths())
}

pub fn parse_io_path(spec: &str) -> Option<PathBuf> {
    for prefix in ["append:", "file:", "truncate:"] {
        if let Some(rest) = spec.strip_prefix(prefix) {
            if !rest.is_empty() {
                return Some(expanduser(rest));
            }
        }
    }
    if spec.starts_with('/') || spec.starts_with("~/") {
        return Some(expanduser(spec));
    }
    None
}

pub fn resolve_log_path(unit: &UnitSpec, paths: &Paths) -> PathBuf {
    if let Some(spec) = &unit.standard_output {
        if let Some(path) = parse_io_path(spec) {
            return path;
        }
    }
    if let Some(spec) = &unit.standard_error {
        if let Some(path) = parse_io_path(spec) {
            return path;
        }
    }
    paths.log_dir.join(format!("{}.log", unit.name))
}

pub fn resolve_error_log_path(unit: &UnitSpec, paths: &Paths) -> PathBuf {
    if let Some(spec) = &unit.standard_error {
        if let Some(path) = parse_io_path(spec) {
            return path;
        }
    }
    resolve_log_path(unit, paths)
}

pub fn send_once(paths: &Paths, payload: &Value) -> Result<Value, String> {
    let bytes = paths.sock_addr.as_bytes();
    unsafe {
        let fd = libc::socket(libc::AF_UNIX, libc::SOCK_STREAM, 0);
        if fd < 0 {
            return Err(format!("socket: {}", std::io::Error::last_os_error()));
        }
        let mut addr: libc::sockaddr_un = std::mem::zeroed();
        addr.sun_family = libc::AF_UNIX as libc::sa_family_t;
        if bytes.len() > addr.sun_path.len() {
            libc::close(fd);
            return Err("socket address too long".to_string());
        }
        std::ptr::copy_nonoverlapping(
            bytes.as_ptr() as *const c_char,
            addr.sun_path.as_mut_ptr() as *mut c_char,
            bytes.len(),
        );
        let addr_len = (std::mem::offset_of!(libc::sockaddr_un, sun_path) + bytes.len())
            as libc::socklen_t;
        let rc = libc::connect(
            fd,
            &addr as *const libc::sockaddr_un as *const libc::sockaddr,
            addr_len,
        );
        if rc != 0 {
            let err = std::io::Error::last_os_error();
            libc::close(fd);
            return Err(format!("connect: {err}"));
        }
        let mut stream = UnixStream::from_raw_fd(fd);
        let _ = stream.set_read_timeout(Some(Duration::from_secs(15)));
        let _ = stream.set_write_timeout(Some(Duration::from_secs(15)));
        let text = serde_json::to_string(payload).map_err(|err| err.to_string())?;
        stream
            .write_all(text.as_bytes())
            .and_then(|_| stream.write_all(b"\n"))
            .and_then(|_| stream.flush())
            .map_err(|err| format!("write: {err}"))?;
        let mut buffer = Vec::new();
        let mut chunk = [0u8; 4096];
        loop {
            match stream.read(&mut chunk) {
                Ok(0) => break,
                Ok(n) => {
                    buffer.extend_from_slice(&chunk[..n]);
                    if buffer.contains(&b'\n') {
                        break;
                    }
                }
                Err(err) => return Err(format!("read: {err}")),
            }
        }
        if buffer.is_empty() {
            return Err("empty response from systemd-userd".to_string());
        }
        let raw = String::from_utf8_lossy(&buffer);
        let first = raw.lines().next().unwrap_or("").trim();
        serde_json::from_str(first).map_err(|err| format!("invalid response: {err}"))
    }
}

pub fn rpc_existing(cmd: &str, params: Value) -> Result<Value, String> {
    let paths = get_paths();
    let mut payload = json!({ "cmd": cmd });
    if let Value::Object(map) = params {
        if let Value::Object(obj) = &mut payload {
            for (key, value) in map {
                obj.insert(key, value);
            }
        }
    }
    send_once(&paths, &payload)
}

pub fn rpc(cmd: &str, params: Value) -> Result<Value, String> {
    let paths = get_paths();
    ensure_daemon(&paths)?;
    rpc_existing_with_paths(&paths, cmd, params)
}

pub fn rpc_existing_with_paths(paths: &Paths, cmd: &str, params: Value) -> Result<Value, String> {
    let mut payload = json!({ "cmd": cmd });
    if let Value::Object(map) = params {
        if let Value::Object(obj) = &mut payload {
            for (key, value) in map {
                obj.insert(key, value);
            }
        }
    }
    send_once(paths, &payload)
}

pub fn hap_descriptor_installed(paths: &Paths) -> bool {
    let candidates = [
        paths.prefix.clone(),
        PathBuf::from(REAL_HOME).join(".harmonybrew"),
        PathBuf::from("/opt/harmonybrew"),
    ];
    candidates.iter().any(|prefix| {
        prefix
            .join("opt/harbor-desktop/share/harbor-desktop/ohos/app.json")
            .is_file()
    })
}

fn should_use_hap(paths: &Paths) -> bool {
    env::var("OHOS_SYSTEMD_NO_HAP").map(|value| value != "1").unwrap_or(true)
        && paths.home == Path::new(REAL_HOME)
        && hap_descriptor_installed(paths)
}

pub fn daemon_owner(paths: &Paths) -> String {
    let Ok(owner_text) = fs::read_to_string(&paths.daemon_owner) else {
        return String::new();
    };
    let Ok(pid_text) = fs::read_to_string(&paths.daemon_pid) else {
        return String::new();
    };
    let Ok(info) = serde_json::from_str::<Value>(&owner_text) else {
        return String::new();
    };
    let info_pid = info.get("pid").and_then(|value| value.as_i64());
    let pid = pid_text.trim().parse::<i64>().ok();
    if info_pid.is_some() && info_pid == pid {
        info.get("owner")
            .and_then(|value| value.as_str())
            .unwrap_or("")
            .to_string()
    } else {
        String::new()
    }
}

fn aa_binary() -> Option<PathBuf> {
    if let Ok(path_env) = env::var("PATH") {
        for dir in env::split_paths(&path_env) {
            let candidate = dir.join("aa");
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }
    for candidate in ["/usr/bin/aa", "/system/bin/aa"] {
        let path = PathBuf::from(candidate);
        if path.is_file() {
            return Some(path);
        }
    }
    None
}

fn aa_start_hap() -> bool {
    let Some(aa) = aa_binary() else {
        return false;
    };
    let output = Command::new(aa)
        .args([
            "start",
            "-a",
            "EntryAbility",
            "-b",
            HAP_BUNDLE,
            "--pb",
            "hide",
            "true",
        ])
        .stdin(Stdio::null())
        .output();
    match output {
        Ok(result) => {
            let text = format!(
                "{}{}",
                String::from_utf8_lossy(&result.stdout),
                String::from_utf8_lossy(&result.stderr)
            );
            text.contains("start ability successfully")
        }
        Err(_) => false,
    }
}

pub fn wait_for_ping(paths: &Paths, timeout_secs: f64) -> Option<Value> {
    let deadline = Instant::now() + Duration::from_secs_f64(timeout_secs);
    while Instant::now() < deadline {
        if let Ok(value) = send_once(paths, &json!({ "cmd": "ping" })) {
            return Some(value);
        }
        thread::sleep(Duration::from_millis(100));
    }
    None
}

pub fn shutdown_daemon(paths: &Paths, timeout_secs: f64) -> bool {
    let _ = send_once(paths, &json!({ "cmd": "shutdown" }));
    let deadline = Instant::now() + Duration::from_secs_f64(timeout_secs);
    while Instant::now() < deadline {
        if !paths.daemon_pid.exists() {
            if send_once(paths, &json!({ "cmd": "ping" })).is_err() {
                return true;
            }
        }
        thread::sleep(Duration::from_millis(100));
    }
    if let Ok(text) = fs::read_to_string(&paths.daemon_pid) {
        if let Ok(pid) = text.trim().parse::<i32>() {
            unsafe {
                libc::kill(pid, libc::SIGTERM);
            }
        }
    }
    false
}

fn spawn_shell_daemon(paths: &Paths, autostart: bool) -> Result<Value, String> {
    for dir in [&paths.runtime_dir, &paths.state_dir, &paths.log_dir] {
        let _ = fs::create_dir_all(dir);
        let _ = fs::set_permissions(dir, fs::Permissions::from_mode(0o775));
    }
    let log = OpenOptions::new()
        .create(true)
        .append(true)
        .open(&paths.daemon_log)
        .map_err(|err| format!("open daemon log: {err}"))?;
    let log_err = log.try_clone().map_err(|err| format!("clone log: {err}"))?;
    let exe = env::current_exe().map_err(|err| format!("current_exe: {err}"))?;
    let mut command = Command::new(exe);
    command.arg0("systemd-userd");
    if autostart {
        command.arg("--autostart");
    }
    command
        .stdin(Stdio::null())
        .stdout(Stdio::from(log))
        .stderr(Stdio::from(log_err))
        .env("OHOS_SYSTEMD_OWNER", "shell");
    unsafe {
        command.pre_exec(|| {
            if libc::setsid() < 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    command
        .spawn()
        .map_err(|err| format!("spawn systemd-userd: {err}"))?;
    wait_for_ping(paths, 5.0).ok_or_else(|| {
        format!(
            "systemd-userd failed to start (log: {})",
            paths.daemon_log.display()
        )
    })
}

pub fn ensure_daemon(paths: &Paths) -> Result<Value, String> {
    let existing = send_once(paths, &json!({ "cmd": "ping" })).ok();
    let use_hap = should_use_hap(paths);
    if let Some(existing_resp) = existing {
        if use_hap && daemon_owner(paths) != "hap" {
            if aa_start_hap() {
                shutdown_daemon(paths, 15.0);
                let _ = wait_for_ping(paths, 1.0);
                aa_start_hap();
                if let Some(ping) = wait_for_ping(paths, 8.0) {
                    return Ok(ping);
                }
                return spawn_shell_daemon(paths, true);
            }
        }
        return Ok(existing_resp);
    }
    if use_hap && aa_start_hap() {
        if let Some(ping) = wait_for_ping(paths, 8.0) {
            return Ok(ping);
        }
    }
    spawn_shell_daemon(paths, false)
}
