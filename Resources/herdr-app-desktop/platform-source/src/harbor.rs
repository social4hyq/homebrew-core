//! Connect the HAP to the core supervised by Harbor.

use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use anyhow::{Context, Result, ensure};
use base64::{Engine, engine::general_purpose::STANDARD};
use hmac::{Hmac, Mac};
use sha2::Sha256;

use crate::hc::Core;

static HOME: OnceLock<Option<PathBuf>> = OnceLock::new();
static EXPORT: Mutex<()> = Mutex::new(());

pub fn configure(home: Option<&str>) {
    let _ = HOME.set(home.map(PathBuf::from));
}

pub fn enabled() -> bool {
    HOME.get().is_some()
}

fn pending_import(home: &Path) -> PathBuf {
    home.join(".local/state/herdr-core/harbor-import")
}

fn copy_state_file(source: &Path, destination: &Path) -> std::io::Result<()> {
    let mut input = fs::File::open(source)?;
    let mut output = fs::OpenOptions::new().create_new(true).write(true).mode(0o660).open(destination)?;
    std::io::copy(&mut input, &mut output)?;
    output.sync_all()
}

fn export_registry(source: &Path, destination: &Path) -> std::io::Result<()> {
    let mut registry: serde_json::Value = serde_json::from_reader(fs::File::open(source)?)?;
    let terminals = registry["terminals"].as_object_mut()
        .ok_or_else(|| std::io::Error::other("missing terminal registry"))?;
    for terminal in terminals.values_mut() {
        if let Some(resume) = terminal.get_mut("resume").and_then(serde_json::Value::as_object_mut) {
            // Only the saved program and directory move. Harbor issues a new
            // OSC token and associates it with the new terminal process.
            resume.insert("token".into(), serde_json::Value::String(String::new()));
            resume.remove("root");
            resume.remove("launch");
        }
    }
    let output = fs::OpenOptions::new().create_new(true).write(true).mode(0o660).open(destination)?;
    serde_json::to_writer(&output, &registry)?;
    output.sync_all()
}

/// Publish one complete, portable snapshot. Locks, sockets and restart
/// environments describe the old process tree and stay in the Herdr sandbox.
fn export_state(home: &Path, private_state: &Path) -> Result<()> {
    let _guard = EXPORT.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
    let marker = private_state.join(".harbor-exported");
    let source = private_state.join("herdr-core/default");
    if marker.try_exists()? || !(source.join("terminals.json").is_file() || source.join("docs.json").is_file()) {
        return Ok(());
    }

    let target = pending_import(home);
    if !target.try_exists()? {
        let parent = target.parent().expect("the import has a parent");
        fs::create_dir_all(parent)?;
        let staging = parent.join(format!(".harbor-import-{}", std::process::id()));
        fs::DirBuilder::new().mode(0o770).create(&staging)?;
        let copied = (|| -> std::io::Result<()> {
            for entry in fs::read_dir(&source)? {
                let entry = entry?;
                let name = entry.file_name();
                let name = name.to_string_lossy();
                if !entry.file_type()?.is_file() {
                    continue;
                }
                let destination = staging.join(name.as_ref());
                match name.as_ref() {
                    "terminals.json" => export_registry(&entry.path(), &destination)?,
                    "core.json" | "docs.json" | "machines.json" | "peers.json" => copy_state_file(&entry.path(), &destination)?,
                    _ => {}
                }
            }
            let screens = source.join("screens");
            if screens.is_dir() {
                let output = staging.join("screens");
                fs::DirBuilder::new().mode(0o770).create(&output)?;
                for entry in fs::read_dir(screens)? {
                    let entry = entry?;
                    if entry.file_type()?.is_file() && entry.path().extension().is_some_and(|ext| ext == "snap") {
                        copy_state_file(&entry.path(), &output.join(entry.file_name()))?;
                    }
                }
            }
            fs::rename(&staging, &target)
        })();
        if copied.is_err() {
            let _ = fs::remove_dir_all(&staging);
        }
        copied?;
    }
    fs::write(marker, b"1")?;
    Ok(())
}

fn proof(key: &[u8], role: &str, client_nonce: &str, server_nonce: &str) -> Hmac<Sha256> {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("HMAC accepts any key length");
    mac.update(format!("herdr-harbor-v1 {role} {client_nonce} {server_nonce}").as_bytes());
    mac
}

fn read_reply(reader: &mut BufReader<TcpStream>) -> Result<String> {
    let mut response = String::new();
    reader.take(128).read_line(&mut response)?;
    ensure!(response.ends_with('\n'), "the Harbor bridge closed the handshake");
    Ok(response)
}

fn authenticate(stream: &mut TcpStream, reader: &mut BufReader<TcpStream>, key: &[u8]) -> Result<()> {
    let mut random = [0_u8; 16];
    fs::File::open("/dev/urandom")?.read_exact(&mut random)?;
    let client_nonce = STANDARD.encode(random);
    writeln!(stream, "{client_nonce}")?;
    let response = read_reply(reader)?;
    let (server_nonce, answer) = response.trim_end().split_once(' ').context("invalid Harbor bridge challenge")?;
    let answer = STANDARD.decode(answer).context("invalid Harbor bridge proof")?;
    ensure!(proof(key, "server", &client_nonce, server_nonce).verify_slice(&answer).is_ok(), "Harbor bridge authentication failed");
    let response = STANDARD.encode(proof(key, "client", &client_nonce, server_nonce).finalize().into_bytes());
    writeln!(stream, "{response}")?;
    ensure!(read_reply(reader)?.trim_end() == "OK", "the Harbor bridge could not reach herdr-core");
    Ok(())
}

pub fn connect() -> Result<Arc<Core>> {
    let home = HOME.get().and_then(Option::as_deref).context("the host home is unavailable")?;
    let private_state = Path::new(super::SANDBOX).join("state");
    export_state(home, &private_state).context("could not export the previous terminal state")?;
    ensure!(!pending_import(home).try_exists()?, "herdr-core is waiting to import the previous terminal state");

    let config = home.join(".config/herdr-app");
    let port = fs::read_to_string(config.join("harbor-port")).context("the Herdr Harbor bridge is not running")?;
    let port: u16 = port.trim().parse().context("invalid Harbor bridge port")?;
    let key = fs::read_to_string(config.join("harbor-token")).context("the Harbor bridge token is unavailable")?;
    let key = key.trim().as_bytes();
    ensure!(key.len() == 64 && key.iter().all(u8::is_ascii_hexdigit), "invalid Harbor bridge token");
    let timeout = Some(Duration::from_secs(4));
    let address = SocketAddr::from((Ipv4Addr::LOCALHOST, port));
    let mut stream = TcpStream::connect_timeout(&address, Duration::from_secs(2)).context("cannot reach the Harbor bridge")?;
    stream.set_nodelay(true)?;
    stream.set_read_timeout(timeout)?;
    stream.set_write_timeout(timeout)?;
    let mut reader = BufReader::new(stream.try_clone()?);
    authenticate(&mut stream, &mut reader, key)?;
    Core::finish_bridge(reader, stream)
}
