use crate::common::{get_paths, Paths};
use ed25519_dalek::{Signature, Verifier, VerifyingKey};
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::fs::{self, File, OpenOptions};
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::fs::{symlink, PermissionsExt};
use std::os::unix::net::UnixStream;
use std::path::{Component, Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

#[derive(Clone, Debug)]
pub struct ProviderPaths {
    pub private_root: PathBuf,
    pub exec_root: PathBuf,
    pub shared_root: PathBuf,
    pub user_units: PathBuf,
    pub wants_dir: PathBuf,
    pub home: PathBuf,
    pub sock_addr: String,
}

impl ProviderPaths {
    pub fn from_paths(paths: &Paths) -> Self {
        let private_root = std::env::var("HARBOR_PROVIDER_PRIVATE")
            .ok()
            .filter(|s| !s.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| paths.state_dir.join("providers"));
        let exec_root = std::env::var("HARBOR_PROVIDER_EXEC_ROOT")
            .ok()
            .filter(|s| !s.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| paths.home.join(".local/share/harbor/providers"));
        let shared_root = std::env::var("HARBOR_PROVIDER_SHARED")
            .ok()
            .filter(|s| !s.is_empty())
            .map(PathBuf::from)
            .unwrap_or_else(|| paths.config_home.join("harbor"));
        Self {
            private_root,
            exec_root,
            shared_root,
            user_units: paths.user_units.clone(),
            wants_dir: paths.wants_dir.clone(),
            home: paths.home.clone(),
            sock_addr: paths.sock_addr.clone(),
        }
    }

    pub fn inbox_dir(&self, id: &str) -> PathBuf {
        self.shared_root.join("inbox").join(id)
    }

    pub fn outbox_dir(&self, id: &str) -> PathBuf {
        self.shared_root.join("outbox").join(id)
    }

    pub fn priv_dir(&self, id: &str) -> PathBuf {
        self.private_root.join(id)
    }

    pub fn exec_dir(&self, id: &str) -> PathBuf {
        self.exec_root.join(id)
    }

    pub fn trust_path(&self, id: &str) -> PathBuf {
        self.priv_dir(id).join("trust.json")
    }
}

fn now_unix() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0)
}

fn ensure_private_dir(path: &Path) -> Result<(), String> {
    fs::create_dir_all(path).map_err(|e| format!("mkdir {}: {e}", path.display()))?;
    let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o700));
    Ok(())
}

fn ensure_shared_dir(path: &Path) -> Result<(), String> {
    fs::create_dir_all(path).map_err(|e| format!("mkdir {}: {e}", path.display()))?;
    let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o775));
    Ok(())
}

fn write_atomic(path: &Path, bytes: &[u8], mode: u32) -> Result<(), String> {
    if let Some(parent) = path.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("mkdir {}: {e}", parent.display()))?;
    }
    let tmp = path.with_extension("tmp");
    {
        let mut f = OpenOptions::new()
            .create(true)
            .write(true)
            .truncate(true)
            .open(&tmp)
            .map_err(|e| format!("open {}: {e}", tmp.display()))?;
        f.write_all(bytes)
            .map_err(|e| format!("write {}: {e}", tmp.display()))?;
        let _ = f.sync_all();
    }
    let _ = fs::set_permissions(&tmp, fs::Permissions::from_mode(mode));
    fs::rename(&tmp, path).map_err(|e| format!("rename {}: {e}", path.display()))?;
    Ok(())
}

pub fn valid_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 128
        && id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-' || c == '_')
        && !id.starts_with('.')
        && !id.contains("..")
}

fn safe_rel_path(rel: &str) -> Result<PathBuf, String> {
    let p = Path::new(rel);
    if p.is_absolute() {
        return Err(format!("path must be relative: {rel}"));
    }
    let mut out = PathBuf::new();
    for comp in p.components() {
        match comp {
            Component::Normal(c) => out.push(c),
            Component::CurDir => {}
            _ => return Err(format!("invalid path component in {rel}")),
        }
    }
    if out.as_os_str().is_empty() {
        return Err(format!("empty relative path: {rel}"));
    }
    Ok(out)
}

/// Deterministic canonical JSON (sorted object keys, compact) for manifest signing.
pub fn canonical_json(val: &Value) -> String {
    match val {
        Value::Object(map) => {
            let sorted: BTreeMap<&String, &Value> = map.iter().collect();
            let mut out = String::from("{");
            for (i, (k, v)) in sorted.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                out.push_str(&serde_json::to_string(k).unwrap_or_default());
                out.push(':');
                out.push_str(&canonical_json(v));
            }
            out.push('}');
            out
        }
        Value::Array(arr) => {
            let mut out = String::from("[");
            for (i, v) in arr.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                out.push_str(&canonical_json(v));
            }
            out.push(']');
            out
        }
        _ => serde_json::to_string(val).unwrap_or_default(),
    }
}

pub fn verify_ed25519(pubkey_hex: &str, msg: &[u8], sig_hex: &str) -> Result<(), String> {
    let pk_bytes = hex::decode(pubkey_hex.trim()).map_err(|e| format!("bad pubkey hex: {e}"))?;
    let pk_arr: [u8; 32] = pk_bytes
        .try_into()
        .map_err(|_| "pubkey must be 32 bytes".to_string())?;
    let vk = VerifyingKey::from_bytes(&pk_arr).map_err(|e| format!("invalid pubkey: {e}"))?;

    let sig_bytes = hex::decode(sig_hex.trim()).map_err(|e| format!("bad sig hex: {e}"))?;
    let sig_arr: [u8; 64] = sig_bytes
        .try_into()
        .map_err(|_| "signature must be 64 bytes".to_string())?;
    let sig = Signature::from_bytes(&sig_arr);
    vk.verify(msg, &sig)
        .map_err(|e| format!("signature verification failed: {e}"))
}

fn sha256_file(path: &Path) -> Result<(String, u64), String> {
    let mut f = File::open(path).map_err(|e| format!("open {}: {e}", path.display()))?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 65536];
    let mut total = 0u64;
    loop {
        let n = f
            .read(&mut buf)
            .map_err(|e| format!("read {}: {e}", path.display()))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
        total += n as u64;
    }
    Ok((hex::encode(hasher.finalize()), total))
}

fn copy_and_verify(src: &Path, dst: &Path, expected_sha: &str, expected_size: u64, mode: u32) -> Result<(), String> {
    if let Some(parent) = dst.parent() {
        fs::create_dir_all(parent).map_err(|e| format!("mkdir {}: {e}", parent.display()))?;
    }
    let mut fin = File::open(src).map_err(|e| format!("open {}: {e}", src.display()))?;
    let mut fout = OpenOptions::new()
        .create(true)
        .write(true)
        .truncate(true)
        .open(dst)
        .map_err(|e| format!("create {}: {e}", dst.display()))?;
    let mut hasher = Sha256::new();
    let mut buf = [0u8; 65536];
    let mut total = 0u64;
    loop {
        let n = fin
            .read(&mut buf)
            .map_err(|e| format!("read {}: {e}", src.display()))?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
        fout.write_all(&buf[..n])
            .map_err(|e| format!("write {}: {e}", dst.display()))?;
        total += n as u64;
    }
    let _ = fout.sync_all();
    drop(fout);
    let actual_sha = hex::encode(hasher.finalize());
    if total != expected_size || actual_sha != expected_sha.to_lowercase() {
        let _ = fs::remove_file(dst);
        return Err(format!(
            "checksum mismatch for {}: got size={total} sha={actual_sha}, expected size={expected_size} sha={expected_sha}",
            src.display()
        ));
    }
    fs::set_permissions(dst, fs::Permissions::from_mode(mode))
        .map_err(|e| format!("chmod {}: {e}", dst.display()))?;
    // Re-verify destination after chmod to guard against TOCTOU on shared fs.
    let (recheck_sha, recheck_size) = sha256_file(dst)?;
    if recheck_size != expected_size || recheck_sha != expected_sha.to_lowercase() {
        let _ = fs::remove_file(dst);
        return Err(format!("post-copy verification failed for {}", dst.display()));
    }
    Ok(())
}

fn expand_vars(s: &str, vars: &BTreeMap<&str, String>) -> Result<String, String> {
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    while let Some(start) = rest.find("${") {
        out.push_str(&rest[..start]);
        let after = &rest[start + 2..];
        let Some(end) = after.find('}') else {
            return Err(format!("unclosed variable in {s}"));
        };
        let key = &after[..end];
        let Some(val) = vars.get(key) else {
            return Err(format!("disallowed variable ${{{key}}}"));
        };
        out.push_str(val);
        rest = &after[end + 1..];
    }
    out.push_str(rest);
    Ok(out)
}

fn write_status(pp: &ProviderPaths, id: &str, phase: &str, version: &str, seq: u64, error: Option<&str>) {
    let outbox = pp.outbox_dir(id);
    let _ = ensure_shared_dir(&outbox);
    let doc = json!({
        "schema": "harbor-provider-status/v1",
        "provider_id": id,
        "phase": phase,
        "active_version": version,
        "seq": seq,
        "error": error,
        "updated_at": now_unix(),
    });
    let _ = write_atomic(&outbox.join("status.json"), format!("{doc}\n").as_bytes(), 0o664);
}

fn read_trust(pp: &ProviderPaths, id: &str) -> Result<Value, String> {
    let raw = fs::read_to_string(pp.trust_path(id))
        .map_err(|e| format!("provider {id} not paired: {e}"))?;
    serde_json::from_str(&raw).map_err(|e| format!("invalid trust.json for {id}: {e}"))
}

fn write_trust(pp: &ProviderPaths, id: &str, trust: &Value) -> Result<(), String> {
    ensure_private_dir(&pp.priv_dir(id))?;
    write_atomic(&pp.trust_path(id), format!("{trust}\n").as_bytes(), 0o600)
}

pub fn pair_provider(pp: &ProviderPaths, id: &str, pubkey_hex: &str, token_sha256: Option<&str>) -> Result<Value, String> {
    if !valid_id(id) {
        return Err(format!("invalid provider_id: {id}"));
    }
    let pk_bytes = hex::decode(pubkey_hex.trim()).map_err(|e| format!("bad pubkey hex: {e}"))?;
    if pk_bytes.len() != 32 {
        return Err("pubkey must be 32 bytes hex".to_string());
    }
    ensure_private_dir(&pp.priv_dir(id))?;
    ensure_private_dir(&pp.priv_dir(id).join("state"))?;
    ensure_private_dir(&pp.priv_dir(id).join("xdg/state"))?;
    ensure_private_dir(&pp.priv_dir(id).join("xdg/runtime"))?;
    ensure_private_dir(&pp.priv_dir(id).join("xdg/cache"))?;
    ensure_shared_dir(&pp.exec_dir(id).join("versions"))?;
    ensure_shared_dir(&pp.inbox_dir(id))?;
    ensure_shared_dir(&pp.outbox_dir(id))?;

    let existing_floor = read_trust(pp, id)
        .ok()
        .and_then(|v| v.get("seq_floor").and_then(|x| x.as_u64()))
        .unwrap_or(0);
    let trust = json!({
        "provider_id": id,
        "pubkey_hex": pubkey_hex.trim().to_lowercase(),
        "token_sha256": token_sha256.unwrap_or(""),
        "seq_floor": existing_floor,
        "paired_at": now_unix(),
    });
    write_trust(pp, id, &trust)?;
    write_status(pp, id, "paired", "", existing_floor, None);
    Ok(trust)
}

fn unit_name_for(id: &str, svc: &str) -> String {
    format!("provider.{id}.{svc}.service")
}

fn swap_symlink(link: &Path, target: &Path) -> Result<(), String> {
    let tmp = link.with_extension("lnk.tmp");
    let _ = fs::remove_file(&tmp);
    symlink(target, &tmp).map_err(|e| format!("symlink {}: {e}", tmp.display()))?;
    fs::rename(&tmp, link).map_err(|e| format!("rename symlink {}: {e}", link.display()))?;
    Ok(())
}

fn generate_units_for_version(
    pp: &ProviderPaths,
    id: &str,
    ver_dir: &Path,
    manifest: &Value,
) -> Result<(Vec<String>, Vec<String>), String> {
    ensure_shared_dir(&pp.user_units)?;
    ensure_shared_dir(&pp.wants_dir)?;

    let exec_dir = pp.exec_dir(id);
    let priv_dir = pp.priv_dir(id);
    let outbox = pp.outbox_dir(id);

    let mut vars = BTreeMap::new();
    vars.insert("PROVIDER_ROOT", exec_dir.to_string_lossy().to_string());
    vars.insert("PROVIDER_VERSION_ROOT", ver_dir.to_string_lossy().to_string());
    vars.insert("STATE", priv_dir.join("state").to_string_lossy().to_string());
    vars.insert("XDG_STATE", priv_dir.join("xdg/state").to_string_lossy().to_string());
    vars.insert("XDG_RUNTIME", priv_dir.join("xdg/runtime").to_string_lossy().to_string());
    vars.insert("XDG_CACHE", priv_dir.join("xdg/cache").to_string_lossy().to_string());
    vars.insert("USER_HOME", pp.home.to_string_lossy().to_string());
    vars.insert("OUTBOX", outbox.to_string_lossy().to_string());

    let services = manifest
        .get("services")
        .and_then(|v| v.as_array())
        .ok_or_else(|| "manifest missing services array".to_string())?;

    let mut all_units = Vec::new();
    let mut start_units = Vec::new();
    let mut generated = Vec::new();

    for svc in services {
        let sname = svc
            .get("name")
            .and_then(|v| v.as_str())
            .ok_or_else(|| "service missing name".to_string())?;
        if !valid_id(sname) && !sname.ends_with('@') {
            return Err(format!("invalid service name: {sname}"));
        }
        if svc.get("template").and_then(|v| v.as_bool()).unwrap_or(false) {
            // Template units (e.g. holder@) are instantiated on demand; skip static wants.
            continue;
        }
        let exec_arr = svc
            .get("exec")
            .and_then(|v| v.as_array())
            .ok_or_else(|| format!("service {sname} missing exec"))?;
        if exec_arr.is_empty() {
            return Err(format!("service {sname} empty exec"));
        }
        let mut expanded_exec = Vec::with_capacity(exec_arr.len());
        for arg in exec_arr {
            let raw = arg
                .as_str()
                .ok_or_else(|| format!("service {sname} non-string exec arg"))?;
            expanded_exec.push(expand_vars(raw, &vars)?);
        }
        // Security boundary: exec[0] must resolve strictly inside PROVIDER_ROOT or PROVIDER_VERSION_ROOT.
        let exec0 = Path::new(&expanded_exec[0]);
        if !exec0.starts_with(&exec_dir) && !exec0.starts_with(ver_dir) {
            return Err(format!(
                "service {sname} exec[0] escapes provider root: {}",
                exec0.display()
            ));
        }

        let restart = svc
            .get("restart")
            .and_then(|v| v.as_str())
            .unwrap_or("on-failure");
        let restart_sec = svc
            .get("restart_sec")
            .and_then(|v| v.as_u64())
            .unwrap_or(1);
        let run_at_load = svc
            .get("run_at_load")
            .and_then(|v| v.as_bool())
            .unwrap_or(true);

        let mut unit_text = format!(
            "[Unit]\nDescription=Harbor provider {id} ({sname})\n\n[Install]\nWantedBy=default.target\n\n[Service]\nType=simple\n"
        );
        let quoted_exec: Vec<String> = expanded_exec
            .iter()
            .map(|a| format!("\"{}\"", a.replace('\\', "\\\\").replace('"', "\\\"")))
            .collect();
        unit_text.push_str(&format!("ExecStart={}\n", quoted_exec.join(" ")));
        unit_text.push_str(&format!("Restart={restart}\nRestartSec={restart_sec}\n"));
        if let Some(env_obj) = svc.get("env").and_then(|v| v.as_object()) {
            for (k, v) in env_obj {
                if let Some(vs) = v.as_str() {
                    let ev = expand_vars(vs, &vars)?;
                    unit_text.push_str(&format!("Environment=\"{k}={ev}\"\n"));
                }
            }
        }

        let uname = unit_name_for(id, sname);
        generated.push((uname.clone(), unit_text, run_at_load));
    }

    for (uname, unit_text, run_at_load) in generated {
        let unit_path = pp.user_units.join(&uname);
        write_atomic(&unit_path, unit_text.as_bytes(), 0o644)?;
        let wants_link = pp.wants_dir.join(&uname);
        if run_at_load {
            swap_symlink(&wants_link, &unit_path)?;
            start_units.push(uname.clone());
        } else {
            let _ = fs::remove_file(&wants_link);
        }
        all_units.push(uname);
    }

    Ok((all_units, start_units))
}

/// Process a single `ready-<seq>` staging directory for `id`.
pub fn process_ready_dir(pp: &ProviderPaths, id: &str, ready_dir: &Path) -> Result<Value, String> {
    let mut trust = read_trust(pp, id)?;
    let pubkey_hex = trust
        .get("pubkey_hex")
        .and_then(|v| v.as_str())
        .ok_or_else(|| "trust.json missing pubkey_hex".to_string())?
        .to_string();
    let seq_floor = trust.get("seq_floor").and_then(|v| v.as_u64()).unwrap_or(0);

    let manifest_raw = fs::read_to_string(ready_dir.join("manifest.json"))
        .map_err(|e| format!("read manifest.json: {e}"))?;
    let sig_raw = fs::read_to_string(ready_dir.join("manifest.sig"))
        .map_err(|e| format!("read manifest.sig: {e}"))?;
    let manifest: Value =
        serde_json::from_str(&manifest_raw).map_err(|e| format!("parse manifest.json: {e}"))?;

    let canon = canonical_json(&manifest);
    verify_ed25519(&pubkey_hex, canon.as_bytes(), &sig_raw)?;

    if manifest.get("schema").and_then(|v| v.as_str()) != Some("harbor-provider/v1") {
        return Err("unsupported manifest schema".to_string());
    }
    if manifest.get("provider_id").and_then(|v| v.as_str()) != Some(id) {
        return Err("manifest provider_id mismatch".to_string());
    }
    let seq = manifest
        .get("seq")
        .and_then(|v| v.as_u64())
        .ok_or_else(|| "manifest missing seq".to_string())?;
    if seq <= seq_floor {
        return Err(format!("seq {seq} <= seq_floor {seq_floor} (anti-rollback)"));
    }
    let version = manifest
        .get("version")
        .and_then(|v| v.as_str())
        .filter(|v| valid_id(v))
        .ok_or_else(|| "invalid manifest version".to_string())?
        .to_string();

    let mut manifest_hasher = Sha256::new();
    manifest_hasher.update(canon.as_bytes());
    let sha8 = hex::encode(manifest_hasher.finalize())[..8].to_string();
    let ver_name = format!("{version}-{sha8}");
    let exec_dir = pp.exec_dir(id);
    let versions_dir = exec_dir.join("versions");
    ensure_shared_dir(&versions_dir)?;
    let tmp_ver = versions_dir.join(format!("{ver_name}.tmp"));
    let final_ver = versions_dir.join(&ver_name);
    let _ = fs::remove_dir_all(&tmp_ver);
    ensure_shared_dir(&tmp_ver)?;

    let files = manifest
        .get("files")
        .and_then(|v| v.as_array())
        .ok_or_else(|| "manifest missing files array".to_string())?;
    let payload_root = ready_dir.join("payload");
    for f in files {
        let rel = f
            .get("path")
            .and_then(|v| v.as_str())
            .ok_or_else(|| "file missing path".to_string())?;
        let rel_path = safe_rel_path(rel)?;
        let expected_sha = f
            .get("sha256")
            .and_then(|v| v.as_str())
            .ok_or_else(|| format!("file {rel} missing sha256"))?;
        let expected_size = f
            .get("size")
            .and_then(|v| v.as_u64())
            .ok_or_else(|| format!("file {rel} missing size"))?;
        let mode_str = f.get("mode").and_then(|v| v.as_str()).unwrap_or("0755");
        let mode = u32::from_str_radix(mode_str.trim_start_matches('0'), 8).unwrap_or(0o755);

        let src = payload_root.join(&rel_path);
        let dst = tmp_ver.join(&rel_path);
        copy_and_verify(&src, &dst, expected_sha, expected_size, mode)?;
    }

    write_atomic(&tmp_ver.join("manifest.json"), canon.as_bytes(), 0o644)?;
    if final_ver.exists() {
        let _ = fs::remove_dir_all(&final_ver);
    }
    fs::rename(&tmp_ver, &final_ver)
        .map_err(|e| format!("activate version {}: {e}", final_ver.display()))?;

    let current_link = exec_dir.join("current");
    let previous_link = exec_dir.join("previous");
    if let Ok(old_target) = fs::read_link(&current_link) {
        if old_target != final_ver {
            let _ = swap_symlink(&previous_link, &old_target);
        }
    }
    swap_symlink(&current_link, &final_ver)?;

    let (all_units, start_units) = generate_units_for_version(pp, id, &final_ver, &manifest)?;

    if let Some(obj) = trust.as_object_mut() {
        obj.insert("seq_floor".to_string(), json!(seq));
        obj.insert("active_version".to_string(), json!(ver_name));
    }
    write_trust(pp, id, &trust)?;
    write_status(pp, id, "staged", &ver_name, seq, None);

    let _ = fs::remove_dir_all(ready_dir);

    Ok(json!({
        "provider_id": id,
        "version": ver_name,
        "seq": seq,
        "units": all_units,
        "start_units": start_units,
    }))
}

pub fn scan_provider(pp: &ProviderPaths, id: &str) -> Result<Option<Value>, String> {
    let inbox = pp.inbox_dir(id);
    if !inbox.is_dir() {
        return Ok(None);
    }
    let mut ready_dirs: Vec<(u64, PathBuf)> = Vec::new();
    for entry in fs::read_dir(&inbox).map_err(|e| format!("readdir {}: {e}", inbox.display()))? {
        let Ok(entry) = entry else { continue };
        let name = entry.file_name().to_string_lossy().to_string();
        if let Some(seq_str) = name.strip_prefix("ready-") {
            if let Ok(seq) = seq_str.parse::<u64>() {
                if entry.path().is_dir() {
                    ready_dirs.push((seq, entry.path()));
                }
            }
        }
    }
    ready_dirs.sort_by_key(|(seq, _)| *seq);
    let mut last = None;
    for (seq, path) in ready_dirs {
        match process_ready_dir(pp, id, &path) {
            Ok(v) => last = Some(v),
            Err(err) => {
                write_status(pp, id, "rejected", "", seq, Some(&err));
                let rejected = inbox.join(format!("rejected-{seq}-{}", now_unix()));
                let _ = fs::rename(&path, rejected);
                return Err(err);
            }
        }
    }
    Ok(last)
}

pub fn list_providers(pp: &ProviderPaths) -> Vec<Value> {
    let mut out = Vec::new();
    let Ok(entries) = fs::read_dir(&pp.private_root) else {
        return out;
    };
    for entry in entries.flatten() {
        if !entry.path().is_dir() {
            continue;
        }
        let id = entry.file_name().to_string_lossy().to_string();
        let trust = read_trust(pp, &id).ok();
        let status = fs::read_to_string(pp.outbox_dir(&id).join("status.json"))
            .ok()
            .and_then(|s| serde_json::from_str::<Value>(&s).ok());
        let current = fs::read_link(pp.exec_dir(&id).join("current"))
            .ok()
            .and_then(|p| p.file_name().map(|n| n.to_string_lossy().to_string()));
        let previous = fs::read_link(pp.exec_dir(&id).join("previous"))
            .ok()
            .and_then(|p| p.file_name().map(|n| n.to_string_lossy().to_string()));
        out.push(json!({
            "provider_id": id,
            "current": current,
            "previous": previous,
            "seq_floor": trust.as_ref().and_then(|t| t.get("seq_floor")).cloned().unwrap_or(json!(0)),
            "status": status,
        }));
    }
    out
}

pub fn rollback_provider(pp: &ProviderPaths, id: &str) -> Result<Value, String> {
    if !valid_id(id) {
        return Err(format!("invalid provider_id: {id}"));
    }
    let exec_dir = pp.exec_dir(id);
    let current_link = exec_dir.join("current");
    let previous_link = exec_dir.join("previous");
    let prev_target = fs::read_link(&previous_link)
        .map_err(|_| format!("provider {id} has no previous version to rollback to"))?;
    if !prev_target.is_dir() {
        return Err(format!("previous version missing: {}", prev_target.display()));
    }
    let cur_target = fs::read_link(&current_link).ok();
    let manifest_raw = fs::read_to_string(prev_target.join("manifest.json"))
        .map_err(|e| format!("read previous manifest: {e}"))?;
    let manifest: Value = serde_json::from_str(&manifest_raw)
        .map_err(|e| format!("parse previous manifest: {e}"))?;

    swap_symlink(&current_link, &prev_target)?;
    if let Some(cur) = cur_target {
        if cur != prev_target {
            let _ = swap_symlink(&previous_link, &cur);
        }
    }
    let (all_units, start_units) = generate_units_for_version(pp, id, &prev_target, &manifest)?;
    let ver_name = prev_target
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_default();
    let seq_floor = read_trust(pp, id)
        .ok()
        .and_then(|t| t.get("seq_floor").and_then(|v| v.as_u64()))
        .unwrap_or(0);
    write_status(pp, id, "rolled_back", &ver_name, seq_floor, None);
    Ok(json!({
        "provider_id": id,
        "version": ver_name,
        "units": all_units,
        "start_units": start_units,
    }))
}

pub fn provider_unit_names(pp: &ProviderPaths, id: &str) -> Vec<String> {
    let prefix = format!("provider.{id}.");
    let mut names = Vec::new();
    if let Ok(entries) = fs::read_dir(&pp.user_units) {
        for entry in entries.flatten() {
            let n = entry.file_name().to_string_lossy().to_string();
            if n.starts_with(&prefix) && n.ends_with(".service") {
                names.push(n);
            }
        }
    }
    names.sort();
    names
}

pub fn cleanup_provider_files(pp: &ProviderPaths, id: &str, purge: bool) -> Result<(), String> {
    for uname in provider_unit_names(pp, id) {
        let _ = fs::remove_file(pp.wants_dir.join(&uname));
        let _ = fs::remove_file(pp.user_units.join(&uname));
    }
    let _ = fs::remove_dir_all(pp.exec_dir(id));
    if purge {
        let _ = fs::remove_dir_all(pp.priv_dir(id));
        let _ = fs::remove_dir_all(pp.inbox_dir(id));
        let _ = fs::remove_dir_all(pp.outbox_dir(id));
    } else {
        write_status(pp, id, "uninstalled", "", 0, None);
    }
    Ok(())
}

fn connect_abstract_and_send(sock_addr: &str, req: &Value) -> Result<Value, String> {
    use std::os::unix::io::FromRawFd;
    let bytes = sock_addr.as_bytes();
    let stream = unsafe {
        let fd = libc::socket(libc::AF_UNIX, libc::SOCK_STREAM | libc::SOCK_CLOEXEC, 0);
        if fd < 0 {
            return Err(format!("socket: {}", std::io::Error::last_os_error()));
        }
        let mut addr: libc::sockaddr_un = std::mem::zeroed();
        addr.sun_family = libc::AF_UNIX as libc::sa_family_t;
        if bytes.len() > addr.sun_path.len() {
            libc::close(fd);
            return Err("socket name too long".to_string());
        }
        std::ptr::copy_nonoverlapping(
            bytes.as_ptr() as *const libc::c_char,
            addr.sun_path.as_mut_ptr() as *mut libc::c_char,
            bytes.len(),
        );
        let addr_len = (std::mem::offset_of!(libc::sockaddr_un, sun_path) + bytes.len())
            as libc::socklen_t;
        if libc::connect(fd, &addr as *const libc::sockaddr_un as *const libc::sockaddr, addr_len) != 0 {
            let err = std::io::Error::last_os_error();
            libc::close(fd);
            return Err(format!("connect daemon: {err}"));
        }
        UnixStream::from_raw_fd(fd)
    };
    let _ = stream.set_read_timeout(Some(Duration::from_secs(10)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(5)));
    let mut writer = stream.try_clone().map_err(|e| format!("clone: {e}"))?;
    let line = format!("{req}\n");
    writer.write_all(line.as_bytes()).map_err(|e| format!("write: {e}"))?;
    let _ = writer.flush();
    let mut reader = BufReader::new(stream);
    let mut resp = String::new();
    reader.read_line(&mut resp).map_err(|e| format!("read: {e}"))?;
    serde_json::from_str(resp.trim()).map_err(|e| format!("parse response: {e}"))
}

pub fn main(argv: &[String]) -> i32 {
    let paths = get_paths();
    let pp = ProviderPaths::from_paths(&paths);
    let cmd = argv.first().map(|s| s.as_str()).unwrap_or("list");
    match cmd {
        "pair" => {
            let Some(id) = argv.get(1) else {
                eprintln!("usage: provider pair <id> --pubkey <hex> [--token-sha256 <hex>]");
                return 2;
            };
            let mut pubkey = "";
            let mut token_sha = None;
            let mut i = 2;
            while i < argv.len() {
                match argv[i].as_str() {
                    "--pubkey" if i + 1 < argv.len() => {
                        pubkey = &argv[i + 1];
                        i += 2;
                    }
                    "--token-sha256" if i + 1 < argv.len() => {
                        token_sha = Some(argv[i + 1].as_str());
                        i += 2;
                    }
                    _ => i += 1,
                }
            }
            match pair_provider(&pp, id, pubkey, token_sha) {
                Ok(v) => {
                    println!("{v}");
                    0
                }
                Err(e) => {
                    eprintln!("provider pair: {e}");
                    1
                }
            }
        }
        "kick" => {
            let Some(id) = argv.get(1) else {
                eprintln!("usage: provider kick <id>");
                return 2;
            };
            match connect_abstract_and_send(&pp.sock_addr, &json!({"cmd": "provider-kick", "provider_id": id})) {
                Ok(v) => {
                    println!("{v}");
                    if v.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) { 0 } else { 1 }
                }
                Err(e) => {
                    eprintln!("provider kick: {e}");
                    1
                }
            }
        }
        "list" => {
            let list = list_providers(&pp);
            if argv.iter().any(|a| a == "--json") {
                println!("{}", json!({"ok": true, "providers": list}));
            } else {
                for item in list {
                    println!("{item}");
                }
            }
            0
        }
        "status" => {
            let Some(id) = argv.get(1) else {
                eprintln!("usage: provider status <id>");
                return 2;
            };
            let status_path = pp.outbox_dir(id).join("status.json");
            match fs::read_to_string(&status_path) {
                Ok(s) => {
                    print!("{s}");
                    0
                }
                Err(e) => {
                    eprintln!("provider status: {e}");
                    1
                }
            }
        }
        "rollback" => {
            let Some(id) = argv.get(1) else {
                eprintln!("usage: provider rollback <id>");
                return 2;
            };
            match connect_abstract_and_send(&pp.sock_addr, &json!({"cmd": "provider-rollback", "provider_id": id})) {
                Ok(v) => {
                    println!("{v}");
                    if v.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) { 0 } else { 1 }
                }
                Err(e) => {
                    eprintln!("provider rollback: {e}");
                    1
                }
            }
        }
        "disable" => {
            let Some(id) = argv.get(1) else {
                eprintln!("usage: provider disable <id>");
                return 2;
            };
            match connect_abstract_and_send(&pp.sock_addr, &json!({"cmd": "provider-disable", "provider_id": id})) {
                Ok(v) => {
                    println!("{v}");
                    if v.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) { 0 } else { 1 }
                }
                Err(e) => {
                    eprintln!("provider disable: {e}");
                    1
                }
            }
        }
        "uninstall" => {
            let Some(id) = argv.get(1) else {
                eprintln!("usage: provider uninstall <id> [--purge]");
                return 2;
            };
            let purge = argv.iter().any(|a| a == "--purge");
            match connect_abstract_and_send(&pp.sock_addr, &json!({"cmd": "provider-uninstall", "provider_id": id, "purge": purge})) {
                Ok(v) => {
                    println!("{v}");
                    if v.get("ok").and_then(|x| x.as_bool()).unwrap_or(false) { 0 } else { 1 }
                }
                Err(e) => {
                    eprintln!("provider uninstall: {e}");
                    1
                }
            }
        }
        _ => {
            eprintln!("usage: provider <pair|kick|list|status|rollback|disable|uninstall>");
            2
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ed25519_dalek::{Signer, SigningKey};

    #[test]
    fn provider_lifecycle_and_security_checks() {
        let tmp = std::env::temp_dir().join(format!("provider-test-{}", std::process::id()));
        let _ = fs::remove_dir_all(&tmp);
        let pp = ProviderPaths {
            private_root: tmp.join("priv"),
            exec_root: tmp.join("exec"),
            shared_root: tmp.join("shared"),
            user_units: tmp.join("units"),
            wants_dir: tmp.join("wants"),
            home: tmp.clone(),
            sock_addr: "\0none".to_string(),
        };

        let sk = SigningKey::from_bytes(&[7u8; 32]);
        let pk_hex = hex::encode(sk.verifying_key().as_bytes());
        pair_provider(&pp, "com.example.dummy", &pk_hex, None).unwrap();

        let make_ready = |seq: u64, ver: &str, bin_bytes: &[u8], tamper_sig: bool, tamper_bin: bool| {
            let ready = pp.inbox_dir("com.example.dummy").join(format!("ready-{seq}"));
            let pbin = ready.join("payload/bin/dummy");
            fs::create_dir_all(pbin.parent().unwrap()).unwrap();
            fs::write(&pbin, bin_bytes).unwrap();
            let sha = hex::encode(Sha256::digest(bin_bytes));
            let manifest = json!({
                "schema": "harbor-provider/v1",
                "provider_id": "com.example.dummy",
                "version": ver,
                "seq": seq,
                "files": [{"path": "bin/dummy", "sha256": sha, "size": bin_bytes.len(), "mode": "0755"}],
                "services": [{"name": "core", "exec": ["${PROVIDER_VERSION_ROOT}/bin/dummy", "--serve"], "run_at_load": true}]
            });
            let canon = canonical_json(&manifest);
            let mut sig = sk.sign(canon.as_bytes()).to_bytes();
            if tamper_sig {
                sig[0] ^= 0xff;
            }
            if tamper_bin {
                fs::write(&pbin, b"tampered").unwrap();
            }
            fs::write(ready.join("manifest.json"), canon).unwrap();
            fs::write(ready.join("manifest.sig"), hex::encode(sig)).unwrap();
        };

        // 1. Tampered signature rejected
        make_ready(1, "0.1.0", b"v1", true, false);
        assert!(scan_provider(&pp, "com.example.dummy").is_err());

        // 2. Tampered payload rejected
        make_ready(2, "0.1.0", b"v1", false, true);
        assert!(scan_provider(&pp, "com.example.dummy").is_err());

        // 3. Valid v1 accepted
        make_ready(3, "0.1.0", b"v1", false, false);
        let res = scan_provider(&pp, "com.example.dummy").unwrap().unwrap();
        assert_eq!(res["seq"], 3);
        assert!(pp.wants_dir.join("provider.com.example.dummy.core.service").exists());

        // 4. Replay/downgrade seq <= 3 rejected
        make_ready(3, "0.1.0", b"v1", false, false);
        assert!(scan_provider(&pp, "com.example.dummy").is_err());

        // 5. Upgrade to v2 + rollback to v1
        make_ready(4, "0.2.0", b"v2", false, false);
        scan_provider(&pp, "com.example.dummy").unwrap().unwrap();
        let rb = rollback_provider(&pp, "com.example.dummy").unwrap();
        assert!(rb["version"].as_str().unwrap().starts_with("0.1.0-"));

        // 6. Uninstall
        cleanup_provider_files(&pp, "com.example.dummy", true).unwrap();
        assert!(!pp.exec_dir("com.example.dummy").exists());
        let _ = fs::remove_dir_all(&tmp);
    }
}
