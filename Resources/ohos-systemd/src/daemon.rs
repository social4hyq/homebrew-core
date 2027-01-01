use crate::common::{
    apply_dropins, discover_units_with_paths, get_paths, load_environment_d, normalize_unit_name,
    parse_io_path, parse_service_file_with_instance, resolve_error_log_path, resolve_log_path,
    send_once, template_instance_parts, Paths, UnitSpec,
};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::fs::{self, OpenOptions};
use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::{PermissionsExt, symlink};
use std::os::unix::io::FromRawFd;
use std::os::unix::net::UnixListener;
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::{Duration, Instant};

const MAX_LOG_BYTES: u64 = 10 * 1024 * 1024;

static STOP_SIGNAL: AtomicBool = AtomicBool::new(false);

extern "C" fn handle_stop_signal(_: i32) {
    STOP_SIGNAL.store(true, Ordering::SeqCst);
}

fn ensure_shared_dir(path: &std::path::Path) {
    let _ = fs::create_dir_all(path);
    let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o775));
}

fn ensure_shared_file_mode(path: &std::path::Path) {
    let _ = fs::set_permissions(path, fs::Permissions::from_mode(0o664));
}

fn read_rss_bytes(pid: i32) -> Option<u64> {
    if pid <= 1 {
        return None;
    }
    let text = fs::read_to_string(format!("/proc/{pid}/status")).ok()?;
    for line in text.lines() {
        if let Some(rest) = line.strip_prefix("VmRSS:") {
            let kb = rest.split_whitespace().next()?.parse::<u64>().ok()?;
            return Some(kb * 1024);
        }
    }
    None
}

fn exit_code_of(status: ExitStatus) -> i32 {
    if let Some(code) = status.code() {
        code
    } else {
        -(status.signal().unwrap_or(0))
    }
}

fn kill_group(pid: i32, signal: i32) {
    if pid > 1 {
        unsafe {
            libc::kill(-pid, signal);
        }
    }
}

fn proc_starttime(pid: i32) -> Option<u64> {
    if pid <= 1 { return None; }
    let stat = fs::read_to_string(format!("/proc/{pid}/stat")).ok()?;
    let rest = &stat[stat.rfind(')')? + 1..];
    let state = rest.split_whitespace().next()?;
    if state == "Z" || state == "X" { return None; }
    rest.split_whitespace().nth(19)?.parse().ok()
}

fn unit_record_path(paths: &Paths, name: &str) -> std::path::PathBuf {
    paths.state_dir.join("units").join(format!("{name}.json"))
}

fn write_unit_record(paths: &Paths, name: &str, pid: i32) {
    let Some(start) = proc_starttime(pid) else { return };
    let path = unit_record_path(paths, name);
    if let Some(parent) = path.parent() { ensure_shared_dir(parent); }
    let tmp = path.with_extension("json.tmp");
    let body = json!({"pid": pid, "starttime": start, "name": name}).to_string();
    if fs::write(&tmp, body).is_ok() {
        let _ = fs::rename(&tmp, &path);
        ensure_shared_file_mode(&path);
    }
}

fn read_unit_record(paths: &Paths, name: &str) -> Option<(i32, u64)> {
    let text = fs::read_to_string(unit_record_path(paths, name)).ok()?;
    let value: Value = serde_json::from_str(&text).ok()?;
    Some((value.get("pid")?.as_i64()? as i32, value.get("starttime")?.as_u64()?))
}

fn remove_unit_record(paths: &Paths, name: &str) {
    let _ = fs::remove_file(unit_record_path(paths, name));
}

fn keep_units_on_exit() -> bool {
    std::env::var("OHOS_SYSTEMD_KEEP_UNITS").map(|v| v == "1").unwrap_or(false)
}

fn wait_timeout(child: &mut Child, timeout: Duration) -> Option<ExitStatus> {
    let deadline = Instant::now() + timeout;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => return Some(status),
            Ok(None) => {}
            Err(_) => return None,
        }
        if Instant::now() >= deadline {
            return None;
        }
        thread::sleep(Duration::from_millis(20));
    }
}

fn rotate_log_if_needed(log_path: &std::path::Path) {
    if let Ok(meta) = fs::metadata(log_path) {
        if meta.len() > MAX_LOG_BYTES {
            let rotated = log_path.with_file_name(format!(
                "{}.1",
                log_path
                    .file_name()
                    .and_then(|name| name.to_str())
                    .unwrap_or("log")
            ));
            if rotated.exists() {
                let _ = fs::remove_file(&rotated);
            }
            let _ = fs::rename(log_path, rotated);
        }
    }
}

struct UnitState {
    spec: UnitSpec,
    child: Option<Child>,
    pid: i32,
    active_state: String,
    sub_state: String,
    exit_code: Option<i32>,
    started_at: Option<Instant>,
    restarts: u64,
    restart_timestamps: Vec<Instant>,
    start_limit_hit: bool,
    last_error: Option<String>,
    manual_stop: bool,
    restart_at: Option<Instant>,
    timer_next: Option<Instant>,
    adopted: Option<u64>,
}

impl UnitState {
    fn running(&self) -> bool {
        self.child.is_some()
            || self.adopted.is_some()
            || (self.active_state == "active" && self.sub_state == "exited")
    }
    fn new(spec: UnitSpec) -> Self {
        Self {
            spec,
            child: None,
            pid: 0,
            active_state: "inactive".to_string(),
            sub_state: "dead".to_string(),
            exit_code: None,
            started_at: None,
            restarts: 0,
            restart_timestamps: Vec::new(),
            start_limit_hit: false,
            last_error: None,
            manual_stop: false,
            restart_at: None,
            timer_next: None,
            adopted: None,
        }
    }

    fn to_dict(&self, enabled: &str, paths: &Paths) -> Value {
        let uptime_seconds = if self.pid > 0 || (self.active_state == "active" && self.sub_state == "exited") {
            self.started_at.map(|started| started.elapsed().as_secs())
        } else {
            None
        };
        let memory_bytes = if self.pid > 0 {
            read_rss_bytes(self.pid)
        } else {
            None
        };
        let timer_next_seconds = if self.spec.kind == "timer" {
            self.timer_next.map(|at| {
                let now = Instant::now();
                if at > now {
                    (at - now).as_secs_f64()
                } else {
                    0.0
                }
            })
        } else {
            None
        };
        json!({
            "name": self.spec.name,
            "description": self.spec.description,
            "source": self.spec.source,
            "override_path": self.spec.override_path,
            "service_type": self.spec.service_type,
            "active_state": self.active_state,
            "sub_state": self.sub_state,
            "pid": self.pid,
            "exit_code": self.exit_code,
            "restarts": self.restarts,
            "start_limit_hit": self.start_limit_hit,
            "last_error": self.last_error,
            "enabled": enabled,
            "exec_start": self.spec.exec_start,
            "log_path": resolve_log_path(&self.spec, paths).to_string_lossy(),
            "error_log_path": resolve_error_log_path(&self.spec, paths).to_string_lossy(),
            "uptime_seconds": uptime_seconds,
            "memory_bytes": memory_bytes,
            "after": self.spec.after,
            "requires": self.spec.requires,
            "template": self.spec.template,
            "kind": self.spec.kind,
            "timer_unit": self.spec.timer_unit,
            "timer_next_seconds": timer_next_seconds,
        })
    }
}

pub struct Supervisor {
    paths: Paths,
    base_env: BTreeMap<String, String>,
    manager_env: BTreeMap<String, String>,
    units: BTreeMap<String, UnitSpec>,
    states: BTreeMap<String, UnitState>,
    stopping: bool,
    boot_time: Instant,
}

impl Supervisor {
    fn new() -> Self {
        let paths = get_paths();
        let base_env: BTreeMap<String, String> = std::env::vars().collect();
        let mut supervisor = Self {
            paths,
            base_env: base_env.clone(),
            manager_env: base_env,
            units: BTreeMap::new(),
            states: BTreeMap::new(),
            stopping: false,
            boot_time: Instant::now(),
        };
        supervisor.reload_environment();
        supervisor.reload_units();
        supervisor.adopt_existing();
        supervisor
    }

    fn adopt_existing(&mut self) {
        let names: Vec<String> = self.states.keys().cloned().collect();
        for name in names {
            let Some((pid, start)) = read_unit_record(&self.paths, &name) else { continue };
            if proc_starttime(pid) != Some(start) {
                remove_unit_record(&self.paths, &name);
                continue;
            }
            if let Some(state) = self.states.get_mut(&name) {
                state.pid = pid;
                state.adopted = Some(start);
                state.started_at = Some(Instant::now());
                state.active_state = "active".to_string();
                state.sub_state = "running".to_string();
                eprintln!("systemd-userd: adopted {name} pid={pid}");
            }
        }
    }

    fn reload_environment(&mut self) {
        self.manager_env = self.base_env.clone();
        self.manager_env.extend(load_environment_d(&self.paths));
    }

    fn reload_units(&mut self) {
        let previous_instance_names: Vec<String> = self
            .states
            .keys()
            .filter(|name| template_instance_parts(name).is_some())
            .cloned()
            .collect();
        self.units = discover_units_with_paths(&self.paths);
        for instance_name in previous_instance_names {
            if self.units.contains_key(&instance_name) {
                continue;
            }
            let Some((template_name, instance)) = template_instance_parts(&instance_name) else {
                continue;
            };
            let Some(template) = self.units.get(&template_name) else {
                continue;
            };
            if !template.template {
                continue;
            }
            let source = std::path::PathBuf::from(&template.source);
            let mut spec = parse_service_file_with_instance(
                &source,
                Some(instance_name.clone()),
                Some(&instance),
            );
            apply_dropins(&mut spec, &self.paths, Some(&instance));
            if !spec.exec_start.is_empty() {
                self.units.insert(instance_name, spec);
            }
        }
        let names: Vec<String> = self.units.keys().cloned().collect();
        for name in &names {
            let spec = self.units.get(name).cloned().unwrap();
            if let Some(state) = self.states.get_mut(name) {
                state.spec = spec;
            } else {
                self.states.insert(name.clone(), UnitState::new(spec));
            }
        }
        let stale: Vec<String> = self
            .states
            .iter()
            .filter(|(name, state)| {
                !self.units.contains_key(*name) && state.active_state == "inactive"
            })
            .map(|(name, _)| name.clone())
            .collect();
        for name in stale {
            self.states.remove(&name);
        }
    }

    fn is_enabled(&self, name: &str) -> bool {
        let wants = self.paths.wants_dir.join(name);
        wants.symlink_metadata().is_ok() || wants.exists()
    }

    fn enabled_text(&self, name: &str) -> &'static str {
        if self.is_enabled(name) {
            "enabled"
        } else {
            "disabled"
        }
    }

    fn unit_view(&self, name: &str) -> Option<Value> {
        self.states
            .get(name)
            .map(|state| state.to_dict(self.enabled_text(name), &self.paths))
    }

    fn ensure_unit(&mut self, name: &str) -> bool {
        if self.states.contains_key(name) {
            return true;
        }
        self.reload_units();
        if self.states.contains_key(name) {
            return true;
        }
        let Some((template_name, instance)) = template_instance_parts(name) else {
            return false;
        };
        let Some(template) = self.units.get(&template_name) else {
            return false;
        };
        if !template.template {
            return false;
        }
        let source = std::path::PathBuf::from(&template.source);
        let mut spec = parse_service_file_with_instance(
            &source,
            Some(name.to_string()),
            Some(&instance),
        );
        apply_dropins(&mut spec, &self.paths, Some(&instance));
        if spec.exec_start.is_empty() {
            return false;
        }
        self.units.insert(name.to_string(), spec.clone());
        self.states
            .insert(name.to_string(), UnitState::new(spec));
        true
    }

    fn build_child_env(&self, spec: &UnitSpec) -> BTreeMap<String, String> {
        let mut env = self.manager_env.clone();
        if let Some(child_rt) = env
            .get("OHOS_SYSTEMD_CHILD_RUNTIME_DIR")
            .cloned()
            .filter(|v| !v.is_empty())
        {
            let rt_path = std::path::PathBuf::from(&child_rt);
            let _ = fs::create_dir_all(&rt_path);
            let _ = fs::set_permissions(&rt_path, fs::Permissions::from_mode(0o700));
            env.insert("XDG_RUNTIME_DIR".to_string(), child_rt);
        }
        if let Some(tmpdir) = env.get("TMPDIR").cloned().filter(|v| !v.is_empty()) {
            let _ = fs::create_dir_all(&tmpdir);
        }
        for (k, raw_v) in &spec.environment {
            let mut val = raw_v.clone();
            if val.contains('$') {
                for (ek, ev) in &env {
                    let braced = format!("${{{ek}}}");
                    if val.contains(&braced) {
                        val = val.replace(&braced, ev);
                    }
                }
            }
            env.insert(k.clone(), val);
        }
        env
    }

    fn run_aux_command(
        &self,
        cmd_parts: &[String],
        cwd: &std::path::Path,
        env: &BTreeMap<String, String>,
        log_path: &std::path::Path,
        err_log_path: &std::path::Path,
        timeout: Duration,
    ) -> Result<(), String> {
        if cmd_parts.is_empty() {
            return Ok(());
        }
        let (ignore_err, bin) = if let Some(stripped) = cmd_parts[0].strip_prefix('-') {
            (true, stripped)
        } else {
            (false, cmd_parts[0].as_str())
        };
        if bin.is_empty() {
            return Ok(());
        }
        let out_file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(log_path)
            .map_err(|err| format!("open log {}: {err}", log_path.display()))?;
        let err_file = if err_log_path == log_path {
            out_file
                .try_clone()
                .map_err(|err| format!("clone log handle: {err}"))?
        } else {
            OpenOptions::new()
                .create(true)
                .append(true)
                .open(err_log_path)
                .map_err(|err| format!("open err log {}: {err}", err_log_path.display()))?
        };
        let mut cmd = Command::new(bin);
        cmd.args(&cmd_parts[1..]);
        cmd.current_dir(cwd);
        cmd.env_clear();
        cmd.envs(env);
        cmd.stdin(Stdio::null());
        cmd.stdout(Stdio::from(out_file));
        cmd.stderr(Stdio::from(err_file));
        let mut child = match cmd.spawn() {
            Ok(c) => c,
            Err(err) => {
                if ignore_err {
                    return Ok(());
                }
                return Err(format!("Failed to spawn {bin}: {err}"));
            }
        };
        match wait_timeout(&mut child, timeout) {
            Some(status) if status.success() => Ok(()),
            Some(status) => {
                if ignore_err {
                    Ok(())
                } else {
                    Err(format!("{bin} exited with code {}", exit_code_of(status)))
                }
            }
            None => {
                let _ = child.kill();
                let _ = child.wait();
                if ignore_err {
                    Ok(())
                } else {
                    Err(format!("{bin} timed out"))
                }
            }
        }
    }

    fn spawn_unit(&mut self, name: &str) -> Result<(), String> {
        let Some(spec) = self.states.get(name).map(|state| state.spec.clone()) else {
            return Err(format!("Unit {name} not found."));
        };
        if spec.template {
            return Err(format!(
                "{name}: template unit cannot be started directly; use an instance"
            ));
        }
        if spec.exec_start.is_empty() {
            return Err(format!("{name}: missing ExecStart"));
        }
        let log_path = resolve_log_path(&spec, &self.paths);
        let err_log_path = resolve_error_log_path(&spec, &self.paths);
        if let Some(parent) = log_path.parent() {
            ensure_shared_dir(parent);
        }
        if let Some(parent) = err_log_path.parent() {
            ensure_shared_dir(parent);
        }
        rotate_log_if_needed(&log_path);
        if err_log_path != log_path {
            rotate_log_if_needed(&err_log_path);
        }

        let env = self.build_child_env(&spec);
        let mut cwd = spec
            .working_directory
            .as_ref()
            .map(|value| crate::common::expanduser(value))
            .unwrap_or_else(|| self.paths.home.clone());
        if !cwd.is_dir() {
            cwd = self.paths.home.clone();
        }

        for pre_cmd in &spec.exec_start_pre {
            if let Err(err) = self.run_aux_command(
                pre_cmd,
                &cwd,
                &env,
                &log_path,
                &err_log_path,
                Duration::from_secs(30),
            ) {
                if let Some(state) = self.states.get_mut(name) {
                    state.active_state = "failed".to_string();
                    state.sub_state = "failed".to_string();
                    state.last_error = Some(format!("ExecStartPre: {err}"));
                }
                return Err(format!("{name}: ExecStartPre failed: {err}"));
            }
        }

        let log_file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(&log_path)
            .map_err(|err| format!("open log {}: {err}", log_path.display()))?;
        let log_err = if err_log_path == log_path {
            log_file
                .try_clone()
                .map_err(|err| format!("clone log handle: {err}"))?
        } else {
            OpenOptions::new()
                .create(true)
                .append(true)
                .open(&err_log_path)
                .map_err(|err| format!("open err log {}: {err}", err_log_path.display()))?
        };
        let stdin_cfg = if let Some(in_spec) = &spec.standard_input {
            if let Some(in_path) = parse_io_path(in_spec) {
                match fs::File::open(&in_path) {
                    Ok(f) => Stdio::from(f),
                    Err(err) => {
                        return Err(format!("open StandardInput {}: {err}", in_path.display()));
                    }
                }
            } else {
                Stdio::null()
            }
        } else {
            Stdio::null()
        };

        let (ignore_main_err, main_bin) = if let Some(stripped) = spec.exec_start[0].strip_prefix('-') {
            (true, stripped)
        } else {
            (false, spec.exec_start[0].as_str())
        };
        let nice_val = spec.nice;
        let mut command = Command::new(main_bin);
        command.args(&spec.exec_start[1..]);
        command.current_dir(&cwd);
        command.env_clear();
        command.envs(&env);
        command.stdin(stdin_cfg);
        command.stdout(Stdio::from(log_file));
        command.stderr(Stdio::from(log_err));
        unsafe {
            command.pre_exec(move || {
                if libc::setsid() < 0 {
                    return Err(std::io::Error::last_os_error());
                }
                if let Some(level) = nice_val {
                    libc::setpriority(libc::PRIO_PROCESS, 0, level);
                }
                Ok(())
            });
        }
        let mut child = command
            .spawn()
            .map_err(|err| format!("{name}: Failed to spawn {main_bin}: {err}"))?;
        let pid = child.id() as i32;

        if spec.service_type == "oneshot" {
            let status = wait_timeout(&mut child, Duration::from_secs(30));
            let rc = match status {
                Some(s) => exit_code_of(s),
                None => {
                    kill_group(pid, libc::SIGKILL);
                    let _ = child.wait();
                    124
                }
            };
            if rc == 0 || ignore_main_err {
                for post_cmd in &spec.exec_start_post {
                    let _ = self.run_aux_command(
                        post_cmd,
                        &cwd,
                        &env,
                        &log_path,
                        &err_log_path,
                        Duration::from_secs(15),
                    );
                }
                if let Some(state) = self.states.get_mut(name) {
                    state.child = None;
                    state.adopted = None;
                    state.pid = 0;
                    state.exit_code = Some(rc);
                    state.manual_stop = false;
                    state.restart_at = None;
                    state.last_error = None;
                    if spec.remain_after_exit {
                        state.started_at = Some(Instant::now());
                        state.active_state = "active".to_string();
                        state.sub_state = "exited".to_string();
                    } else {
                        state.started_at = None;
                        state.active_state = "inactive".to_string();
                        state.sub_state = "dead".to_string();
                    }
                }
                return Ok(());
            }
            if let Some(state) = self.states.get_mut(name) {
                state.child = None;
                state.adopted = None;
                state.pid = 0;
                state.exit_code = Some(rc);
                state.active_state = "failed".to_string();
                state.sub_state = "failed".to_string();
                state.last_error = Some(format!("oneshot exited with code {rc}"));
            }
            return Err(format!("{name}: oneshot exited with code {rc}"));
        }

        if spec.service_type == "forking" {
            let parent_status = wait_timeout(&mut child, Duration::from_secs(5));
            if let Some(status) = parent_status {
                let rc = exit_code_of(status);
                if rc != 0 && !ignore_main_err {
                    if let Some(state) = self.states.get_mut(name) {
                        state.child = None;
                        state.pid = 0;
                        state.exit_code = Some(rc);
                        state.active_state = "failed".to_string();
                        state.sub_state = "failed".to_string();
                        state.last_error = Some(format!("forking launcher exited with code {rc}"));
                    }
                    return Err(format!("{name}: forking launcher exited with code {rc}"));
                }
                let mut daemon_pid: i32 = 0;
                if let Some(pid_path) = &spec.pid_file {
                    let deadline = Instant::now() + Duration::from_secs(5);
                    while Instant::now() < deadline {
                        if let Ok(text) = fs::read_to_string(pid_path) {
                            if let Ok(p) = text.trim().parse::<i32>() {
                                if p > 1 && proc_starttime(p).is_some() {
                                    daemon_pid = p;
                                    break;
                                }
                            }
                        }
                        thread::sleep(Duration::from_millis(40));
                    }
                }
                if daemon_pid > 1 {
                    let start = proc_starttime(daemon_pid);
                    if let Some(state) = self.states.get_mut(name) {
                        state.child = None;
                        state.pid = daemon_pid;
                        state.adopted = start;
                        state.started_at = Some(Instant::now());
                        state.active_state = "active".to_string();
                        state.sub_state = "running".to_string();
                        state.exit_code = None;
                        state.manual_stop = false;
                        state.restart_at = None;
                        state.last_error = None;
                    }
                    write_unit_record(&self.paths, name, daemon_pid);
                    for post_cmd in &spec.exec_start_post {
                        let _ = self.run_aux_command(
                            post_cmd,
                            &cwd,
                            &env,
                            &log_path,
                            &err_log_path,
                            Duration::from_secs(15),
                        );
                    }
                    return Ok(());
                }
                if let Some(state) = self.states.get_mut(name) {
                    state.child = None;
                    state.pid = 0;
                    state.adopted = None;
                    state.started_at = Some(Instant::now());
                    state.active_state = "active".to_string();
                    state.sub_state = "exited".to_string();
                    state.exit_code = Some(rc);
                    state.manual_stop = false;
                    state.restart_at = None;
                }
                return Ok(());
            }
        }

        if let Some(state) = self.states.get_mut(name) {
            state.child = Some(child);
            state.pid = pid;
            state.started_at = Some(Instant::now());
            state.active_state = "active".to_string();
            state.sub_state = "running".to_string();
            state.exit_code = None;
            state.manual_stop = false;
            state.restart_at = None;
            state.adopted = None;
            state.last_error = None;
        }
        write_unit_record(&self.paths, name, pid);
        for post_cmd in &spec.exec_start_post {
            let _ = self.run_aux_command(
                post_cmd,
                &cwd,
                &env,
                &log_path,
                &err_log_path,
                Duration::from_secs(15),
            );
        }
        Ok(())
    }

    fn start_timer(&mut self, name: &str) -> Value {
        let Some(spec) = self.states.get(name).map(|state| state.spec.clone()) else {
            return self.error_response(&format!("Unit {name} not found."), 4);
        };
        let now = Instant::now();
        let mut candidates: Vec<Instant> = Vec::new();
        if let Some(seconds) = spec.on_active_sec {
            candidates.push(now + Duration::from_secs_f64(seconds.max(0.0)));
        }
        if let Some(seconds) = spec.on_boot_sec {
            let elapsed = self.boot_time.elapsed().as_secs_f64();
            candidates.push(now + Duration::from_secs_f64((seconds - elapsed).max(0.0)));
        }
        if let Some(seconds) = spec.on_unit_active_sec {
            let mut delay = seconds;
            if let Some(target) = spec.timer_unit.as_ref().and_then(|unit| self.states.get(unit)) {
                if let Some(started) = target.started_at {
                    delay = (seconds - started.elapsed().as_secs_f64()).max(0.0);
                }
            }
            candidates.push(now + Duration::from_secs_f64(delay));
        }
        let next = candidates.into_iter().min();
        if let Some(state) = self.states.get_mut(name) {
            state.active_state = "active".to_string();
            state.sub_state = "waiting".to_string();
            state.pid = 0;
            state.exit_code = None;
            state.manual_stop = false;
            state.restart_at = None;
            state.timer_next = next;
        }
        json!({"ok": true, "unit": self.unit_view(name).unwrap()})
    }

    fn error_response(&self, message: &str, code: i64) -> Value {
        json!({"ok": false, "error": message, "code": code})
    }

    fn start_unit(&mut self, raw_name: &str) -> Value {
        let name = normalize_unit_name(raw_name);
        if !self.ensure_unit(&name) {
            return self.error_response(&format!("Unit {name} not found."), 4);
        }
        let Some(state) = self.states.get(&name) else {
            return self.error_response(&format!("Unit {name} not found."), 4);
        };
        if state.spec.template {
            return self.error_response(
                &format!("{name}: template unit cannot be started directly; use an instance"),
                1,
            );
        }
        if state.spec.kind == "timer" {
            return self.start_timer(&name);
        }
        let already_running = state.running();
        let requires = state.spec.requires.clone();
        if already_running {
            if let Some(state) = self.states.get_mut(&name) {
                state.restart_at = None;
            }
            return json!({"ok": true, "unit": self.unit_view(&name).unwrap()});
        }
        if let Some(state) = self.states.get_mut(&name) {
            state.restart_at = None;
            state.start_limit_hit = false;
            state.restart_timestamps.clear();
            state.last_error = None;
        }
        for dep in requires {
            if self.states.contains_key(&dep) {
                let res = self.start_unit(&dep);
                if !res.get("ok").and_then(|item| item.as_bool()).unwrap_or(false) {
                    return res;
                }
            }
        }
        if let Err(err) = self.spawn_unit(&name) {
            return self.error_response(&err, 1);
        }
        json!({"ok": true, "unit": self.unit_view(&name).unwrap()})
    }

    fn stop_unit(&mut self, raw_name: &str) -> Value {
        let name = normalize_unit_name(raw_name);
        let Some(state) = self.states.get_mut(&name) else {
            return self.error_response(&format!("Unit {name} not found."), 4);
        };
        if state.spec.kind == "timer" {
            state.manual_stop = true;
            state.restart_at = None;
            state.timer_next = None;
            state.active_state = "inactive".to_string();
            state.sub_state = "dead".to_string();
            state.pid = 0;
            return json!({"ok": true, "unit": self.unit_view(&name).unwrap()});
        }
        state.manual_stop = true;
        state.restart_at = None;
        if !state.running() {
            state.active_state = "inactive".to_string();
            state.sub_state = "dead".to_string();
            state.pid = 0;
            return json!({"ok": true, "unit": self.unit_view(&name).unwrap()});
        }
        state.active_state = "deactivating".to_string();
        state.sub_state = "stop-sigterm".to_string();
        let exec_stop = state.spec.exec_stop.clone();
        let pid = state.pid;
        let stop_timeout = Duration::from_secs_f64(state.spec.timeout_stop_sec.max(0.5));

        if !exec_stop.is_empty() {
            let mut stop_cmd = Command::new(&exec_stop[0]);
            stop_cmd.args(&exec_stop[1..]);
            stop_cmd
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null());
            if let Ok(mut stop_child) = stop_cmd.spawn() {
                if wait_timeout(&mut stop_child, stop_timeout).is_none() {
                    let _ = stop_child.kill();
                    let _ = stop_child.wait();
                }
            }
        }

        let adopted = self.states.get(&name).map(|s| s.adopted.is_some()).unwrap_or(false);
        if adopted && pid > 1 {
            kill_group(pid, libc::SIGTERM);
            let deadline = Instant::now() + stop_timeout;
            while proc_starttime(pid).is_some() && Instant::now() < deadline {
                thread::sleep(Duration::from_millis(20));
            }
            if proc_starttime(pid).is_some() {
                kill_group(pid, libc::SIGKILL);
                let deadline = Instant::now() + Duration::from_secs(2);
                while proc_starttime(pid).is_some() && Instant::now() < deadline {
                    thread::sleep(Duration::from_millis(20));
                }
            }
        }
        let mut child = self.states.get_mut(&name).and_then(|state| state.child.take());
        if let Some(child_ref) = child.as_mut() {
            let already_done = matches!(child_ref.try_wait(), Ok(Some(_)));
            if !already_done {
                kill_group(pid, libc::SIGTERM);
                if wait_timeout(child_ref, stop_timeout).is_none() {
                    kill_group(pid, libc::SIGKILL);
                    let _ = wait_timeout(child_ref, Duration::from_secs(2));
                }
            }
        }
        drop(child);
        if let Some(state) = self.states.get_mut(&name) {
            state.child = None;
            state.adopted = None;
            state.pid = 0;
            state.active_state = "inactive".to_string();
            state.sub_state = "dead".to_string();
        }
        remove_unit_record(&self.paths, &name);
        json!({"ok": true, "unit": self.unit_view(&name).unwrap()})
    }

    fn restart_unit(&mut self, raw_name: &str) -> Value {
        let stopped = self.stop_unit(raw_name);
        if !stopped.get("ok").and_then(|item| item.as_bool()).unwrap_or(false) {
            return stopped;
        }
        self.start_unit(raw_name)
    }

    fn reload_unit(&mut self, raw_name: &str) -> Value {
        let name = normalize_unit_name(raw_name);
        let Some((running, pid, spec)) = self
            .states
            .get(&name)
            .map(|s| (s.running(), s.pid, s.spec.clone()))
        else {
            return self.error_response(&format!("Unit {name} not found."), 4);
        };
        if running {
            if !spec.exec_reload.is_empty() {
                let mut env = self.build_child_env(&spec);
                env.insert("MAINPID".to_string(), pid.to_string());
                let mut cwd = spec
                    .working_directory
                    .as_ref()
                    .map(|value| crate::common::expanduser(value))
                    .unwrap_or_else(|| self.paths.home.clone());
                if !cwd.is_dir() {
                    cwd = self.paths.home.clone();
                }
                let log_path = resolve_log_path(&spec, &self.paths);
                let err_log_path = resolve_error_log_path(&spec, &self.paths);
                if let Err(err) = self.run_aux_command(
                    &spec.exec_reload,
                    &cwd,
                    &env,
                    &log_path,
                    &err_log_path,
                    Duration::from_secs(15),
                ) {
                    return self.error_response(&format!("{name}: ExecReload failed: {err}"), 1);
                }
                return json!({"ok": true, "unit": self.unit_view(&name).unwrap()});
            }
            if pid > 1 {
                kill_group(pid, libc::SIGHUP);
                return json!({"ok": true, "unit": self.unit_view(&name).unwrap()});
            }
        }
        self.restart_unit(raw_name)
    }

    fn reset_failed(&mut self, raw_name: &str) -> Value {
        if raw_name.trim().is_empty() {
            for state in self.states.values_mut() {
                state.start_limit_hit = false;
                state.restart_timestamps.clear();
                state.restarts = 0;
                state.last_error = None;
                if state.active_state == "failed" {
                    state.active_state = "inactive".to_string();
                    state.sub_state = "dead".to_string();
                    state.restart_at = None;
                }
            }
            return json!({"ok": true});
        }
        let name = normalize_unit_name(raw_name);
        let Some(state) = self.states.get_mut(&name) else {
            return self.error_response(&format!("Unit {name} not found."), 4);
        };
        state.start_limit_hit = false;
        state.restart_timestamps.clear();
        state.restarts = 0;
        state.last_error = None;
        if state.active_state == "failed" {
            state.active_state = "inactive".to_string();
            state.sub_state = "dead".to_string();
            state.restart_at = None;
        }
        json!({"ok": true, "unit": self.unit_view(&name).unwrap()})
    }

    fn enable_unit(&mut self, raw_name: &str) -> Value {
        let name = normalize_unit_name(raw_name);
        if !self.ensure_unit(&name) {
            return self.error_response(&format!("Unit {name} not found."), 4);
        }
        let Some(state) = self.states.get(&name) else {
            return self.error_response(&format!("Unit {name} not found."), 4);
        };
        if state.spec.template {
            return self.error_response(
                &format!("{name}: template unit cannot be enabled directly; use an instance"),
                1,
            );
        }
        let source = state.spec.source.clone();
        if let Err(err) = fs::create_dir_all(&self.paths.wants_dir) {
            return self.error_response(&format!("create wants dir: {err}"), 1);
        }
        ensure_shared_dir(&self.paths.wants_dir);
        let link = self.paths.wants_dir.join(&name);
        if link.symlink_metadata().is_ok() || link.exists() {
            let _ = fs::remove_file(&link);
        }
        if let Err(err) = symlink(&source, &link) {
            return self.error_response(&format!("enable {name}: {err}"), 1);
        }
        json!({"ok": true, "unit": self.unit_view(&name).unwrap()})
    }

    fn disable_unit(&mut self, raw_name: &str) -> Value {
        let name = normalize_unit_name(raw_name);
        let link = self.paths.wants_dir.join(&name);
        if link.symlink_metadata().is_ok() || link.exists() {
            let _ = fs::remove_file(&link);
        }
        let Some(_) = self.states.get(&name) else {
            return json!({"ok": true, "name": name, "enabled": "disabled"});
        };
        json!({"ok": true, "unit": self.unit_view(&name).unwrap()})
    }

    fn start_enabled(&mut self) -> Value {
        self.reload_units();
        let mut started = Vec::new();
        if self.paths.wants_dir.is_dir() {
            let mut entries: Vec<_> = fs::read_dir(&self.paths.wants_dir)
                .map(|iter| iter.filter_map(|entry| entry.ok()).collect())
                .unwrap_or_else(|_| Vec::new());
            entries.sort_by_key(|entry| entry.file_name());
            for entry in entries {
                let name = normalize_unit_name(&entry.file_name().to_string_lossy());
                if !self.states.contains_key(&name) {
                    continue;
                }
                let res = self.start_unit(&name);
                if res.get("ok").and_then(|item| item.as_bool()).unwrap_or(false) {
                    started.push(name);
                }
            }
        }
        json!({"ok": true, "started": started})
    }

    fn stop_all(&mut self) {
        self.stopping = true;
        if keep_units_on_exit() {
            return;
        }
        let names: Vec<String> = self
            .states
            .iter()
            .filter(|(_, state)| state.running())
            .map(|(name, _)| name.clone())
            .collect();
        for name in names {
            let _ = self.stop_unit(&name);
        }
    }

    fn poll_children(&mut self) {
        let names: Vec<String> = self.states.keys().cloned().collect();
        let mut restart_due = Vec::new();
        let mut timer_fired: Vec<String> = Vec::new();
        for name in names {
            if self
                .states
                .get(&name)
                .map(|state| state.spec.kind == "timer")
                .unwrap_or(false)
            {
                let mut fire = false;
                if let Some(state) = self.states.get_mut(&name) {
                    if state.active_state == "active" && !state.manual_stop {
                        if let Some(next) = state.timer_next {
                            if Instant::now() >= next {
                                fire = true;
                                if let Some(repeat) = state.spec.on_unit_active_sec {
                                    state.timer_next = Some(
                                        Instant::now()
                                            + Duration::from_secs_f64(repeat.max(0.1)),
                                    );
                                } else {
                                    state.timer_next = None;
                                    state.active_state = "inactive".to_string();
                                    state.sub_state = "dead".to_string();
                                }
                            }
                        }
                    }
                }
                if fire {
                    timer_fired.push(name);
                }
                continue;
            }
            let mut needs_restart = false;
            if let Some(state) = self.states.get_mut(&name) {
                let mut exited: Option<i32> = None;
                if let Some(child) = state.child.as_mut() {
                    match child.try_wait() {
                        Ok(Some(status)) => {
                            exited = Some(exit_code_of(status));
                        }
                        Ok(None) => {}
                        Err(_) => {}
                    }
                } else if let Some(start) = state.adopted {
                    if proc_starttime(state.pid) != Some(start) {
                        exited = Some(1);
                    }
                }
                if let Some(rc) = exited {
                    state.child = None;
                    state.adopted = None;
                    remove_unit_record(&self.paths, &name);
                    state.pid = 0;
                    state.exit_code = Some(rc);
                    let uptime = state
                        .started_at
                        .map(|started| started.elapsed().as_secs_f64())
                        .unwrap_or(0.0);
                    state.started_at = None;
                    if state.manual_stop || self.stopping {
                        state.active_state = "inactive".to_string();
                        state.sub_state = "dead".to_string();
                        state.restart_at = None;
                    } else {
                        let policy = state.spec.restart.as_str();
                        let should_restart = policy == "always"
                            || (policy == "on-failure" && rc != 0)
                            || (policy == "on-success" && rc == 0)
                            || (policy == "on-abnormal" && rc < 0);
                        if !should_restart {
                            if rc == 0 {
                                state.active_state = "inactive".to_string();
                                state.sub_state = "dead".to_string();
                            } else {
                                state.active_state = "failed".to_string();
                                state.sub_state = "failed".to_string();
                                state.last_error = Some(format!("exited with code {rc}"));
                            }
                            state.restart_at = None;
                        } else {
                            let now = Instant::now();
                            let window = Duration::from_secs_f64(
                                state.spec.start_limit_interval_sec.max(1.0),
                            );
                            state
                                .restart_timestamps
                                .retain(|ts| now.saturating_duration_since(*ts) <= window);
                            let burst = state.spec.start_limit_burst;
                            if burst > 0 && state.restart_timestamps.len() >= burst as usize {
                                state.start_limit_hit = true;
                                state.active_state = "failed".to_string();
                                state.sub_state = "start-limit-hit".to_string();
                                state.restart_at = None;
                                state.last_error = Some(format!(
                                    "Start request repeated too quickly ({} restarts in {:.0}s)",
                                    burst, state.spec.start_limit_interval_sec
                                ));
                            } else {
                                state.restart_timestamps.push(now);
                                state.restarts += 1;
                                let base = state.spec.restart_sec.max(0.1);
                                let exponent = (state.restarts.saturating_sub(1)).min(5) as i32;
                                let delay = if uptime >= 5.0 {
                                    base
                                } else {
                                    (base * 2f64.powi(exponent)).min(30.0)
                                };
                                state.active_state = "activating".to_string();
                                state.sub_state = "auto-restart".to_string();
                                state.restart_at =
                                    Some(now + Duration::from_secs_f64(delay));
                                needs_restart = true;
                            }
                        }
                    }
                }
                if !needs_restart
                    && !state.manual_stop
                    && !self.stopping
                    && !state.running()
                {
                    if let Some(at) = state.restart_at {
                        if Instant::now() >= at {
                            state.restart_at = None;
                            restart_due.push(name.clone());
                        }
                    }
                }
            }
        }
        for name in restart_due {
            if let Err(err) = self.spawn_unit(&name) {
                eprintln!("{err}");
                if let Some(state) = self.states.get_mut(&name) {
                    state.restart_at = Some(Instant::now() + Duration::from_secs(1));
                }
            }
        }
        for timer_name in timer_fired {
            let target = self
                .states
                .get(&timer_name)
                .and_then(|state| state.spec.timer_unit.clone());
            if let Some(target) = target {
                let result = self.start_unit(&target);
                if !result
                    .get("ok")
                    .and_then(|item| item.as_bool())
                    .unwrap_or(false)
                {
                    eprintln!(
                        "timer {timer_name}: failed to start {target}: {}",
                        result
                            .get("error")
                            .and_then(|item| item.as_str())
                            .unwrap_or("unknown error")
                    );
                }
            }
        }
    }

    fn handle_request(&mut self, req: &Value) -> (Value, bool) {
        let cmd = req
            .get("cmd")
            .and_then(|value| value.as_str())
            .unwrap_or("");
        let unit_arg = req
            .get("unit")
            .and_then(|value| value.as_str())
            .unwrap_or("");
        match cmd {
            "ping" => (
                json!({"ok": true, "pid": std::process::id()}),
                false,
            ),
            "show-environment" => (
                json!({"ok": true, "environment": self.manager_env}),
                false,
            ),
            "daemon-reload" => {
                self.reload_environment();
                self.reload_units();
                (
                    json!({"ok": true, "count": self.states.len()}),
                    false,
                )
            }
            "start" => (self.start_unit(unit_arg), false),
            "stop" => (self.stop_unit(unit_arg), false),
            "restart" => (self.restart_unit(unit_arg), false),
            "reload" => (self.reload_unit(unit_arg), false),
            "reset-failed" => (self.reset_failed(unit_arg), false),
            "enable" => (self.enable_unit(unit_arg), false),
            "disable" => (self.disable_unit(unit_arg), false),
            "start-enabled" => (self.start_enabled(), false),
            "provider-kick" => {
                let id = req.get("provider_id").and_then(|v| v.as_str()).unwrap_or("");
                let pp = crate::provider::ProviderPaths::from_paths(&self.paths);
                match crate::provider::scan_provider(&pp, id) {
                    Ok(Some(info)) => {
                        self.reload_units();
                        let mut started = Vec::new();
                        if let Some(units) = info.get("start_units").and_then(|v| v.as_array()) {
                            for u in units {
                                if let Some(uname) = u.as_str() {
                                    started.push(json!({"unit": uname, "result": self.restart_unit(uname)}));
                                }
                            }
                        }
                        (json!({"ok": true, "provider": info, "started": started}), false)
                    }
                    Ok(None) => (json!({"ok": true, "provider_id": id, "changed": false}), false),
                    Err(e) => (self.error_response(&e, 1), false),
                }
            }
            "provider-rollback" => {
                let id = req.get("provider_id").and_then(|v| v.as_str()).unwrap_or("");
                let pp = crate::provider::ProviderPaths::from_paths(&self.paths);
                match crate::provider::rollback_provider(&pp, id) {
                    Ok(info) => {
                        self.reload_units();
                        let mut started = Vec::new();
                        if let Some(units) = info.get("start_units").and_then(|v| v.as_array()) {
                            for u in units {
                                if let Some(uname) = u.as_str() {
                                    started.push(json!({"unit": uname, "result": self.restart_unit(uname)}));
                                }
                            }
                        }
                        (json!({"ok": true, "provider": info, "started": started}), false)
                    }
                    Err(e) => (self.error_response(&e, 1), false),
                }
            }
            "provider-disable" => {
                let id = req.get("provider_id").and_then(|v| v.as_str()).unwrap_or("");
                let pp = crate::provider::ProviderPaths::from_paths(&self.paths);
                let unames = crate::provider::provider_unit_names(&pp, id);
                for uname in &unames {
                    let _ = self.stop_unit(uname);
                    let _ = self.disable_unit(uname);
                }
                (json!({"ok": true, "provider_id": id, "stopped": unames}), false)
            }
            "provider-uninstall" => {
                let id = req.get("provider_id").and_then(|v| v.as_str()).unwrap_or("");
                let purge = req.get("purge").and_then(|v| v.as_bool()).unwrap_or(false);
                let pp = crate::provider::ProviderPaths::from_paths(&self.paths);
                let unames = crate::provider::provider_unit_names(&pp, id);
                for uname in &unames {
                    let _ = self.stop_unit(uname);
                    let _ = self.disable_unit(uname);
                }
                let _ = crate::provider::cleanup_provider_files(&pp, id, purge);
                self.reload_units();
                (json!({"ok": true, "provider_id": id, "uninstalled": unames, "purge": purge}), false)
            }
            "is-enabled" => {
                let name = normalize_unit_name(unit_arg);
                self.ensure_unit(&name);
                if !self.states.contains_key(&name) {
                    return (
                        json!({"ok": false, "enabled": "not-found", "code": 4}),
                        false,
                    );
                }
                let state = self.enabled_text(&name);
                (
                    json!({
                        "ok": state == "enabled",
                        "enabled": state,
                        "code": if state == "enabled" { 0 } else { 1 },
                    }),
                    false,
                )
            }
            "is-active" => {
                let name = normalize_unit_name(unit_arg);
                let Some(state) = self.states.get(&name) else {
                    return (
                        json!({"ok": false, "active_state": "inactive", "code": 3}),
                        false,
                    );
                };
                let active = state.active_state == "active";
                (
                    json!({
                        "ok": active,
                        "active_state": state.active_state,
                        "code": if active { 0 } else { 3 },
                    }),
                    false,
                )
            }
            "status" | "show" => {
                let name = normalize_unit_name(unit_arg);
                self.ensure_unit(&name);
                if !self.states.contains_key(&name) {
                    return (
                        self.error_response(&format!("Unit {name} could not be found."), 4),
                        false,
                    );
                }
                (
                    json!({"ok": true, "unit": self.unit_view(&name).unwrap()}),
                    false,
                )
            }
            "list-units" | "list-unit-files" => {
                self.reload_units();
                let names: Vec<String> = self.states.keys().cloned().collect();
                let items: Vec<Value> = names
                    .iter()
                    .filter_map(|name| self.unit_view(name))
                    .collect();
                (json!({"ok": true, "units": items}), false)
            }
            "shutdown" => {
                self.stopping = true;
                (json!({"ok": true}), true)
            }
            _ => (
                json!({"ok": false, "error": format!("Unknown command: {cmd}"), "code": 1}),
                false,
            ),
        }
    }
}

fn bind_abstract(name: &str) -> Result<UnixListener, String> {
    let bytes = name.as_bytes();
    unsafe {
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
        let rc = libc::bind(
            fd,
            &addr as *const libc::sockaddr_un as *const libc::sockaddr,
            addr_len,
        );
        if rc != 0 {
            let err = std::io::Error::last_os_error();
            libc::close(fd);
            return Err(format!("bind: {err}"));
        }
        if libc::listen(fd, 16) != 0 {
            let err = std::io::Error::last_os_error();
            libc::close(fd);
            return Err(format!("listen: {err}"));
        }
        let listener = UnixListener::from_raw_fd(fd);
        listener
            .set_nonblocking(true)
            .map_err(|err| format!("nonblocking: {err}"))?;
        Ok(listener)
    }
}

fn monitor_loop(supervisor: Arc<Mutex<Supervisor>>, stop: Arc<AtomicBool>) {
    let mut ticks: u64 = 0;
    while !stop.load(Ordering::Relaxed) {
        thread::sleep(Duration::from_millis(50));
        ticks = ticks.wrapping_add(1);
        let mut guard = match supervisor.lock() {
            Ok(value) => value,
            Err(_) => break,
        };
        guard.poll_children();
        if ticks % 600 == 0 {
            let pp = crate::provider::ProviderPaths::from_paths(&guard.paths);
            for item in crate::provider::list_providers(&pp) {
                if let Some(id) = item.get("provider_id").and_then(|v| v.as_str()) {
                    if let Ok(Some(info)) = crate::provider::scan_provider(&pp, id) {
                        guard.reload_units();
                        if let Some(units) = info.get("start_units").and_then(|v| v.as_array()) {
                            for u in units {
                                if let Some(uname) = u.as_str() {
                                    let _ = guard.restart_unit(uname);
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

pub fn main(argv: &[String]) -> i32 {
    let autostart = argv.iter().any(|arg| arg == "--autostart");
    let paths = get_paths();
    ensure_shared_dir(&paths.runtime_dir);
    ensure_shared_dir(&paths.state_dir);
    ensure_shared_dir(&paths.log_dir);
    rotate_log_if_needed(&paths.daemon_log);

    let listener = match bind_abstract(&paths.sock_addr) {
        Ok(value) => value,
        Err(err) => {
            if err.contains("Address in use")
                && send_once(&paths, &json!({"cmd": "ping"})).is_ok()
            {
                return 0;
            }
            eprintln!("systemd-userd: {err}");
            return 1;
        }
    };

    let pid = std::process::id();
    if let Err(err) = fs::write(&paths.daemon_pid, format!("{pid}\n")) {
        eprintln!("systemd-userd: write pidfile: {err}");
        return 1;
    }
    ensure_shared_file_mode(&paths.daemon_pid);
    let owner = std::env::var("OHOS_SYSTEMD_OWNER").unwrap_or_else(|_| "shell".to_string());
    let owner_json = json!({"pid": pid, "owner": owner});
    if let Err(err) = fs::write(&paths.daemon_owner, format!("{owner_json}\n")) {
        eprintln!("systemd-userd: write owner file: {err}");
        let _ = fs::remove_file(&paths.daemon_pid);
        return 1;
    }
    ensure_shared_file_mode(&paths.daemon_owner);

    unsafe {
        libc::prctl(libc::PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0);
        libc::signal(
            libc::SIGTERM,
            handle_stop_signal as *const () as usize as libc::sighandler_t,
        );
        libc::signal(
            libc::SIGINT,
            handle_stop_signal as *const () as usize as libc::sighandler_t,
        );
    }

    let supervisor = Arc::new(Mutex::new(Supervisor::new()));
    let monitor_stop = Arc::new(AtomicBool::new(false));
    let monitor_handle = {
        let supervisor = supervisor.clone();
        let stop = monitor_stop.clone();
        thread::spawn(move || monitor_loop(supervisor, stop))
    };

    if autostart {
        let result = {
            let mut guard = supervisor.lock().unwrap();
            guard.start_enabled()
        };
        if result
            .get("ok")
            .and_then(|item| item.as_bool())
            .unwrap_or(false)
        {
            let started = result
                .get("started")
                .and_then(|item| item.as_array())
                .cloned()
                .unwrap_or_default();
            println!("autostart: started {started:?}");
        } else {
            println!(
                "autostart failed: {}",
                result
                    .get("error")
                    .and_then(|item| item.as_str())
                    .unwrap_or("unknown error")
            );
        }
        let _ = std::io::stdout().flush();
    }

    let mut should_stop = false;
    while !should_stop {
        if STOP_SIGNAL.load(Ordering::SeqCst) {
            break;
        }
        match listener.accept() {
            Ok((mut stream, _)) => {
                let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
                let _ = stream.set_write_timeout(Some(Duration::from_secs(5)));
                let clone = match stream.try_clone() {
                    Ok(value) => value,
                    Err(err) => {
                        eprintln!("systemd-userd: accept clone: {err}");
                        continue;
                    }
                };
                let mut reader = BufReader::new(clone);
                let mut line = String::new();
                let response = match reader.read_line(&mut line) {
                    Ok(0) => continue,
                    Ok(_) => match serde_json::from_str::<Value>(line.trim()) {
                        Ok(req) => {
                            let (response, shutdown) = {
                                let mut guard = supervisor.lock().unwrap();
                                guard.handle_request(&req)
                            };
                            if shutdown {
                                should_stop = true;
                            }
                            response
                        }
                        Err(err) => {
                            json!({"ok": false, "error": format!("invalid request: {err}"), "code": 1})
                        }
                    },
                    Err(err) => {
                        json!({"ok": false, "error": format!("read request: {err}"), "code": 1})
                    }
                };
                let output = serde_json::to_string(&response).unwrap_or_else(|_| {
                    "{\"ok\":false,\"error\":\"serialize response failed\",\"code\":1}".to_string()
                });
                let _ = stream.write_all(output.as_bytes());
                let _ = stream.write_all(b"\n");
                let _ = stream.flush();
            }
            Err(err) if err.kind() == std::io::ErrorKind::WouldBlock => {
                thread::sleep(Duration::from_millis(20));
            }
            Err(_) => {
                thread::sleep(Duration::from_millis(50));
            }
        }
    }

    monitor_stop.store(true, Ordering::Relaxed);
    {
        let mut guard = supervisor.lock().unwrap();
        guard.stop_all();
    }
    let _ = monitor_handle.join();
    let _ = fs::remove_file(&paths.daemon_pid);
    let _ = fs::remove_file(&paths.daemon_owner);
    drop(listener);
    0
}
