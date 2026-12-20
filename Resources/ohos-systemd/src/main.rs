mod common;
mod daemon;
mod diag;
mod journalctl;
mod provider;
mod systemctl;

use std::env;
use std::path::Path;

fn main() {
    let args: Vec<String> = env::args().collect();
    let argv0 = args
        .first()
        .and_then(|value| Path::new(value).file_name())
        .and_then(|value| value.to_str())
        .unwrap_or("")
        .to_lowercase();

    let code = if argv0.contains("journalctl") {
        journalctl::main(&args[1..])
    } else if argv0.contains("systemctl") {
        systemctl::main(&args[1..])
    } else if argv0.contains("systemd-userd") {
        daemon::main(&args[1..])
    } else if let Some(first) = args.get(1).map(|value| value.as_str()) {
        match first {
            "daemon" | "systemd-userd" => daemon::main(&args[2..]),
            "diag" => diag::main(&args[2..]),
            "provider" => provider::main(&args[2..]),
            "systemctl" => systemctl::main(&args[2..]),
            "journalctl" => journalctl::main(&args[2..]),
            "--version" | "-V" => {
                println!("ohos-systemd 0.1.0 (systemd 256 compatible)");
                0
            }
            "--help" | "-h" => {
                println!("Usage: systemctl --user <command> | journalctl --user | daemon [--autostart]");
                0
            }
            _ => systemctl::main(&args[1..]),
        }
    } else {
        systemctl::main(&args[1..])
    };
    std::process::exit(code);
}
