use crate::common::{discover_units, get_paths, normalize_unit_name, resolve_log_path};
use std::fs;
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::PathBuf;
use std::thread;
use std::time::Duration;

const HELP: &str = "journalctl [OPTIONS...]

View logs for ohos-systemd user units.

Options:
  --user              Show user unit logs (default)
  -u, --unit=UNIT     Show logs for the specified unit
  -n, --lines=N       Number of journal entries to show (default: 50)
  -f, --follow        Follow the journal
  --no-pager          Do not pipe output into a pager
  -h, --help          Show this help
";

struct Args {
    unit: Option<String>,
    lines: usize,
    follow: bool,
}

fn parse_args(argv: &[String]) -> Result<Args, i32> {
    let mut parsed = Args {
        unit: None,
        lines: 50,
        follow: false,
    };
    let mut i = 0;
    while i < argv.len() {
        let arg = &argv[i];
        if arg == "-h" || arg == "--help" {
            print!("{HELP}");
            return Err(0);
        } else if arg == "--user" || arg == "--no-pager" {
            // accepted compatibility options
        } else if (arg == "-u" || arg == "--unit") && i + 1 < argv.len() {
            i += 1;
            parsed.unit = Some(argv[i].clone());
        } else if let Some(rest) = arg.strip_prefix("--unit=") {
            parsed.unit = Some(rest.to_string());
        } else if (arg == "-n" || arg == "--lines") && i + 1 < argv.len() {
            i += 1;
            parsed.lines = argv[i].parse().unwrap_or(50);
        } else if let Some(rest) = arg.strip_prefix("--lines=") {
            parsed.lines = rest.parse().unwrap_or(50);
        } else if arg == "-f" || arg == "--follow" {
            parsed.follow = true;
        }
        i += 1;
    }
    Ok(parsed)
}

fn tail_lines(path: &PathBuf, count: usize) -> Vec<String> {
    let bytes = match fs::read(path) {
        Ok(data) => data,
        Err(_) => return Vec::new(),
    };
    let text = String::from_utf8_lossy(&bytes);
    let lines: Vec<String> = text.lines().map(|line| line.to_string()).collect();
    if count == 0 || lines.len() <= count {
        lines
    } else {
        lines[lines.len() - count..].to_vec()
    }
}

pub fn main(argv: &[String]) -> i32 {
    let args = match parse_args(argv) {
        Ok(value) => value,
        Err(code) => return code,
    };
    let paths = get_paths();
    let log_path = if let Some(unit_arg) = &args.unit {
        let name = normalize_unit_name(unit_arg);
        let units = discover_units();
        if let Some(unit) = units.get(&name) {
            resolve_log_path(unit, &paths)
        } else {
            paths.log_dir.join(format!("{name}.log"))
        }
    } else {
        paths.daemon_log.clone()
    };

    if !log_path.is_file() {
        println!("-- No entries ({}) --", log_path.display());
        if !args.follow {
            return 0;
        }
    }

    for line in tail_lines(&log_path, args.lines) {
        println!("{line}");
    }
    if !args.follow {
        return 0;
    }

    while !log_path.is_file() {
        thread::sleep(Duration::from_millis(200));
    }
    let Ok(mut file) = fs::File::open(&log_path) else {
        return 0;
    };
    let _ = file.seek(SeekFrom::End(0));
    let mut buffer = [0u8; 4096];
    loop {
        match file.read(&mut buffer) {
            Ok(0) => {
                thread::sleep(Duration::from_millis(200));
            }
            Ok(n) => {
                let _ = std::io::stdout().write_all(&buffer[..n]);
                let _ = std::io::stdout().flush();
            }
            Err(_) => {
                thread::sleep(Duration::from_millis(200));
            }
        }
    }
}
