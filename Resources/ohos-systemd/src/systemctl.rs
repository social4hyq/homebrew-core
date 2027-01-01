use crate::common::{
    ensure_daemon, get_paths, is_valid_env_name, normalize_unit_name, read_env_file, rpc,
    rpc_existing, write_env_file,
};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::env;

const HELP: &str = "systemctl [OPTIONS...] COMMAND [UNIT...]

User-mode systemd compatibility layer for HarmonyOS PC (ohos-systemd).

Options:
  --user              Connect to user service manager (default)
  -q, --quiet         Suppress output
  --now               Also start/stop unit on enable/disable
  -a, --all           Show all loaded units including inactive
  -p, --property=KEY  Show only specified properties in 'show'
  --no-pager          Do not pipe output into a pager
  --plain             Plain output without headers/legends
  --json              Output JSON (ohos-systemd extension)
  -h, --help          Show this help
  --version           Show version

Commands:
  list-units [PATTERN]   List loaded units (default)
  list-unit-files        List installed unit files and enablement state
  start UNIT...          Start one or more units
  stop UNIT...           Stop one or more units
  restart UNIT...        Restart one or more units
  reload UNIT...         Reload one or more units
  reset-failed [UNIT...] Reset failed state and start-limit counters
  enable UNIT...         Enable one or more units
  disable UNIT...        Disable one or more units
  is-active UNIT         Check whether unit is active (exit 0=active, 3=inactive)
  is-enabled UNIT        Check whether unit is enabled (exit 0=enabled, 1=disabled)
  status [UNIT...]       Show runtime status of units
  show [UNIT...]         Show properties of units (Key=Value)
  show-environment       Show service manager environment
  import-environment [NAME...]
                         Import environment variables from the current shell into
                         ~/.config/environment.d/10-harbor-imported.conf and reload
  daemon-reload          Reload environment.d and unit files from disk
  default                Start all enabled units
  migrate-hap            Move a shell-hosted daemon into the resident HAP
  shutdown               Stop all services and stop systemd-userd
";

struct Options {
    quiet: bool,
    now: bool,
    all: bool,
    plain: bool,
    json: bool,
    props: Vec<String>,
}

fn json_str<'a>(value: &'a Value, key: &str) -> &'a str {
    value.get(key).and_then(|item| item.as_str()).unwrap_or("")
}

fn json_u64(value: &Value, key: &str) -> u64 {
    value.get(key).and_then(|item| item.as_u64()).unwrap_or(0)
}

fn print_status_unit(unit: &Value) {
    let active = json_str(unit, "active_state");
    let dot = if active == "active" { "●" } else { "○" };
    let name = json_str(unit, "name");
    let description = json_str(unit, "description");
    println!("{dot} {name} - {description}");
    println!(
        "     Loaded: loaded ({}; {})",
        json_str(unit, "source"),
        json_str(unit, "enabled")
    );
    let ov = json_str(unit, "override_path");
    if !ov.is_empty() {
        println!("    Drop-In: {ov}");
    }
    let pid = json_u64(unit, "pid");
    let pid_info = if pid > 0 {
        format!(" (PID {pid})")
    } else {
        String::new()
    };
    println!(
        "     Active: {active} ({}){pid_info}",
        json_str(unit, "sub_state")
    );
    println!("   Restarts: {}", json_u64(unit, "restarts"));
    println!("        Log: {}", json_str(unit, "log_path"));
}

fn parse_args(argv: &[String]) -> Result<(Options, Vec<String>), i32> {
    let mut opts = Options {
        quiet: false,
        now: false,
        all: false,
        plain: false,
        json: false,
        props: Vec::new(),
    };
    let mut pos = Vec::new();
    let mut i = 0;
    while i < argv.len() {
        let arg = &argv[i];
        if arg == "--user" || arg == "--no-pager" || arg.starts_with("--type=") {
            // accepted compatibility options
        } else if arg == "--system" {
            eprintln!("System-wide systemd is unavailable on HarmonyOS PC; use --user.");
            return Err(1);
        } else if arg == "-h" || arg == "--help" {
            print!("{HELP}");
            return Err(0);
        } else if arg == "--version" {
            println!("systemd 256 (ohos-systemd 0.1.0)");
            return Err(0);
        } else if arg == "-q" || arg == "--quiet" {
            opts.quiet = true;
        } else if arg == "--now" {
            opts.now = true;
        } else if arg == "-a" || arg == "--all" {
            opts.all = true;
        } else if arg == "--plain" {
            opts.plain = true;
        } else if arg == "--json" {
            opts.json = true;
        } else if arg == "-p" && i + 1 < argv.len() {
            i += 1;
            opts.props
                .extend(argv[i].split(',').map(|item| item.to_string()));
        } else if let Some(rest) = arg.strip_prefix("--property=") {
            opts.props
                .extend(rest.split(',').map(|item| item.to_string()));
        } else if (arg == "-t" || arg == "--type") && i + 1 < argv.len() {
            i += 1;
        } else if arg.starts_with('-') {
            // ignore unknown flags for compatibility
        } else {
            pos.push(arg.clone());
        }
        i += 1;
    }
    Ok((opts, pos))
}

fn call_rpc(cmd: &str, params: Value) -> Result<Value, i32> {
    match rpc(cmd, params) {
        Ok(value) => Ok(value),
        Err(err) => {
            eprintln!("{err}");
            Err(1)
        }
    }
}

fn handle_rpc_error(value: &Value, fallback: &str) -> String {
    value
        .get("error")
        .and_then(|item| item.as_str())
        .map(|text| text.to_string())
        .unwrap_or_else(|| fallback.to_string())
}

fn is_volatile_env(key: &str) -> bool {
    const KEYS: &[&str] = &[
        "_",
        "PWD",
        "OLDPWD",
        "SHLVL",
        "TERM",
        "COLORTERM",
        "LINES",
        "COLUMNS",
        "PS1",
        "PS2",
        "PROMPT",
        "RANDOM",
        "SECONDS",
        "EPOCHSECONDS",
        "EPOCHREALTIME",
        "TMUX",
        "TMUX_PANE",
        "STY",
    ];
    const PREFIXES: &[&str] = &[
        "SSH_CONNECTION",
        "SSH_CLIENT",
        "SSH_TTY",
        "ITERM_",
        "KITTY_",
        "WEZTERM_",
        "I3SOCK",
        "SWAYSOCK",
    ];
    KEYS.contains(&key) || PREFIXES.iter().any(|prefix| key.starts_with(prefix))
}

fn import_environment(opts: &Options, names: &[String]) -> i32 {
    let paths = get_paths();
    let imported_path = paths
        .config_home
        .join("environment.d")
        .join("10-harbor-imported.conf");
    let mut imported = read_env_file(&imported_path);
    if names.is_empty() {
        let mut selected = BTreeMap::new();
        for (key, value) in env::vars() {
            if is_valid_env_name(&key) && !is_volatile_env(&key) {
                selected.insert(key, value);
            }
        }
        imported = selected;
    } else {
        for name in names {
            if !is_valid_env_name(name) {
                eprintln!("Invalid environment variable name: {name}");
                return 1;
            }
        }
        for name in names {
            match env::var(name) {
                Ok(value) => {
                    imported.insert(name.clone(), value);
                }
                Err(_) => {
                    imported.remove(name);
                }
            }
        }
    }
    if let Err(err) = write_env_file(
        &imported_path,
        &imported,
        Some("Generated by systemctl --user import-environment; environment.d drop-in"),
        0o640,
    ) {
        eprintln!("Failed to write {}: {err}", imported_path.display());
        return 1;
    }
    let res = match rpc("daemon-reload", json!({})) {
        Ok(value) => value,
        Err(err) => {
            eprintln!("{err}");
            return 1;
        }
    };
    let ok = res.get("ok").and_then(|item| item.as_bool()).unwrap_or(false);
    if opts.json {
        let variables: Vec<String> = imported.keys().cloned().collect();
        println!(
            "{}",
            json!({
                "ok": ok,
                "path": imported_path.to_string_lossy(),
                "variables": variables,
            })
        );
    } else if !ok {
        eprintln!("Failed to reload service manager environment.");
    }
    if ok {
        0
    } else {
        1
    }
}

fn format_unit_row(unit: &Value) -> String {
    format!(
        "{:<32} {:<8} {:<11} {:<13} {}",
        json_str(unit, "name"),
        "loaded",
        json_str(unit, "active_state"),
        json_str(unit, "sub_state"),
        json_str(unit, "description")
    )
}

pub fn main(argv: &[String]) -> i32 {
    let (opts, pos) = match parse_args(argv) {
        Ok(value) => value,
        Err(code) => return code,
    };
    let cmd = pos.first().map(|item| item.as_str()).unwrap_or("list-units");
    let args: Vec<String> = if pos.len() > 1 {
        pos[1..].to_vec()
    } else {
        Vec::new()
    };

    match cmd {
        "reset-failed" => {
            if args.is_empty() {
                let res = match call_rpc("reset-failed", json!({"unit": ""})) {
                    Ok(value) => value,
                    Err(code) => return code,
                };
                if opts.json {
                    println!("{res}");
                }
                return 0;
            }
            let mut rc = 0;
            for raw in &args {
                let res = match call_rpc("reset-failed", json!({"unit": raw})) {
                    Ok(value) => value,
                    Err(code) => {
                        rc = code;
                        continue;
                    }
                };
                if !res.get("ok").and_then(|item| item.as_bool()).unwrap_or(false) {
                    eprintln!(
                        "{}",
                        handle_rpc_error(&res, &format!("Failed to reset-failed {raw}"))
                    );
                    rc = res
                        .get("code")
                        .and_then(|item| item.as_i64())
                        .unwrap_or(1) as i32;
                }
            }
            return rc;
        }
        "daemon-reload" => {
            let res = match call_rpc("daemon-reload", json!({})) {
                Ok(value) => value,
                Err(code) => return code,
            };
            if opts.json {
                println!("{res}");
            }
            return 0;
        }
        "is-system-running" => {
            if let Err(code) = call_rpc("ping", json!({})) {
                return code;
            }
            if !opts.quiet {
                println!("running");
            }
            return 0;
        }
        "show-environment" => {
            let res = match call_rpc("show-environment", json!({})) {
                Ok(value) => value,
                Err(code) => return code,
            };
            let env = res
                .get("environment")
                .and_then(|item| item.as_object())
                .cloned()
                .unwrap_or_default();
            if opts.json {
                println!("{}", serde_json::to_string_pretty(&env).unwrap_or_default());
                return 0;
            }
            let map: BTreeMap<String, String> = env
                .into_iter()
                .filter_map(|(key, value)| value.as_str().map(|text| (key, text.to_string())))
                .collect();
            for (key, value) in map {
                println!("{key}={value}");
            }
            return 0;
        }
        "import-environment" => return import_environment(&opts, &args),
        "default" | "start-enabled" => {
            let res = match call_rpc("start-enabled", json!({})) {
                Ok(value) => value,
                Err(code) => return code,
            };
            if opts.json {
                println!("{res}");
            }
            return 0;
        }
        "migrate-hap" | "migrate" => {
            let paths = get_paths();
            let res = match ensure_daemon(&paths) {
                Ok(value) => value,
                Err(err) => {
                    eprintln!("{err}");
                    return 1;
                }
            };
            if opts.json {
                println!("{res}");
            } else if !opts.quiet {
                println!("systemd-userd: running");
            }
            return 0;
        }
        "shutdown" | "exit" => {
            let res = match rpc_existing("shutdown", json!({})) {
                Ok(value) => value,
                Err(_) => json!({"ok": true, "note": "systemd-userd is not running"}),
            };
            if opts.json {
                println!("{res}");
            } else if !opts.quiet {
                println!("Shutting down.");
            }
            return 0;
        }
        "list-units" => {
            let res = match call_rpc("list-units", json!({})) {
                Ok(value) => value,
                Err(code) => return code,
            };
            let mut units = res
                .get("units")
                .and_then(|item| item.as_array())
                .cloned()
                .unwrap_or_default();
            if !opts.all {
                units.retain(|unit| {
                    json_str(unit, "active_state") != "inactive"
                        || json_str(unit, "enabled") == "enabled"
                });
            }
            if opts.json {
                println!("{}", serde_json::to_string_pretty(&units).unwrap_or_default());
                return 0;
            }
            if !opts.plain {
                println!(
                    "{:<32} {:<8} {:<11} {:<13} DESCRIPTION",
                    "UNIT", "LOAD", "ACTIVE", "SUB"
                );
            }
            for unit in &units {
                println!("{}", format_unit_row(unit));
            }
            return 0;
        }
        "list-unit-files" => {
            let res = match call_rpc("list-unit-files", json!({})) {
                Ok(value) => value,
                Err(code) => return code,
            };
            let units = res
                .get("units")
                .and_then(|item| item.as_array())
                .cloned()
                .unwrap_or_default();
            if opts.json {
                println!("{}", serde_json::to_string_pretty(&units).unwrap_or_default());
                return 0;
            }
            if !opts.plain {
                println!(
                    "{:<36} {:<10} PRESET",
                    "UNIT FILE", "STATE"
                );
            }
            for unit in &units {
                println!(
                    "{:<36} {:<10} enabled",
                    json_str(unit, "name"),
                    json_str(unit, "enabled")
                );
            }
            return 0;
        }
        "status" if args.is_empty() => {
            let res = match call_rpc("list-units", json!({})) {
                Ok(value) => value,
                Err(code) => return code,
            };
            let units = res
                .get("units")
                .and_then(|item| item.as_array())
                .cloned()
                .unwrap_or_default();
            if opts.json {
                println!("{}", serde_json::to_string_pretty(&units).unwrap_or_default());
                return 0;
            }
            for unit in &units {
                print_status_unit(unit);
            }
            return 0;
        }
        _ => {}
    }

    if args.is_empty() {
        eprintln!("Missing unit argument for '{cmd}'.");
        return 1;
    }

    match cmd {
        "start" | "stop" | "restart" | "reload" => {
            let mut rc = 0;
            for raw in &args {
                let res = match call_rpc(cmd, json!({"unit": raw})) {
                    Ok(value) => value,
                    Err(code) => {
                        rc = code;
                        continue;
                    }
                };
                if !res.get("ok").and_then(|item| item.as_bool()).unwrap_or(false) {
                    eprintln!(
                        "{}",
                        handle_rpc_error(&res, &format!("Failed to {cmd} {raw}"))
                    );
                    rc = res
                        .get("code")
                        .and_then(|item| item.as_i64())
                        .unwrap_or(1) as i32;
                }
            }
            return rc;
        }
        "enable" => {
            let mut rc = 0;
            for raw in &args {
                let res = match call_rpc("enable", json!({"unit": raw})) {
                    Ok(value) => value,
                    Err(code) => {
                        rc = code;
                        continue;
                    }
                };
                if !res.get("ok").and_then(|item| item.as_bool()).unwrap_or(false) {
                    eprintln!(
                        "{}",
                        handle_rpc_error(&res, &format!("Failed to enable {raw}"))
                    );
                    rc = res
                        .get("code")
                        .and_then(|item| item.as_i64())
                        .unwrap_or(1) as i32;
                    continue;
                }
                if opts.now {
                    let sres = match call_rpc("start", json!({"unit": raw})) {
                        Ok(value) => value,
                        Err(code) => {
                            rc = code;
                            continue;
                        }
                    };
                    if !sres.get("ok").and_then(|item| item.as_bool()).unwrap_or(false) {
                        eprintln!(
                            "{}",
                            handle_rpc_error(&sres, &format!("Failed to start {raw}"))
                        );
                        rc = sres
                            .get("code")
                            .and_then(|item| item.as_i64())
                            .unwrap_or(1) as i32;
                    }
                }
            }
            return rc;
        }
        "disable" => {
            let mut rc = 0;
            for raw in &args {
                if opts.now {
                    let _ = call_rpc("stop", json!({"unit": raw}));
                }
                let res = match call_rpc("disable", json!({"unit": raw})) {
                    Ok(value) => value,
                    Err(code) => {
                        rc = code;
                        continue;
                    }
                };
                if !res.get("ok").and_then(|item| item.as_bool()).unwrap_or(false) {
                    eprintln!(
                        "{}",
                        handle_rpc_error(&res, &format!("Failed to disable {raw}"))
                    );
                    rc = res
                        .get("code")
                        .and_then(|item| item.as_i64())
                        .unwrap_or(1) as i32;
                }
            }
            return rc;
        }
        "is-active" => {
            let res = match call_rpc("is-active", json!({"unit": args[0]})) {
                Ok(value) => value,
                Err(code) => return code,
            };
            if !opts.quiet {
                let state = res
                    .get("active_state")
                    .and_then(|item| item.as_str())
                    .unwrap_or("inactive");
                println!("{state}");
            }
            return res
                .get("code")
                .and_then(|item| item.as_i64())
                .unwrap_or(3) as i32;
        }
        "is-enabled" => {
            let res = match call_rpc("is-enabled", json!({"unit": args[0]})) {
                Ok(value) => value,
                Err(code) => return code,
            };
            if !opts.quiet {
                let state = res
                    .get("enabled")
                    .and_then(|item| item.as_str())
                    .unwrap_or("not-found");
                println!("{state}");
            }
            return res
                .get("code")
                .and_then(|item| item.as_i64())
                .unwrap_or(4) as i32;
        }
        "status" => {
            let mut rc = 0;
            for raw in &args {
                let res = match call_rpc("status", json!({"unit": raw})) {
                    Ok(value) => value,
                    Err(code) => {
                        rc = code.max(rc);
                        continue;
                    }
                };
                if !res.get("ok").and_then(|item| item.as_bool()).unwrap_or(false) {
                    let name = normalize_unit_name(raw);
                    eprintln!("Unit {name} could not be found.");
                    let code = res
                        .get("code")
                        .and_then(|item| item.as_i64())
                        .unwrap_or(4) as i32;
                    rc = rc.max(code);
                    continue;
                }
                let Some(unit) = res.get("unit") else {
                    continue;
                };
                if opts.json {
                    println!(
                        "{}",
                        serde_json::to_string_pretty(unit).unwrap_or_default()
                    );
                } else {
                    print_status_unit(unit);
                }
                if json_str(unit, "active_state") != "active" && rc == 0 {
                    rc = 3;
                }
            }
            return rc;
        }
        "show" => {
            let mut rc = 0;
            for raw in &args {
                let res = match call_rpc("show", json!({"unit": raw})) {
                    Ok(value) => value,
                    Err(code) => {
                        rc = code.max(rc);
                        continue;
                    }
                };
                if !res.get("ok").and_then(|item| item.as_bool()).unwrap_or(false) {
                    eprintln!("{}", handle_rpc_error(&res, "Unit not found."));
                    let code = res
                        .get("code")
                        .and_then(|item| item.as_i64())
                        .unwrap_or(4) as i32;
                    rc = rc.max(code);
                    continue;
                }
                let Some(unit) = res.get("unit") else {
                    continue;
                };
                let name = json_str(unit, "name");
                let pid = json_u64(unit, "pid").to_string();
                let props = vec![
                    ("Id", name.to_string()),
                    ("Names", name.to_string()),
                    ("Description", json_str(unit, "description").to_string()),
                    ("LoadState", "loaded".to_string()),
                    ("ActiveState", json_str(unit, "active_state").to_string()),
                    ("SubState", json_str(unit, "sub_state").to_string()),
                    ("MainPID", pid.clone()),
                    ("UnitFileState", json_str(unit, "enabled").to_string()),
                    ("FragmentPath", json_str(unit, "source").to_string()),
                    ("OverridePath", json_str(unit, "override_path").to_string()),
                    ("ServiceType", json_str(unit, "service_type").to_string()),
                    ("ErrorLogPath", json_str(unit, "error_log_path").to_string()),
                    (
                        "StartLimitHit",
                        if unit
                            .get("start_limit_hit")
                            .and_then(|item| item.as_bool())
                            .unwrap_or(false)
                        {
                            "yes".to_string()
                        } else {
                            "no".to_string()
                        },
                    ),
                    ("ExecMainPID", pid),
                    ("NRestarts", json_u64(unit, "restarts").to_string()),
                    (
                        "UptimeSeconds",
                        unit.get("uptime_seconds")
                            .and_then(|item| item.as_u64())
                            .map(|value| value.to_string())
                            .unwrap_or_default(),
                    ),
                    (
                        "MemoryBytes",
                        unit.get("memory_bytes")
                            .and_then(|item| item.as_u64())
                            .map(|value| value.to_string())
                            .unwrap_or_default(),
                    ),
                    (
                        "Kind",
                        unit.get("kind")
                            .and_then(|item| item.as_str())
                            .unwrap_or("service")
                            .to_string(),
                    ),
                    (
                        "TimerUnit",
                        unit.get("timer_unit")
                            .and_then(|item| item.as_str())
                            .unwrap_or("")
                            .to_string(),
                    ),
                    (
                        "Template",
                        if unit.get("template").and_then(|item| item.as_bool()).unwrap_or(false) {
                            "yes".to_string()
                        } else {
                            "no".to_string()
                        },
                    ),
                    (
                        "Requires",
                        unit.get("requires")
                            .and_then(|item| item.as_array())
                            .map(|items| {
                                items
                                    .iter()
                                    .filter_map(|item| item.as_str())
                                    .collect::<Vec<_>>()
                                    .join(" ")
                            })
                            .unwrap_or_default(),
                    ),
                    (
                        "After",
                        unit.get("after")
                            .and_then(|item| item.as_array())
                            .map(|items| {
                                items
                                    .iter()
                                    .filter_map(|item| item.as_str())
                                    .collect::<Vec<_>>()
                                    .join(" ")
                            })
                            .unwrap_or_default(),
                    ),
                    (
                        "ExecStart",
                        unit.get("exec_start")
                            .and_then(|item| item.as_array())
                            .map(|items| {
                                items
                                    .iter()
                                    .filter_map(|item| item.as_str())
                                    .collect::<Vec<_>>()
                                    .join(" ")
                            })
                            .unwrap_or_default(),
                    ),
                ];
                if opts.props.is_empty() {
                    for (key, value) in props {
                        println!("{key}={value}");
                    }
                } else {
                    for wanted in &opts.props {
                        for (key, value) in &props {
                            if key == wanted {
                                println!("{key}={value}");
                            }
                        }
                    }
                }
            }
            return rc;
        }
        _ => {}
    }

    eprintln!("Unknown command verb {cmd}.");
    1
}
