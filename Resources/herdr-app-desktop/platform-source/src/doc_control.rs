use serde_json::{Value, json};
use std::{fs, io::Write, os::unix::fs::{OpenOptionsExt, PermissionsExt}, path::Path, time::{SystemTime, UNIX_EPOCH}};

pub struct Request {
    pub id: String,
    pub cmd: Value,
}

pub fn take(dir: &Path, token: &str) -> Option<Request> {
    // Claim by rename so only one window processes the request.
    let pending = fs::read_dir(dir).ok()?.filter_map(Result::ok).find(|entry| {
        let name = entry.file_name();
        let name = name.to_string_lossy();
        name.strip_prefix("control-request-").and_then(|name| name.strip_suffix(".json"))
            .is_some_and(|id| id.len() == 32 && id.bytes().all(|b| b.is_ascii_hexdigit()))
    })?;
    let claimed = dir.join(format!(".claimed-{}", pending.file_name().to_string_lossy()));
    fs::rename(pending.path(), &claimed).ok()?;
    let raw = fs::read(&claimed);
    let _ = fs::remove_file(claimed);
    let raw = raw.ok()?;
    let value: Value = serde_json::from_slice(&raw).ok()?;
    let now = SystemTime::now().duration_since(UNIX_EPOCH).ok()?.as_millis();
    let deadline = u128::from(value["expires"].as_u64()?);
    let id = value["id"].as_str()?;
    if token.len() < 32 || value["token"].as_str()? != token || deadline <= now
        || id.len() != 32 || !id.bytes().all(|b| b.is_ascii_hexdigit()) {
        return None;
    }
    Some(Request { id: id.to_owned(), cmd: value.get("cmd")?.clone() })
}

pub fn reply(dir: &Path, id: &str, reply: Value) -> std::io::Result<()> {
    let tmp = dir.join(format!(".control-reply-{id}"));
    let result = (|| {
        let mut file = fs::OpenOptions::new().write(true).create_new(true).mode(0o660).open(&tmp)?;
        file.set_permissions(fs::Permissions::from_mode(0o660))?;
        file.write_all(json!({"reply": reply}).to_string().as_bytes())?;
        file.sync_all()?;
        fs::rename(&tmp, dir.join(format!("control-reply-{id}.json")))
    })();
    if result.is_err() {
        let _ = fs::remove_file(tmp);
    }
    result
}
