use crate::common::get_paths;
use serde_json::{json, Value};
use std::fs;
use std::path::Path;

fn read_cgroup(pid: i32) -> (String, String) {
    let Ok(text) = fs::read_to_string(format!("/proc/{pid}/cgroup")) else {
        return (String::new(), String::new());
    };
    let mut pids = String::new();
    let mut mem = String::new();
    for line in text.lines() {
        let mut parts = line.splitn(3, ':');
        let _id = parts.next();
        let ctrl = parts.next().unwrap_or("");
        let path = parts.next().unwrap_or("");
        if ctrl == "pids" {
            pids = path.to_string();
        } else if ctrl == "memory" {
            mem = path.to_string();
        }
    }
    (pids, mem)
}

fn read_proc_ids(pid: i32) -> Option<(i32, i32, i32, u64)> {
    let stat = fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    let rest = &stat[stat.rfind(')')? + 1..];
    let fields: Vec<&str> = rest.split_whitespace().collect();
    if fields.len() < 20 {
        return None;
    }
    let ppid = fields[1].parse().ok()?;
    let pgid = fields[2].parse().ok()?;
    let sid = fields[3].parse().ok()?;
    let starttime = fields[19].parse().ok()?;
    Some((ppid, pgid, sid, starttime))
}

fn read_status_fields(pid: i32) -> (u32, String, String) {
    let Ok(text) = fs::read_to_string(format!("/proc/{pid}/status")) else {
        return (0, String::new(), String::new());
    };
    let mut uid = 0u32;
    let mut cap_eff = String::new();
    let mut seccomp = String::new();
    for line in text.lines() {
        if let Some(rest) = line.strip_prefix("Uid:") {
            uid = rest
                .split_whitespace()
                .nth(1)
                .and_then(|v| v.parse().ok())
                .unwrap_or(0);
        } else if let Some(rest) = line.strip_prefix("CapEff:") {
            cap_eff = rest.trim().to_string();
        } else if let Some(rest) = line.strip_prefix("Seccomp:") {
            seccomp = rest.trim().to_string();
        }
    }
    (uid, cap_eff, seccomp)
}

pub fn proc_info(role: &str, pid: i32) -> Value {
    let (ppid, pgid, sid, starttime) = read_proc_ids(pid).unwrap_or((0, 0, 0, 0));
    let (cg_pids, cg_mem) = read_cgroup(pid);
    let (uid, cap_eff, seccomp) = read_status_fields(pid);
    let alive = starttime > 0 && Path::new(&format!("/proc/{pid}")).exists();
    json!({
        "role": role,
        "pid": pid,
        "alive": alive,
        "ppid": ppid,
        "pgid": pgid,
        "sid": sid,
        "starttime": starttime,
        "uid": uid,
        "cg_pids": cg_pids,
        "cg_mem": cg_mem,
        "cap_eff": cap_eff,
        "seccomp": seccomp,
    })
}

pub fn main(argv: &[String]) -> i32 {
    let as_json = argv.iter().any(|a| a == "--json");
    let paths = get_paths();
    let self_pid = std::process::id() as i32;
    let mut procs = vec![proc_info("diag", self_pid)];

    if let Ok(text) = fs::read_to_string(&paths.daemon_pid) {
        if let Ok(dpid) = text.trim().parse::<i32>() {
            procs.push(proc_info("ohos-systemd", dpid));
        }
    }

    let units_dir = paths.state_dir.join("units");
    if let Ok(entries) = fs::read_dir(&units_dir) {
        for entry in entries.flatten() {
            let p = entry.path();
            if p.extension().and_then(|e| e.to_str()) != Some("json") {
                continue;
            }
            if let Ok(raw) = fs::read_to_string(&p) {
                if let Ok(val) = serde_json::from_str::<Value>(&raw) {
                    let name = val
                        .get("name")
                        .and_then(|v| v.as_str())
                        .unwrap_or("unit");
                    let pid = val.get("pid").and_then(|v| v.as_i64()).unwrap_or(0) as i32;
                    if pid > 0 {
                        procs.push(proc_info(name, pid));
                    }
                }
            }
        }
    }

    let out = json!({
        "state_dir": paths.state_dir.to_string_lossy(),
        "runtime_dir": paths.runtime_dir.to_string_lossy(),
        "procs": procs,
    });
    if as_json {
        println!("{out}");
    } else {
        println!("{}", serde_json::to_string_pretty(&out).unwrap_or_default());
    }
    0
}
