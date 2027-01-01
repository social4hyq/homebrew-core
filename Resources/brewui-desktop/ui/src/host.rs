#![allow(dead_code)]
//! Host bridge client and data parsing for the GPUI interface.

pub use crate::desktop::{DesktopApp, DesktopState, SideloadApp};
use crate::desktop::apply_download_counts;
use crate::links;
use crate::proxy::{self, SystemProxy};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeSet, HashMap};
use std::fs;
use std::io::{Read, Write};
use std::net::TcpStream;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const HOST_ADDR: &str = "127.0.0.1:19877";
const DESKTOP_SIDELOAD_SITE: &str = "https://hybrora.com/hmapp/";
const DESKTOP_SIDELOAD_INDEX_URL: &str = "https://hybrora.com/hmapp/index.json";
const DESKTOP_SIDELOAD_STATS_URL: &str = "https://harmonybrew-dl.pages.dev/stats.json";
const DESKTOP_SIDELOAD_HIT_URL: &str = "https://harmonybrew-dl.pages.dev/hit";
const DESKTOP_SIDELOAD_CACHE_AGE: Duration = Duration::from_secs(10 * 60);
const FALLBACK_HOME: &str = "/storage/Users/currentUser";
const SANDBOX_FILES: &str = "/data/storage/el2/base/haps/entry/files";
const SANDBOX_CACHE: &str = "/data/storage/el2/base/haps/entry/cache";

#[derive(Clone, Debug)]
pub struct HostEnv {
    pub home: PathBuf,
    pub prefix: PathBuf,
    pub files_dir: PathBuf,
    pub cache_dir: PathBuf,
    pub resource_dir: PathBuf,
    pub brew_available: bool,
    pub proxy_file: PathBuf,
    pub ca_cert_file: PathBuf,
    pub token: String,
}

impl HostEnv {
    pub fn load() -> Result<Self, String> {
        let env_path = Path::new(SANDBOX_FILES).join("brewui-env.json");
        let parsed = fs::read_to_string(&env_path)
            .ok()
            .and_then(|raw| serde_json::from_str::<Value>(&raw).ok());
        let field = |name: &str| -> Option<String> {
            parsed
                .as_ref()
                .and_then(|value| value.get(name))
                .and_then(Value::as_str)
                .map(str::to_string)
        };
        let home = field("home").unwrap_or_else(|| FALLBACK_HOME.to_string());
        let prefix = field("prefix").unwrap_or_else(|| {
            let user = Path::new(&home).join(".harmonybrew");
            if user.join("bin/brew").exists() {
                user.to_string_lossy().to_string()
            } else {
                "/opt/harmonybrew".to_string()
            }
        });
        let files_dir = field("filesDir").unwrap_or_else(|| SANDBOX_FILES.to_string());
        let cache_dir = field("cacheDir").unwrap_or_else(|| SANDBOX_CACHE.to_string());
        let resource_dir = field("resourceDir").unwrap_or_default();
        let proxy_file = field("proxyFile")
            .filter(|path| !path.trim().is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| Path::new(&files_dir).join("brewui-proxy.json"));
        let ca_cert_file = field("caCertFile")
            .filter(|path| !path.trim().is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| Path::new(&files_dir).join("user-ca-bundle.pem"));
        let injected_token = if resource_dir.is_empty() {
            None
        } else {
            read_token_file(&Path::new(&resource_dir).join("resources/app/brewui-host-token"))
        };
        let token = injected_token
            .or_else(|| read_token_file(&Path::new(&files_dir).join("brewui-direct-token")))
            .ok_or_else(|| "BrewUI 尚未初始化本机执行端令牌。".to_string())?;
        let brew_available = Path::new(&prefix).join("bin/brew").is_file();
        Ok(Self {
            home: home.into(),
            prefix: prefix.into(),
            brew_available,
            files_dir: files_dir.into(),
            cache_dir: cache_dir.into(),
            resource_dir: resource_dir.into(),
            proxy_file,
            ca_cert_file,
            token,
        })
    }
}

fn read_token_file(path: &Path) -> Option<String> {
    let token = fs::read_to_string(path).ok()?.trim().to_string();
    (token.len() == 64
        && token
            .bytes()
            .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')))
    .then_some(token)
}

#[derive(Debug)]
struct HttpResponse {
    status: u16,
    body: String,
}

fn request(env: &HostEnv, method: &str, path: &str, body: Option<&str>) -> Result<String, String> {
    request_with_timeout(env, method, path, body, Duration::from_secs(8))
}

fn request_with_timeout(
    env: &HostEnv,
    method: &str,
    path: &str,
    body: Option<&str>,
    timeout: Duration,
) -> Result<String, String> {
    let mut stream = TcpStream::connect(HOST_ADDR)
        .map_err(|_| "无法连接 BrewUI 执行端（127.0.0.1:19877）。".to_string())?;
    let _ = stream.set_read_timeout(Some(timeout));
    let _ = stream.set_write_timeout(Some(timeout));
    let body = body.unwrap_or("");
    let mut req = format!(
        "{method} {path} HTTP/1.1\r\nHost: {HOST_ADDR}\r\nAuthorization: Bearer {}\r\nContent-Type: application/json\r\nConnection: close\r\nContent-Length: {}\r\n\r\n",
        env.token,
        body.len()
    );
    req.push_str(body);
    stream
        .write_all(req.as_bytes())
        .map_err(|e| format!("无法写入执行端：{e}"))?;
    let mut raw = Vec::new();
    stream
        .read_to_end(&mut raw)
        .map_err(|e| format!("读取执行端响应失败：{e}"))?;
    let response = parse_http(&raw)?;
    if !(200..300).contains(&response.status) {
        let message = serde_json::from_str::<Value>(&response.body)
            .ok()
            .and_then(|v| v.get("error").and_then(Value::as_str).map(str::to_string))
            .unwrap_or_else(|| format!("执行端返回 HTTP {}", response.status));
        return Err(message);
    }
    Ok(response.body)
}

fn parse_http(raw: &[u8]) -> Result<HttpResponse, String> {
    let split = raw
        .windows(4)
        .position(|w| w == b"\r\n\r\n")
        .ok_or_else(|| "执行端响应格式无效".to_string())?;
    let head = String::from_utf8_lossy(&raw[..split]);
    let status = head
        .lines()
        .next()
        .and_then(|line| line.split_whitespace().nth(1))
        .and_then(|code| code.parse::<u16>().ok())
        .ok_or_else(|| "执行端响应状态无效".to_string())?;
    let mut body = raw[split + 4..].to_vec();
    if head
        .to_ascii_lowercase()
        .contains("transfer-encoding: chunked")
    {
        body = decode_chunked(&body).unwrap_or(body);
    }
    Ok(HttpResponse {
        status,
        body: String::from_utf8_lossy(&body).to_string(),
    })
}

fn decode_chunked(data: &[u8]) -> Option<Vec<u8>> {
    let mut out = Vec::new();
    let mut pos = 0;
    loop {
        let line_end = data[pos..].windows(2).position(|w| w == b"\r\n")? + pos;
        let len = usize::from_str_radix(std::str::from_utf8(&data[pos..line_end]).ok()?.trim(), 16)
            .ok()?;
        pos = line_end + 2;
        if len == 0 {
            break;
        }
        out.extend_from_slice(data.get(pos..pos + len)?);
        pos += len + 2;
    }
    Some(out)
}

pub fn ready(env: &HostEnv) -> bool {
    request(env, "GET", "/ready", None).is_ok()
}

pub fn query_services(env: &HostEnv) -> Result<Vec<BrewService>, String> {
    let text = request(env, "GET", "/services", None)?;
    let value: Value = serde_json::from_str(&text).map_err(|e| format!("服务列表格式无效：{e}"))?;
    let mut out = Vec::new();
    if let Some(items) = value.as_array() {
        for item in items {
            let name = str_of(item, "name");
            if name.is_empty() {
                continue;
            }
            out.push(BrewService {
                name,
                pid: item.get("pid").and_then(Value::as_i64).unwrap_or(0),
                status: str_of(item, "status"),
            });
        }
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    Ok(out)
}

pub fn query_service_info(env: &HostEnv, name: &str) -> Result<BrewServiceInfo, String> {
    let text = request(
        env,
        "GET",
        &format!("/services/{}/info", encode(name)),
        None,
    )?;
    let value: Value = serde_json::from_str(&text).map_err(|e| format!("服务详情格式无效：{e}"))?;
    Ok(BrewServiceInfo {
        name: str_of(&value, "name"),
        service_type: str_of(&value, "type"),
        enabled: str_of(&value, "enabled"),
        status: str_of(&value, "status"),
        pidfile: str_of(&value, "pidfile"),
        unit: str_of(&value, "unit"),
        command: str_of(&value, "command"),
        log: str_of(&value, "log"),
        env: str_of(&value, "env"),
        pid: str_of(&value, "pid"),
        restarts: str_of(&value, "restarts"),
        controllable: str_of(&value, "controllable"),
    })
}

pub fn query_service_log(env: &HostEnv, name: &str) -> Result<BrewServiceLog, String> {
    let text = request(env, "GET", &format!("/services/{}/log", encode(name)), None)?;
    let value: Value = serde_json::from_str(&text).map_err(|e| format!("服务日志格式无效：{e}"))?;
    Ok(BrewServiceLog {
        path: str_of(&value, "path"),
        content: str_of(&value, "content"),
    })
}

pub struct DesktopSnapshot {
    pub apps: Vec<DesktopApp>,
    pub formula_ids: Vec<String>,
}

pub fn query_desktop_apps(env: &HostEnv) -> Result<DesktopSnapshot, String> {
    let text = request(env, "GET", "/desktop-apps", None)?;
    let value: Value =
        serde_json::from_str(&text).map_err(|e| format!("桌面应用状态格式无效：{e}"))?;
    let mut out = Vec::new();
    for app in value
        .get("apps")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        let id = str_of(app, "id");
        if id.is_empty() {
            continue;
        }
        let delivered = app.get("delivered");
        let device = app.get("device");
        let state = str_of(app, "state");
        let can_install = app
            .get("can_install")
            .and_then(Value::as_bool)
            .unwrap_or_else(|| short_name(&id) != "harbor-desktop");
        out.push(DesktopApp {
            id: id.clone(),
            name: short_name(&id),
            bundle_id: str_of(app, "bundle_id"),
            delivered_version: delivered
                .map(|v| str_of(v, "version_name"))
                .unwrap_or_default(),
            delivered_code: delivered
                .map(|v| json_i64(v.get("version_code")))
                .unwrap_or(0),
            variant: str_of(app, "variant"),
            can_install,
            installed: app.get("installed").and_then(Value::as_bool),
            device_version: device
                .map(|v| str_of(v, "version_name"))
                .unwrap_or_default(),
            device_code: device.map(|v| json_i64(v.get("version_code"))).unwrap_or(0),
            running: app.get("running").and_then(Value::as_bool),
            state: if state.is_empty() {
                "unknown".to_string()
            } else {
                state
            },
            reason: str_of(app, "reason"),
            error_detail: app
                .get("error")
                .and_then(|e| e.get("detail"))
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
            ..DesktopApp::default()
        });
    }
    let formula_ids = value
        .get("formula_ids")
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_else(|| out.iter().map(|app| app.id.clone()).collect());
    Ok(DesktopSnapshot {
        apps: out,
        formula_ids,
    })
}

pub fn parse_desktop_state(text: &str) -> Result<Vec<DesktopState>, String> {
    let value = parse_json_output(text, "设备状态")?;
    let apps = value
        .get("apps")
        .and_then(Value::as_array)
        .ok_or_else(|| "设备状态缺少 apps 列表".to_string())?;
    let mut out = Vec::new();
    for app in apps {
        let id = str_of(app, "id");
        if id.is_empty() {
            continue;
        }
        let delivered = app.get("delivered");
        let device = app.get("device");
        let state = str_of(app, "state");
        out.push(DesktopState {
            id,
            bundle_id: str_of(app, "bundle_id"),
            delivered_version: delivered
                .map(|v| str_of(v, "version_name"))
                .unwrap_or_default(),
            delivered_code: delivered
                .map(|v| json_i64(v.get("version_code")))
                .unwrap_or(0),
            variant: str_of(app, "variant"),
            installed: app.get("installed").and_then(Value::as_bool),
            device_version: device
                .map(|v| str_of(v, "version_name"))
                .unwrap_or_default(),
            device_code: device.map(|v| json_i64(v.get("version_code"))).unwrap_or(0),
            running: app.get("running").and_then(Value::as_bool),
            state: if state.is_empty() {
                "unknown".to_string()
            } else {
                state
            },
            reason: str_of(app, "reason"),
            error_detail: app
                .get("error")
                .and_then(|e| e.get("detail"))
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string(),
        });
    }
    Ok(out)
}

fn parse_json_output(text: &str, label: &str) -> Result<Value, String> {
    let cleaned = strip_ansi(text);
    let trimmed = cleaned.trim();
    match serde_json::from_str::<Value>(trimmed) {
        Ok(value) => Ok(value),
        Err(error) => {
            for line in trimmed.lines().rev() {
                let line = line.trim();
                if line.starts_with('{')
                    && let Ok(value) = serde_json::from_str::<Value>(line)
                {
                    return Ok(value);
                }
            }
            Err(format!("{label}格式无效：{error}"))
        }
    }
}

pub fn query_brew_env(env: &HostEnv) -> Result<BrewEnvData, String> {
    let text = request(env, "GET", "/brew-env", None)?;
    let value: Value =
        serde_json::from_str(&text).map_err(|e| format!("brew.env 格式无效：{e}"))?;
    Ok(BrewEnvData {
        path: str_of(&value, "path"),
        content: str_of(&value, "content"),
    })
}

pub fn save_brew_env(env: &HostEnv, content: &str) -> Result<BrewEnvData, String> {
    let body = serde_json::json!({ "content": content }).to_string();
    let text = request(env, "POST", "/brew-env", Some(&body))?;
    let value: Value =
        serde_json::from_str(&text).map_err(|e| format!("brew.env 保存结果无效：{e}"))?;
    Ok(BrewEnvData {
        path: str_of(&value, "path"),
        content: content.to_string(),
    })
}

pub fn start_job(env: &HostEnv, args: &[String]) -> Result<String, String> {
    let body = serde_json::json!({ "arguments": args }).to_string();
    let text = request(env, "POST", "/jobs", Some(&body))?;
    let value: Value = serde_json::from_str(&text).map_err(|e| format!("任务响应格式无效：{e}"))?;
    let id = str_of(&value, "id");
    if id.len() != 32 || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err("宿主返回了无效的任务编号。".to_string());
    }
    Ok(id)
}

pub fn job_status(env: &HostEnv, id: &str, offset: Option<u64>) -> Result<JobStatus, String> {
    let path = match offset {
        Some(offset) => format!("/jobs/{id}?offset={offset}"),
        None => format!("/jobs/{id}"),
    };
    let text = request(env, "GET", &path, None)?;
    let value: Value = serde_json::from_str(&text).map_err(|e| format!("任务状态格式无效：{e}"))?;
    Ok(JobStatus {
        exit_code: value.get("exitCode").and_then(Value::as_i64),
        output: str_of(&value, "output"),
        cancelled: value
            .get("cancelled")
            .and_then(Value::as_bool)
            .unwrap_or(false),
        offset: value.get("offset").and_then(Value::as_u64),
    })
}

pub fn cancel_job(env: &HostEnv, id: &str) -> Result<(), String> {
    let _ = request(env, "DELETE", &format!("/jobs/{id}"), None)?;
    Ok(())
}

pub fn prepare_save_path(env: &HostEnv, path: &str) -> Result<String, String> {
    let body = serde_json::json!({ "path": path }).to_string();
    let text = request(env, "POST", "/prepare-save-path", Some(&body))?;
    let value: Value =
        serde_json::from_str(&text).map_err(|e| format!("保存路径响应格式无效：{e}"))?;
    value
        .get("path")
        .and_then(Value::as_str)
        .map(str::to_string)
        .ok_or_else(|| "保存路径响应缺少路径".to_string())
}

pub fn export_console(
    env: &HostEnv,
    label: &str,
    output: &str,
    path: Option<&str>,
) -> Result<String, String> {
    let body = serde_json::json!({
        "label": label,
        "content": output,
        "path": path,
    })
    .to_string();
    let text = request(env, "POST", "/console-export", Some(&body))?;
    let value: Value = serde_json::from_str(&text).map_err(|e| format!("导出响应格式无效：{e}"))?;
    value
        .get("path")
        .and_then(Value::as_str)
        .map(str::to_string)
        .ok_or_else(|| "导出响应缺少文件路径".to_string())
}

pub fn wait_for_host(env: &HostEnv) -> Result<(), String> {
    for attempt in 0..20 {
        if ready(env) {
            return Ok(());
        }
        let delay = if attempt < 5 {
            25
        } else {
            125
        };
        std::thread::sleep(Duration::from_millis(delay));
    }
    Err("无法连接 BrewUI 执行端（127.0.0.1:19877）。".to_string())
}

pub fn run_job_blocking<F: FnMut(&JobStatus)>(
    env: &HostEnv,
    args: &[String],
    mut on_update: F,
) -> Result<JobStatus, String> {
    let id = start_job(env, args)?;
    let mut offset: Option<u64> = None;
    let mut full = String::new();
    loop {
        let status = job_status(env, &id, offset)?;
        if let Some(next) = status.offset {
            if next >= offset.unwrap_or(0) {
                full.push_str(&status.output);
            } else {
                full = status.output.clone();
            }
            offset = Some(next);
        } else {
            full = status.output.clone();
        }
        let combined = JobStatus {
            exit_code: status.exit_code,
            output: full.clone(),
            cancelled: status.cancelled,
            offset,
        };
        on_update(&combined);
        if combined.exit_code.is_some() {
            return Ok(combined);
        }
        std::thread::sleep(Duration::from_millis(140));
    }
}

#[derive(Clone, Debug)]
pub struct JobStatus {
    pub exit_code: Option<i64>,
    pub output: String,
    pub cancelled: bool,
    pub offset: Option<u64>,
}

#[derive(Clone, Debug)]
pub struct BrewService {
    pub name: String,
    pub pid: i64,
    pub status: String,
}

#[derive(Clone, Debug, Default)]
pub struct BrewServiceInfo {
    pub name: String,
    pub service_type: String,
    pub enabled: String,
    pub status: String,
    pub pidfile: String,
    pub unit: String,
    pub command: String,
    pub log: String,
    pub env: String,
    pub pid: String,
    pub restarts: String,
    pub controllable: String,
}

#[derive(Clone, Debug, Default)]
pub struct BrewServiceLog {
    pub path: String,
    pub content: String,
}

#[derive(Clone, Debug, Default)]
pub struct BrewEnvData {
    pub path: String,
    pub content: String,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct LivePkg {
    pub kind: String,
    pub name: String,
    pub full_name: String,
    pub tap: String,
    pub ruby_source_path: String,
    pub desc: String,
    pub license: String,
    pub homepage: String,
    pub installed_version: String,
    pub latest_version: String,
    pub outdated: bool,
    pub poured: bool,
    pub install_time: f64,
    pub installed_on_request: bool,
    pub keg_only: bool,
    pub pinned: bool,
    pub deprecated: bool,
    pub installed_versions: Vec<String>,
    pub linked_keg: String,
    pub caveats: String,
    pub deps: Vec<String>,
}

impl LivePkg {
    pub fn arg(&self) -> String {
        if self.full_name.is_empty() {
            self.name.clone()
        } else {
            self.full_name.clone()
        }
    }
    pub fn key(&self) -> String {
        format!("{}:{}", self.kind, self.arg())
    }
    pub fn is_self_managed(&self) -> bool {
        matches!(
            self.name.as_str(),
            "brewui-desktop" | "brewui-app" | "harbor-app" | "harbor-desktop"
        )
    }
    pub fn source_url(&self) -> Option<String> {
        links::package_source_url(&self.kind, &self.tap, &self.ruby_source_path)
    }
}

pub fn fetch_installed_info(env: &HostEnv, force: bool) -> Result<Vec<LivePkg>, String> {
    let path = if force {
        "/installed-info?refresh=1"
    } else {
        "/installed-info"
    };
    let body = request_with_timeout(env, "GET", path, None, Duration::from_secs(45))?;
    parse_info_json(&body)
}

impl From<crate::inventory::LocalPackage> for LivePkg {
    fn from(pkg: crate::inventory::LocalPackage) -> Self {
        Self {
            kind: pkg.kind,
            name: pkg.name,
            full_name: pkg.full_name,
            tap: pkg.tap,
            ruby_source_path: pkg.ruby_source_path,
            desc: pkg.desc,
            license: pkg.license,
            homepage: pkg.homepage,
            installed_version: pkg.installed_version,
            latest_version: pkg.latest_version,
            outdated: pkg.outdated,
            poured: pkg.poured,
            install_time: pkg.install_time,
            installed_on_request: pkg.installed_on_request,
            keg_only: pkg.keg_only,
            pinned: pkg.pinned,
            deprecated: pkg.deprecated,
            installed_versions: pkg.installed_versions,
            linked_keg: pkg.linked_keg,
            caveats: pkg.caveats,
            deps: pkg.deps,
        }
    }
}

const INVENTORY_SNAPSHOT_VERSION: u32 = 1;
const INVENTORY_SNAPSHOT_FILE: &str = "brewui-inventory-snapshot-v1.json";

#[derive(Serialize, Deserialize)]
struct InventorySnapshot {
    version: u32,
    packages: Vec<LivePkg>,
}

pub fn load_inventory_snapshot(cache_dir: &Path) -> Option<Vec<LivePkg>> {
    let raw = fs::read_to_string(cache_dir.join(INVENTORY_SNAPSHOT_FILE)).ok()?;
    let snapshot: InventorySnapshot = serde_json::from_str(&raw).ok()?;
    if snapshot.version == INVENTORY_SNAPSHOT_VERSION && !snapshot.packages.is_empty() {
        Some(snapshot.packages)
    } else {
        None
    }
}

pub fn save_inventory_snapshot(cache_dir: &Path, packages: &[LivePkg]) {
    if packages.is_empty() {
        return;
    }
    let snapshot = InventorySnapshot {
        version: INVENTORY_SNAPSHOT_VERSION,
        packages: packages.to_vec(),
    };
    let Ok(raw) = serde_json::to_string(&snapshot) else {
        return;
    };
    let _ = fs::create_dir_all(cache_dir);
    let tmp = cache_dir.join(format!("{INVENTORY_SNAPSHOT_FILE}.tmp"));
    let dest = cache_dir.join(INVENTORY_SNAPSHOT_FILE);
    if fs::write(&tmp, raw).is_ok() {
        let _ = fs::rename(&tmp, &dest);
    }
}

pub fn parse_info_json(json: &str) -> Result<Vec<LivePkg>, String> {
    let value: Value =
        serde_json::from_str(json).map_err(|e| format!("brew info JSON 解析失败：{e}"))?;
    let mut out = Vec::new();
    for f in value
        .get("formulae")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        let installed = f
            .get("installed")
            .and_then(Value::as_array)
            .and_then(|items| items.first());
        let stable = f
            .get("versions")
            .and_then(|v| v.get("stable"))
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let revision = f.get("revision").and_then(Value::as_i64).unwrap_or(0);
        let latest = if revision > 0 && !stable.is_empty() {
            format!("{stable}_{revision}")
        } else {
            stable
        };
        let installed_versions = f
            .get("installed")
            .and_then(Value::as_array)
            .map(|items| {
                items
                    .iter()
                    .filter_map(|item| {
                        item.get("version")
                            .and_then(Value::as_str)
                            .map(str::to_string)
                    })
                    .filter(|v| !v.is_empty())
                    .collect()
            })
            .unwrap_or_default();
        out.push(LivePkg {
            kind: "formula".to_string(),
            name: str_of(f, "name"),
            full_name: str_of(f, "full_name"),
            tap: str_of(f, "tap"),
            ruby_source_path: str_of(f, "ruby_source_path"),
            desc: str_of(f, "desc"),
            license: str_of(f, "license"),
            homepage: str_of(f, "homepage"),
            installed_version: installed.map(|v| str_of(v, "version")).unwrap_or_default(),
            latest_version: latest,
            outdated: f.get("outdated").and_then(Value::as_bool).unwrap_or(false),
            poured: installed
                .and_then(|v| v.get("poured_from_bottle"))
                .and_then(Value::as_bool)
                .unwrap_or(false),
            install_time: installed
                .and_then(|v| v.get("time"))
                .and_then(Value::as_f64)
                .unwrap_or(0.0),
            installed_on_request: installed
                .and_then(|v| v.get("installed_on_request"))
                .and_then(Value::as_bool)
                .unwrap_or(false),
            keg_only: f.get("keg_only").and_then(Value::as_bool).unwrap_or(false),
            pinned: f.get("pinned").and_then(Value::as_bool).unwrap_or(false),
            deprecated: f
                .get("deprecated")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            installed_versions,
            linked_keg: str_of(f, "linked_keg"),
            caveats: str_of(f, "caveats"),
            deps: string_array(f.get("dependencies")),
        });
    }
    for c in value
        .get("casks")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        let token = str_of(c, "token");
        if token.is_empty() {
            continue;
        }
        let name_arr = c.get("name").and_then(Value::as_array);
        let display = name_arr
            .and_then(|a| a.first())
            .and_then(Value::as_str)
            .unwrap_or("");
        let mut deps = Vec::new();
        if let Some(dep) = c.get("depends_on") {
            deps.extend(string_array(dep.get("formula")));
            deps.extend(string_array(dep.get("cask")));
        }
        let installed = str_of(c, "installed");
        out.push(LivePkg {
            kind: "cask".to_string(),
            name: token.clone(),
            full_name: {
                let full = str_of(c, "full_token");
                if full.is_empty() { token } else { full }
            },
            tap: str_of(c, "tap"),
            ruby_source_path: String::new(),
            desc: {
                let d = str_of(c, "desc");
                if d.is_empty() { display.to_string() } else { d }
            },
            license: String::new(),
            homepage: str_of(c, "homepage"),
            installed_version: installed.clone(),
            latest_version: str_of(c, "version"),
            outdated: c.get("outdated").and_then(Value::as_bool).unwrap_or(false),
            poured: false,
            install_time: 0.0,
            installed_on_request: c
                .get("installed_on_request")
                .and_then(Value::as_bool)
                .unwrap_or(true),
            keg_only: false,
            pinned: false,
            deprecated: c
                .get("deprecated")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            installed_versions: if installed.is_empty() {
                vec![]
            } else {
                vec![installed]
            },
            linked_keg: String::new(),
            caveats: str_of(c, "caveats"),
            deps,
        });
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    Ok(out)
}

#[derive(Clone, Debug, Default)]
pub struct DoctorResult {
    pub tier: i64,
    pub findings: Vec<DoctorFinding>,
}

#[derive(Clone, Debug, Default)]
pub struct DoctorFinding {
    pub tier: i64,
    pub text: String,
    pub affects: Vec<String>,
    pub links: Vec<String>,
    pub remediation_text: String,
    pub remediation_commands: Vec<String>,
}

pub fn parse_doctor_json(json: &str) -> Result<DoctorResult, String> {
    let value: Value =
        serde_json::from_str(json).map_err(|e| format!("brew doctor JSON 解析失败：{e}"))?;
    let mut findings = Vec::new();
    for f in value
        .get("findings")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        let remediation = f.get("remediation");
        let commands = remediation
            .map(|r| string_array(r.get("commands")))
            .unwrap_or_default()
            .into_iter()
            .map(|c| strip_ansi(&c).trim().to_string())
            .filter(|c| !c.is_empty())
            .collect();
        findings.push(DoctorFinding {
            tier: parse_tier(f.get("tier")),
            text: strip_ansi(&str_of(f, "text")),
            affects: string_array(f.get("affects")),
            links: string_array(f.get("links")),
            remediation_text: remediation
                .map(|r| strip_ansi(&str_of(r, "text")).trim().to_string())
                .unwrap_or_default(),
            remediation_commands: commands,
        });
    }
    findings.sort_by_key(|finding| std::cmp::Reverse(finding.tier));
    Ok(DoctorResult {
        tier: parse_tier(value.get("tier")),
        findings,
    })
}

fn parse_tier(value: Option<&Value>) -> i64 {
    match value {
        Some(Value::Number(n)) => n.as_i64().unwrap_or(0),
        Some(Value::String(s)) => {
            if s.eq_ignore_ascii_case("unsupported") {
                4
            } else {
                s.parse::<i64>().unwrap_or(0)
            }
        }
        _ => 0,
    }
}

pub fn strip_ansi(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = String::with_capacity(text.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == 0x1b && i + 1 < bytes.len() && bytes[i + 1] == b'[' {
            i += 2;
            while i < bytes.len() && !(0x40..=0x7e).contains(&bytes[i]) {
                i += 1;
            }
            if i < bytes.len() {
                i += 1;
            }
            continue;
        }
        if let Some(ch) = text[i..].chars().next() {
            out.push(ch);
            i += ch.len_utf8();
        } else {
            break;
        }
    }
    out
}

pub fn parse_config(text: &str) -> Vec<ConfigItem> {
    let mut out = Vec::new();
    for line in text.lines() {
        let Some((key, value)) = line.split_once(':') else {
            continue;
        };
        let key = key.trim();
        let value = value.trim();
        if !key.is_empty() && !value.is_empty() {
            out.push(ConfigItem {
                key: key.to_string(),
                value: value.to_string(),
            });
        }
    }
    out
}

pub fn parse_taps(text: &str) -> Vec<String> {
    text.lines()
        .map(str::trim)
        .filter(|line| line.contains('/'))
        .map(str::to_string)
        .collect()
}

pub fn parse_desktop_catalogue(
    json: &str,
    formula_ids: &[String],
) -> Result<Vec<DesktopApp>, String> {
    let value: Value =
        serde_json::from_str(json).map_err(|error| format!("桌面应用目录解析失败：{error}"))?;
    let formula_ids: BTreeSet<&str> = formula_ids.iter().map(String::as_str).collect();
    let mut apps = Vec::new();
    for formula in value
        .get("formulae")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        let name = str_of(formula, "name");
        let mut id = str_of(formula, "full_name");
        if id.is_empty() {
            id = name.clone();
        }
        if name.is_empty() || !formula_ids.contains(id.as_str()) {
            continue;
        }
        let installed = formula
            .get("installed")
            .and_then(Value::as_array)
            .and_then(|items| items.first());
        let stable = formula
            .get("versions")
            .and_then(|versions| versions.get("stable"))
            .and_then(Value::as_str)
            .unwrap_or("");
        let revision = formula.get("revision").and_then(Value::as_i64).unwrap_or(0);
        let catalogue_version = if revision > 0 && !stable.is_empty() {
            format!("{stable}_{revision}")
        } else {
            stable.to_string()
        };
        apps.push(DesktopApp {
            id,
            name: name.clone(),
            desc: str_of(formula, "desc"),
            tap: str_of(formula, "tap"),
            license: str_of(formula, "license"),
            homepage: str_of(formula, "homepage"),
            deps: string_array(formula.get("dependencies")),
            caveats: str_of(formula, "caveats"),
            catalogue_version,
            formula_version: installed
                .map(|item| str_of(item, "version"))
                .unwrap_or_default(),
            formula_installed: installed.is_some(),
            formula_outdated: formula
                .get("outdated")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            formula_deprecated: formula
                .get("deprecated")
                .and_then(Value::as_bool)
                .unwrap_or(false)
                || formula
                    .get("disabled")
                    .and_then(Value::as_bool)
                    .unwrap_or(false),
            can_install: name != "harbor-desktop",
            state: if installed.is_some() {
                "unknown".to_string()
            } else {
                "unavailable".to_string()
            },
            ..DesktopApp::default()
        });
    }
    Ok(apps)
}

fn cached_desktop_catalogue(
    cache_file: &Path,
    formula_ids: &[String],
    max_age: Option<Duration>,
) -> Option<Vec<DesktopApp>> {
    if let Some(max_age) = max_age {
        let modified = fs::metadata(cache_file)
            .and_then(|meta| meta.modified())
            .ok()?;
        if SystemTime::now().duration_since(modified).ok()? > max_age {
            return None;
        }
    }
    let raw = fs::read_to_string(cache_file).ok()?;
    parse_desktop_catalogue(&raw, formula_ids).ok()
}

pub fn load_desktop_catalogue(
    env: &HostEnv,
    formula_ids: &[String],
    refresh: bool,
) -> Result<Vec<DesktopApp>, String> {
    let cache_file = env.cache_dir.join("brewui-gpui-desktop-formulae-v2.json");
    if !refresh
        && let Some(apps) =
            cached_desktop_catalogue(&cache_file, formula_ids, Some(Duration::from_secs(5 * 60)))
    {
        return Ok(apps);
    }
    let result = run_job_blocking(
        env,
        &["info".into(), "--json=v2".into(), "--formula".into()],
        |_| {},
    );
    match result {
        Ok(job) if job.exit_code == Some(0) => {
            let apps = parse_desktop_catalogue(&job.output, formula_ids)?;
            let _ = fs::write(&cache_file, &job.output);
            Ok(apps)
        }
        Ok(job) => {
            if let Some(apps) = cached_desktop_catalogue(&cache_file, formula_ids, None) {
                return Ok(apps);
            }
            let detail = job.output.trim();
            Err(if detail.is_empty() {
                "无法读取桌面 Formula 目录".to_string()
            } else {
                detail.to_string()
            })
        }
        Err(error) => {
            if let Some(apps) = cached_desktop_catalogue(&cache_file, formula_ids, None) {
                return Ok(apps);
            }
            Err(error)
        }
    }
}

fn resolve_sideload_url(raw: &str) -> String {
    if raw.is_empty() {
        return String::new();
    }
    if raw.starts_with("https://") {
        return raw.to_string();
    }
    if raw.starts_with("http://") || raw.starts_with("//") {
        return String::new();
    }
    format!("{DESKTOP_SIDELOAD_SITE}{}", raw.trim_start_matches('/'))
}

pub fn parse_sideload_catalogue(json: &str) -> Result<Vec<SideloadApp>, String> {
    let value: Value =
        serde_json::from_str(json).map_err(|error| format!("侧载应用目录解析失败：{error}"))?;
    let schema_version = value
        .get("schema_version")
        .and_then(Value::as_u64)
        .unwrap_or(0);
    if schema_version != 1 {
        return Err(format!("不支持的侧载应用目录版本：{schema_version}"));
    }
    let mut apps = Vec::new();
    for item in value
        .get("apps")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
    {
        let formula = str_of(item, "formula");
        if formula.is_empty() {
            continue;
        }
        let atomgit_url = str_of(item, "atomgit_url");
        let github_url = str_of(item, "github_url");
        let download_url = if atomgit_url.starts_with("https://") {
            atomgit_url
        } else if github_url.starts_with("https://") {
            github_url.clone()
        } else {
            String::new()
        };
        let homepage = str_of(item, "homepage");
        let homepage = if homepage.starts_with("https://") || homepage.starts_with("http://") {
            homepage
        } else {
            String::new()
        };
        apps.push(SideloadApp {
            available: item
                .get("available")
                .and_then(Value::as_bool)
                .unwrap_or(false),
            formula,
            name: str_of(item, "name"),
            description: str_of(item, "description"),
            version: str_of(item, "version"),
            version_code: json_i64(item.get("version_code")),
            bundle_id: str_of(item, "bundle_id"),
            size: item
                .get("size")
                .and_then(Value::as_u64)
                .or_else(|| {
                    item.get("size")
                        .and_then(Value::as_str)
                        .and_then(|text| text.parse().ok())
                })
                .unwrap_or(0),
            sha256: str_of(item, "sha256"),
            download_url,
            mirror_url: if github_url.starts_with("https://") {
                github_url
            } else {
                String::new()
            },
            detail_url: resolve_sideload_url(&str_of(item, "detail_url")),
            published_at: str_of(item, "published_at"),
            version_published_at: {
                let version_published_at = str_of(item, "version_published_at");
                if version_published_at.is_empty() {
                    str_of(item, "published_at")
                } else {
                    version_published_at
                }
            },
            download_count: item
                .get("download_count")
                .and_then(Value::as_u64)
                .or_else(|| {
                    item.get("download_count")
                        .and_then(Value::as_str)
                        .and_then(|text| text.parse().ok())
                }),
            category: str_of(item, "category"),
            compat: str_of(item, "compat"),
            install_note: str_of(item, "install_note"),
            features: string_array(item.get("features")),
            license: str_of(item, "license"),
            homepage,
        });
    }
    Ok(apps)
}

#[derive(Serialize, Deserialize)]
struct CachedSideloadCatalogue {
    fetched_at: u64,
    raw: String,
}

fn read_cached_sideload_catalogue(cache_file: &Path) -> Option<CachedSideloadCatalogue> {
    let raw = fs::read_to_string(cache_file).ok()?;
    serde_json::from_str(&raw).ok()
}

fn fetch_sideload_json(env: &HostEnv, url: &str, max_time_secs: u32) -> Result<String, String> {
    let mut cmd = Command::new("/usr/bin/curl");
    cmd.args([
        "-fsSL",
        "--connect-timeout",
        "8",
        "--max-time",
        &max_time_secs.to_string(),
        "--max-filesize",
        "2097152",
        "-H",
        "Cache-Control: no-cache",
    ]);
    let ca_args = proxy::curl_ca_args(available_ca_bundle(&env.ca_cert_file).as_deref());
    cmd.args(&ca_args);
    cmd.arg(url);
    apply_proxy_env(&mut cmd, &system_proxy_environment(env));
    let output = cmd.output().map_err(|e| format!("无法启动 curl：{e}"))?;
    if !output.status.success() {
        let detail = String::from_utf8_lossy(&output.stderr);
        return Err(format!(
            "侧载应用目录请求失败：{}。若为企业代理环境，请在系统设置中安装企业网关 CA 证书后重试",
            detail.trim()
        ));
    }
    String::from_utf8(output.stdout).map_err(|error| format!("侧载应用目录编码无效：{error}"))
}

fn parse_download_stats(json: &str) -> HashMap<String, u64> {
    let mut counts = HashMap::new();
    if let Ok(value) = serde_json::from_str::<Value>(json)
        && let Some(apps) = value.get("apps").and_then(Value::as_object)
    {
        for (name, entry) in apps {
            if let Some(total) = entry.get("total").and_then(Value::as_u64) {
                counts.insert(name.clone(), total);
            }
        }
    }
    counts
}

fn with_live_download_stats(env: &HostEnv, mut apps: Vec<SideloadApp>) -> Vec<SideloadApp> {
    if let Ok(raw) = fetch_sideload_json(env, DESKTOP_SIDELOAD_STATS_URL, 8) {
        let counts = parse_download_stats(&raw);
        if !counts.is_empty() {
            apply_download_counts(&mut apps, &counts);
        }
    }
    apps
}

pub fn load_sideload_catalogue(env: &HostEnv, refresh: bool) -> Result<Vec<SideloadApp>, String> {
    let cache_file = env.cache_dir.join("brewui-gpui-desktop-sideload-v1.json");
    let cached = read_cached_sideload_catalogue(&cache_file);
    if !refresh
        && let Some(cached) = &cached
        && now_millis().saturating_sub(cached.fetched_at)
            < DESKTOP_SIDELOAD_CACHE_AGE.as_millis() as u64
        && let Ok(apps) = parse_sideload_catalogue(&cached.raw)
    {
        return Ok(with_live_download_stats(env, apps));
    }
    match fetch_sideload_json(env, DESKTOP_SIDELOAD_INDEX_URL, 25) {
        Ok(raw) => {
            let apps = parse_sideload_catalogue(&raw)?;
            let snapshot = CachedSideloadCatalogue {
                fetched_at: now_millis(),
                raw,
            };
            if let Ok(serialized) = serde_json::to_string(&snapshot) {
                let _ = fs::write(&cache_file, serialized);
            }
            Ok(with_live_download_stats(env, apps))
        }
        Err(error) => cached
            .and_then(|cached| parse_sideload_catalogue(&cached.raw).ok())
            .map(|apps| with_live_download_stats(env, apps))
            .ok_or(error),
    }
}

pub fn report_sideload_download(formula: String, version: String, source: &'static str) {
    if formula.is_empty() || version.is_empty() {
        return;
    }
    thread::spawn(move || {
        let payload = serde_json::json!({
            "app": formula,
            "v": version,
            "src": source,
        })
        .to_string();
        let mut cmd = Command::new("/usr/bin/curl");
        cmd.args([
            "-fsS",
            "--connect-timeout",
            "5",
            "--max-time",
            "10",
            "-A",
            "BrewUI-Sideload/0.4",
            "-H",
            "Content-Type: text/plain;charset=UTF-8",
            "-X",
            "POST",
            "--data-binary",
            &payload,
            DESKTOP_SIDELOAD_HIT_URL,
        ]);
        if let Ok(env) = HostEnv::load() {
            let ca_args = proxy::curl_ca_args(available_ca_bundle(&env.ca_cert_file).as_deref());
            cmd.args(&ca_args);
            apply_proxy_env(&mut cmd, &system_proxy_environment(&env));
        }
        let _ = cmd.output();
    });
}

#[derive(Clone, Debug, Default)]
pub struct ConfigItem {
    pub key: String,
    pub value: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CataloguePackage {
    pub id: String,
    pub kind: String,
    pub name: String,
    pub full_name: String,
    pub display_name: String,
    pub tap: String,
    pub desc: String,
    pub license: String,
    pub homepage: String,
    pub source_url: String,
    pub version: String,
    pub aliases: Vec<String>,
    pub deps: Vec<String>,
    #[serde(default)]
    pub installs_30d: u64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct CachedCatalogue {
    fetched_at: u64,
    packages: Vec<CataloguePackage>,
    etag: Option<String>,
}

fn read_system_proxy(path: &Path) -> Option<SystemProxy> {
    let deadline = Instant::now() + Duration::from_millis(800);
    loop {
        if let Ok(raw) = fs::read_to_string(path)
            && let Ok(value) = serde_json::from_str::<Value>(&raw)
        {
            let host = value
                .get("host")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            let port = value
                .get("port")
                .and_then(Value::as_u64)
                .unwrap_or(0)
                .min(u64::from(u16::MAX)) as u32;
            let username = value
                .get("username")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            let password = value
                .get("password")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            let exclusions = value
                .get("exclusionList")
                .and_then(Value::as_array)
                .map(|items| {
                    items
                        .iter()
                        .filter_map(|item| item.as_str().map(str::to_string))
                        .collect()
                })
                .unwrap_or_default();
            return Some(SystemProxy {
                host,
                port,
                username,
                password,
                exclusions,
            });
        }
        if Instant::now() >= deadline {
            return None;
        }
        thread::sleep(Duration::from_millis(25));
    }
}

fn system_proxy_environment(env: &HostEnv) -> Vec<(String, String)> {
    let config = read_system_proxy(&env.proxy_file);
    proxy::proxy_environment(config.as_ref())
}

fn apply_proxy_env(command: &mut Command, vars: &[(String, String)]) {
    for (key, value) in vars {
        command.env(key, value);
    }
}

fn available_ca_bundle(path: &Path) -> Option<String> {
    let metadata = fs::metadata(path).ok()?;
    if metadata.len() == 0 {
        return None;
    }
    let content = fs::read_to_string(path).ok()?;
    if content.trim().is_empty() {
        return None;
    }
    Some(path.to_string_lossy().to_string())
}

pub fn load_catalogue(
    env: &HostEnv,
    kind: &str,
    refresh: bool,
) -> Result<Vec<CataloguePackage>, String> {
    let cache_file = env
        .cache_dir
        .join(format!("brewui-gpui-catalogue-{kind}.json"));
    let legacy_file = env.cache_dir.join(format!("brewui-catalogue-{kind}.json"));
    let cached = fs::read_to_string(&cache_file)
        .or_else(|_| fs::read_to_string(&legacy_file))
        .ok()
        .and_then(|raw| serde_json::from_str::<CachedCatalogue>(&raw).ok());
    if !refresh && let Some(cached) = &cached {
        let age = now_millis().saturating_sub(cached.fetched_at);
        if age < 60 * 60 * 1000 {
            return Ok(cached.packages.clone());
        }
    }
    match fetch_catalogue(env, kind, cached.as_ref().and_then(|c| c.etag.as_deref())) {
        Ok(packages) => {
            let snapshot = CachedCatalogue {
                fetched_at: now_millis(),
                packages: packages.clone(),
                etag: None,
            };
            if let Ok(raw) = serde_json::to_string(&snapshot) {
                let _ = fs::write(&cache_file, raw);
            }
            Ok(packages)
        }
        Err(error) => {
            if let Some(cached) = cached {
                Ok(cached.packages)
            } else {
                Err(error)
            }
        }
    }
}

#[derive(Serialize, Deserialize)]
struct CachedDownloads {
    fetched_at: u64,
    counts: HashMap<String, u64>,
}

pub fn load_download_counts(env: &HostEnv, refresh: bool) -> Result<HashMap<String, u64>, String> {
    let cache_file = env.cache_dir.join("brewui-gpui-downloads-30d.json");
    let cached = fs::read_to_string(&cache_file)
        .ok()
        .and_then(|raw| serde_json::from_str::<CachedDownloads>(&raw).ok());
    if !refresh
        && let Some(cached) = &cached
        && now_millis().saturating_sub(cached.fetched_at) < 24 * 60 * 60 * 1000
    {
        return Ok(cached.counts.clone());
    }
    match fetch_download_counts(env) {
        Ok(counts) => {
            let snapshot = CachedDownloads {
                fetched_at: now_millis(),
                counts: counts.clone(),
            };
            if let Ok(raw) = serde_json::to_string(&snapshot) {
                let _ = fs::write(&cache_file, raw);
            }
            Ok(counts)
        }
        Err(error) => cached.map(|cached| cached.counts).ok_or(error),
    }
}

fn fetch_download_counts(env: &HostEnv) -> Result<HashMap<String, u64>, String> {
    let dates: Vec<String> = (1..=30).map(utc_date_days_ago).collect();
    let proxy_env = system_proxy_environment(env);
    let ca_args = proxy::curl_ca_args(available_ca_bundle(&env.ca_cert_file).as_deref());
    let mut counts = HashMap::new();
    let mut loaded_days = 0;
    for chunk in dates.chunks(6) {
        let snapshots = thread::scope(|scope| {
            let handles: Vec<_> = chunk
                .iter()
                .map(|date| scope.spawn(|| fetch_download_day(date, &proxy_env, &ca_args)))
                .collect();
            handles
                .into_iter()
                .filter_map(|handle| handle.join().ok().flatten())
                .collect::<Vec<_>>()
        });
        for snapshot in snapshots {
            loaded_days += 1;
            for (name, count) in snapshot {
                *counts.entry(name).or_insert(0) += count;
            }
        }
    }
    if loaded_days == 0 {
        Err("无法读取 Harmonybrew 30 天下载统计".to_string())
    } else {
        Ok(counts)
    }
}

fn fetch_download_day(
    date: &str,
    proxy_env: &[(String, String)],
    ca_args: &[String],
) -> Option<HashMap<String, u64>> {
    let mut command = Command::new("/usr/bin/curl");
    command.args([
        "-fsSL",
        "--connect-timeout",
        "5",
        "--max-time",
        "7",
        "--max-filesize",
        "8388608",
    ]);
    command.args(ca_args);
    command.arg(format!(
        "https://harmonybrew.atomgit.com/stats/stats-{date}.json"
    ));
    apply_proxy_env(&mut command, proxy_env);
    let output = command.output().ok()?;
    if !output.status.success() {
        return None;
    }
    let value: Value = serde_json::from_slice(&output.stdout).ok()?;
    let object = value.as_object()?;
    Some(
        object
            .iter()
            .filter_map(|(name, value)| value.as_u64().map(|count| (name.clone(), count)))
            .collect(),
    )
}

fn utc_date_days_ago(days_ago: u64) -> String {
    let days = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
        .div_euclid(86_400) as i64
        - days_ago as i64;
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let mut year = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = mp + if mp < 10 { 3 } else { -9 };
    if month <= 2 {
        year += 1;
    }
    format!("{year:04}{month:02}{day:02}")
}

fn fetch_catalogue(
    env: &HostEnv,
    kind: &str,
    etag: Option<&str>,
) -> Result<Vec<CataloguePackage>, String> {
    let url = format!("https://harmonybrew.atomgit.com/api/{kind}.jws.json");
    let mut cmd = Command::new("/usr/bin/curl");
    cmd.args([
        "-fsSL",
        "--connect-timeout",
        "8",
        "--max-time",
        "25",
        "--max-filesize",
        "33554432",
    ]);
    if let Some(etag) = etag {
        cmd.args(["-H", &format!("If-None-Match: {etag}")]);
    }
    let ca_args = proxy::curl_ca_args(available_ca_bundle(&env.ca_cert_file).as_deref());
    cmd.args(&ca_args);
    cmd.arg(&url);
    apply_proxy_env(&mut cmd, &system_proxy_environment(env));
    let output = cmd.output().map_err(|e| format!("无法启动 curl：{e}"))?;
    if !output.status.success() {
        let detail = String::from_utf8_lossy(&output.stderr);
        return Err(format!(
            "软件源目录请求失败：{}。若为企业代理环境，请在系统设置中安装企业网关 CA 证书后重试",
            detail.trim()
        ));
    }
    let text = String::from_utf8_lossy(&output.stdout);
    let envelope: Value =
        serde_json::from_str(&text).map_err(|e| format!("目录响应格式无效：{e}"))?;
    let payload_text = envelope
        .get("payload")
        .and_then(Value::as_str)
        .ok_or_else(|| "目录响应缺少 payload".to_string())?;
    let payload: Value =
        serde_json::from_str(payload_text).map_err(|e| format!("目录 payload 无效：{e}"))?;
    let items: Vec<Value> = if let Some(array) = payload.as_array() {
        array.clone()
    } else if let Some(object) = payload.as_object() {
        if kind == "cask" && object.is_empty() {
            Vec::new()
        } else {
            return Err("目录 payload 不是数组".to_string());
        }
    } else {
        return Err("目录 payload 无效".to_string());
    };
    let mut packages = Vec::new();
    for item in items {
        let name = if kind == "formula" {
            item.get("name")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string()
        } else {
            item.get("token")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string()
        };
        if name.is_empty() {
            continue;
        }
        let short = if kind == "formula" {
            item.get("full_name")
                .and_then(Value::as_str)
                .unwrap_or(&name)
        } else {
            item.get("full_token")
                .and_then(Value::as_str)
                .unwrap_or(&name)
        };
        let tap = str_of(&item, "tap");
        let full_name = if !tap.is_empty() && !short.contains('/') {
            format!("{tap}/{short}")
        } else {
            short.to_string()
        };
        let display_name = if kind == "formula" {
            match item.get("name") {
                Some(Value::Array(a)) => a
                    .first()
                    .and_then(Value::as_str)
                    .unwrap_or(&name)
                    .to_string(),
                _ => name.clone(),
            }
        } else {
            match item.get("name") {
                Some(Value::Array(a)) => a
                    .first()
                    .and_then(Value::as_str)
                    .unwrap_or(&name)
                    .to_string(),
                Some(Value::String(s)) => s.clone(),
                _ => name.clone(),
            }
        };
        let version = if kind == "formula" {
            item.get("versions")
                .and_then(|v| v.get("stable"))
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string()
        } else {
            str_of(&item, "version")
        };
        let mut aliases = if kind == "formula" {
            string_array(item.get("aliases"))
        } else {
            string_array(item.get("old_tokens"))
        };
        if kind == "formula" {
            aliases.extend(string_array(item.get("oldnames")));
        }
        let deps = if kind == "formula" {
            string_array(item.get("dependencies"))
        } else {
            let mut deps = Vec::new();
            if let Some(dep) = item.get("depends_on") {
                deps.extend(string_array(dep.get("formula")));
                deps.extend(string_array(dep.get("cask")));
            }
            deps
        };
        let ruby_path = str_of(&item, "ruby_source_path");
        let source_url = links::package_source_url(kind, &tap, &ruby_path).unwrap_or_default();
        packages.push(CataloguePackage {
            id: format!("{kind}:{full_name}"),
            kind: kind.to_string(),
            name,
            full_name,
            display_name,
            tap,
            desc: str_of(&item, "desc"),
            license: str_of(&item, "license"),
            homepage: str_of(&item, "homepage"),
            source_url,
            version,
            aliases,
            deps,
            installs_30d: 0,
        });
    }
    Ok(packages)
}

pub fn search_catalogue(packages: &[CataloguePackage], input: &str) -> Vec<CataloguePackage> {
    let query = input.trim().to_lowercase();
    let mut out: Vec<CataloguePackage> = packages
        .iter()
        .filter(|pkg| {
            query.is_empty()
                || pkg.full_name.to_lowercase().contains(&query)
                || pkg.display_name.to_lowercase().contains(&query)
                || pkg.desc.to_lowercase().contains(&query)
                || pkg
                    .aliases
                    .iter()
                    .any(|alias| alias.to_lowercase().contains(&query))
        })
        .cloned()
        .collect();
    out.sort_by(|a, b| {
        let an = a.name.to_lowercase();
        let bn = b.name.to_lowercase();
        let aeq = an == query;
        let beq = bn == query;
        if aeq != beq {
            return if aeq {
                std::cmp::Ordering::Less
            } else {
                std::cmp::Ordering::Greater
            };
        }
        let ast = an.starts_with(&query);
        let bst = bn.starts_with(&query);
        if ast != bst {
            return if ast {
                std::cmp::Ordering::Less
            } else {
                std::cmp::Ordering::Greater
            };
        }
        an.cmp(&bn)
    });
    out
}

pub fn short_name(id: &str) -> String {
    id.split('/').next_back().unwrap_or(id).to_string()
}

fn encode(value: &str) -> String {
    let mut out = String::new();
    for byte in value.bytes() {
        let keep = byte.is_ascii_alphanumeric() || matches!(byte, b'-' | b'_' | b'.' | b'~');
        if keep {
            out.push(byte as char);
        } else {
            out.push_str(&format!("%{byte:02X}"));
        }
    }
    out
}

fn str_of(value: &Value, key: &str) -> String {
    value
        .get(key)
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_string()
}

fn json_i64(value: Option<&Value>) -> i64 {
    match value {
        Some(Value::Number(number)) => number.as_i64().unwrap_or(0),
        Some(Value::String(text)) => text.parse::<i64>().unwrap_or(0),
        _ => 0,
    }
}

fn string_array(value: Option<&Value>) -> Vec<String> {
    value
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .filter_map(Value::as_str)
                .map(str::to_string)
                .collect()
        })
        .unwrap_or_default()
}

fn now_millis() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis() as u64)
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn desktop_catalogue_reads_uninstalled_and_outdated_formulae() {
        let ids = vec![
            "social4hyq/core/available-desktop".to_string(),
            "social4hyq/core/avalonia-openharmony".to_string(),
        ];
        let raw = r#"{
          "formulae": [
            {
              "name": "available-desktop",
              "full_name": "social4hyq/core/available-desktop",
              "tap": "social4hyq/core",
              "desc": "Available app",
              "license": "MIT",
              "homepage": "https://example.com",
              "versions": {"stable": "1.2.0"},
              "revision": 2,
              "installed": [],
              "outdated": false,
              "deprecated": false,
              "dependencies": ["ohos-app"]
            },
            {
              "name": "avalonia-openharmony",
              "full_name": "social4hyq/core/avalonia-openharmony",
              "tap": "social4hyq/core",
              "desc": "Counter sample",
              "versions": {"stable": "12.2.2"},
              "revision": 0,
              "installed": [{"version": "12.2.1"}],
              "outdated": true,
              "deprecated": false,
              "dependencies": []
            },
            {
              "name": "wget",
              "full_name": "homebrew/core/wget",
              "versions": {"stable": "1.0"},
              "installed": []
            }
          ]
        }"#;
        let apps = parse_desktop_catalogue(raw, &ids).unwrap();
        assert_eq!(apps.len(), 2);
        assert!(!apps[0].formula_installed);
        assert_eq!(apps[0].catalogue_version, "1.2.0_2");
        assert_eq!(apps[0].state, "unavailable");
        assert!(apps[1].formula_installed);
        assert!(apps[1].formula_outdated);
        assert_eq!(apps[1].formula_version, "12.2.1");
        assert_eq!(apps[1].catalogue_version, "12.2.2");
    }

    #[test]
    fn desktop_catalogue_rejects_invalid_json() {
        assert!(parse_desktop_catalogue("not json", &[]).is_err());
    }

    #[test]
    fn sideload_catalogue_reads_website_index() {
        let raw = r#"{
          "schema_version": 1,
          "generated_at": "2026-12-24T08:49:30Z",
          "apps": [
            {
              "available": true,
              "formula": "brewui-desktop",
              "name": "BrewUI",
              "description": "Homebrew GUI",
              "version": "0.4.0",
              "version_code": 4004,
              "bundle_id": "com.social4hyq.brewui",
              "size": 9674396,
              "sha256": "abc123",
              "detail_url": "apps/brewui-desktop.html",
              "atomgit_url": "https://atomgit.com/social4hyq/homebrew-core/releases/download/brewui-desktop-v0.4.0-r45/brewui-desktop-0.4.0.app",
              "github_url": "https://github.com/social4hyq/homebrew-core/releases/download/brewui-desktop-v0.4.0/brewui-desktop-0.4.0-app.tar.xz",
              "published_at": "2026-12-23T16:06:23Z",
              "version_published_at": "2026-12-12T06:37:09Z",
              "download_count": 42,
              "features": ["Homebrew GUI", "Desktop apps"]
            }
          ]
        }"#;
        let apps = parse_sideload_catalogue(raw).unwrap();
        assert_eq!(apps.len(), 1);
        let app = &apps[0];
        assert!(app.available);
        assert_eq!(app.formula, "brewui-desktop");
        assert_eq!(app.name, "BrewUI");
        assert_eq!(app.version_code, 4004);
        assert_eq!(app.size, 9_674_396);
        assert_eq!(app.published_at, "2026-12-23T16:06:23Z");
        assert_eq!(app.version_published_at, "2026-12-12T06:37:09Z");
        assert_eq!(app.download_count, Some(42));
        assert_eq!(
            app.detail_url,
            "https://hybrora.com/hmapp/apps/brewui-desktop.html"
        );
        assert!(app.download_url.ends_with(".app"));
        assert!(app.mirror_url.ends_with(".tar.xz"));
        assert_eq!(app.features, vec!["Homebrew GUI", "Desktop apps"]);
    }

    #[test]
    fn sideload_catalogue_rejects_unknown_schema() {
        assert!(parse_sideload_catalogue(r#"{"schema_version":2,"apps":[]}"#).is_err());
        assert!(parse_sideload_catalogue("not json").is_err());
    }

    #[test]
    fn sideload_catalogue_falls_back_version_date_and_reads_optional_counts() {
        let raw = r#"{
          "schema_version": 1,
          "apps": [
            {
              "formula": "demo-desktop",
              "published_at": "2026-12-23T16:06:23Z"
            }
          ]
        }"#;
        let apps = parse_sideload_catalogue(raw).unwrap();
        assert_eq!(apps[0].version_published_at, "2026-12-23T16:06:23Z");
        assert_eq!(apps[0].download_count, None);
        let counts = parse_download_stats(
            r#"{"apps":{"demo-desktop":{"total":17,"atomgit":15,"github":2},"zero":{"total":0}}}"#,
        );
        assert_eq!(counts.get("demo-desktop"), Some(&17));
        assert_eq!(counts.get("zero"), Some(&0));
        assert!(parse_download_stats("not json").is_empty());
    }
}
