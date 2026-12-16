#!/usr/bin/env python3
"""Shared unit discovery, .service INI parser, and IPC client for ohos-systemd."""

import hashlib
import json
import os
import re
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HAP_BUNDLE = "com.social4hyq.harbor"
REAL_HOME = Path("/storage/Users/currentUser")


def _env_path(key, default):
    val = os.environ.get(key)
    return Path(val).expanduser() if val else Path(default).expanduser()


def get_paths():
    home = Path.home()
    prefix_env = os.environ.get("HOMEBREW_PREFIX")
    if prefix_env:
        prefix = Path(prefix_env)
    elif Path("/opt/harmonybrew/opt").is_dir():
        prefix = Path("/opt/harmonybrew")
    else:
        prefix = home / ".harmonybrew"

    config_home = _env_path("XDG_CONFIG_HOME", home / ".config")
    state_home = _env_path("XDG_STATE_HOME", home / ".local" / "state")
    runtime_base = _env_path("XDG_RUNTIME_DIR", state_home)

    user_units = config_home / "systemd" / "user"
    state_dir = state_home / "ohos-systemd"
    runtime_dir = runtime_base / "ohos-systemd"
    sock_tag = hashlib.sha256(str(state_dir).encode("utf-8")).hexdigest()[:16]

    return {
        "home": home,
        "prefix": prefix,
        "brew_opt": prefix / "opt",
        "config_home": config_home,
        "environment_d": config_home / "environment.d",
        "user_units": user_units,
        "wants_dir": user_units / "default.target.wants",
        "daemonbox_units": config_home / "daemonbox" / "units",
        "brew_exec_d": config_home / "brew-services" / "exec.d",
        "state_dir": state_dir,
        "log_dir": state_dir / "log",
        "runtime_dir": runtime_dir,
        "sock_addr": f"\0ohos-systemd-{sock_tag}",
        "daemon_pid": runtime_dir / "systemd-userd.pid",
        "daemon_owner": runtime_dir / "systemd-userd.owner",
        "daemon_log": state_dir / "systemd-userd.log",
    }


def normalize_unit_name(name):
    name = name.strip()
    if not name:
        return name
    if "." not in name:
        return f"{name}.service"
    return name


_ENV_NAME_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_ENV_ESCAPES = {"n": "\n", "r": "\r", "t": "\t", "\\": "\\", '"': '"'}


def is_valid_env_name(name):
    return bool(_ENV_NAME_RE.match(name or ""))


def _parse_env_value(val):
    val = val.strip()
    if len(val) >= 2 and val[0] == val[-1] and val[0] in ('"', "'"):
        inner = val[1:-1]
        if val[0] == "'":
            return inner
        out = []
        i = 0
        while i < len(inner):
            ch = inner[i]
            if ch == "\\" and i + 1 < len(inner) and inner[i + 1] in _ENV_ESCAPES:
                out.append(_ENV_ESCAPES[inner[i + 1]])
                i += 2
                continue
            out.append(ch)
            i += 1
        return "".join(out)
    return val


def _strip_quotes(val):
    return _parse_env_value(val)


def parse_env_text(text, target_env=None):
    env = target_env if target_env is not None else {}
    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line or line[0] in "#;":
            continue
        if line.startswith("export "):
            line = line[7:].lstrip()
        if "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        if not is_valid_env_name(key):
            continue
        env[key] = _parse_env_value(val)
    return env


def read_env_file(path):
    p = Path(path)
    try:
        if not p.is_file():
            return {}
        return parse_env_text(p.read_text(encoding="utf-8", errors="replace"))
    except OSError:
        return {}


def _format_env_value(value):
    val = str(value)
    needs_quote = (
        val != val.strip()
        or any(ch.isspace() or ch in '"\'\\#;' for ch in val)
    )
    if not needs_quote:
        return val
    escaped = (
        val.replace("\\", "\\\\")
        .replace('"', '\\"')
        .replace("\n", "\\n")
        .replace("\r", "\\r")
        .replace("\t", "\\t")
    )
    return f'"{escaped}"'


def write_env_file(path, env, header=None, mode=0o640):
    p = Path(path)
    p.parent.mkdir(parents=True, exist_ok=True)
    lines = []
    if header:
        lines.append(f"# {header}")
    for key in sorted(env):
        if not is_valid_env_name(key):
            continue
        lines.append(f"{key}={_format_env_value(env[key])}")
    text = "\n".join(lines) + ("\n" if lines else "")
    fd, tmp = tempfile.mkstemp(prefix=".env-", dir=str(p.parent))
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(text)
        os.replace(tmp, p)
    finally:
        try:
            if os.path.exists(tmp):
                os.unlink(tmp)
        except OSError:
            pass


def environment_d_dirs(paths=None):
    paths = paths or get_paths()
    config_home = paths.get("config_home")
    if config_home is None:
        config_home = _env_path("XDG_CONFIG_HOME", Path.home() / ".config")
    return [
        Path("/usr/lib/environment.d"),
        Path("/run/environment.d"),
        Path("/etc/environment.d"),
        Path(config_home) / "environment.d",
    ]


def load_environment_d(paths=None):
    env = {}
    for directory in environment_d_dirs(paths):
        try:
            if not directory.is_dir():
                continue
            for path in sorted(directory.glob("*.conf")):
                if not path.is_file():
                    continue
                env.update(read_env_file(path))
        except OSError:
            continue
    return env


def _parse_env_assignments(raw, target_env):
    for token in shlex.split(raw):
        if "=" in token:
            k, v = token.split("=", 1)
            target_env[k] = v


def _load_env_file(path_str, target_env):
    optional = path_str.startswith("-")
    p = Path(path_str[1:] if optional else path_str).expanduser()
    if not p.is_file():
        return
    target_env.update(read_env_file(p))


def parse_service_file(path, unit_name=None):
    """Parse a systemd .service INI file into a normalized unit dict."""
    p = Path(path)
    name = normalize_unit_name(unit_name or p.name)
    unit = {
        "name": name,
        "source": str(p),
        "description": name,
        "after": [],
        "requires": [],
        "type": "simple",
        "exec_start": [],
        "exec_stop": [],
        "working_directory": None,
        "environment": {},
        "restart": "no",
        "restart_sec": 1.0,
        "standard_output": None,
        "standard_error": None,
        "wanted_by": [],
    }
    section = None
    for raw_line in p.read_text(encoding="utf-8", errors="replace").splitlines():
        line = raw_line.strip()
        if not line or line.startswith("#") or line.startswith(";"):
            continue
        if line.startswith("[") and line.endswith("]"):
            section = line[1:-1].strip().lower()
            continue
        if "=" not in line or section is None:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        val = val.strip()

        if section == "unit":
            if key == "Description":
                unit["description"] = val
            elif key == "After":
                unit["after"].extend(normalize_unit_name(x) for x in val.split())
            elif key == "Requires":
                unit["requires"].extend(normalize_unit_name(x) for x in val.split())
        elif section == "service":
            if key == "Type":
                unit["type"] = val.lower()
            elif key == "ExecStart":
                unit["exec_start"] = shlex.split(val)
            elif key == "ExecStop":
                unit["exec_stop"] = shlex.split(val)
            elif key == "WorkingDirectory":
                unit["working_directory"] = os.path.expanduser(val)
            elif key == "Environment":
                _parse_env_assignments(val, unit["environment"])
            elif key == "EnvironmentFile":
                _load_env_file(val, unit["environment"])
            elif key == "Restart":
                unit["restart"] = val.lower()
            elif key == "RestartSec":
                try:
                    unit["restart_sec"] = max(0.1, float(val.rstrip("s")))
                except ValueError:
                    pass
            elif key == "StandardOutput":
                unit["standard_output"] = val
            elif key == "StandardError":
                unit["standard_error"] = val
        elif section == "install":
            if key == "WantedBy":
                unit["wanted_by"].extend(val.split())
    return unit


def _parse_exec_json(path):
    p = Path(path)
    data = json.loads(p.read_text(encoding="utf-8"))
    raw_name = data.get("name") or p.stem
    name = normalize_unit_name(raw_name)
    cmd = []
    if data.get("bin"):
        cmd = [str(data["bin"])] + [str(a) for a in data.get("args", [])]
    return {
        "name": name,
        "source": str(p),
        "description": data.get("description") or name,
        "after": [],
        "requires": [],
        "type": "simple",
        "exec_start": cmd,
        "exec_stop": [],
        "working_directory": data.get("working_dir"),
        "environment": {str(k): str(v) for k, v in (data.get("env") or {}).items()},
        "restart": "always" if data.get("keep_alive") else "no",
        "restart_sec": 1.0,
        "standard_output": f"append:{data['log']}" if data.get("log") else None,
        "standard_error": f"append:{data['log']}" if data.get("log") else None,
        "wanted_by": ["default.target"],
    }


def _brew_service_unit_name(path):
    """Map sh.brew.<formula>.service / homebrew.<formula>.service -> <formula>.service."""
    stem = Path(path).stem
    for prefix in ("sh.brew.", "homebrew."):
        if stem.startswith(prefix):
            return f"{stem[len(prefix):]}.service"
    return normalize_unit_name(Path(path).name)


def discover_units():
    """Discover all units in priority order (user units override opt/legacy)."""
    paths = get_paths()
    units = {}

    if paths["brew_exec_d"].is_dir():
        for p in sorted(paths["brew_exec_d"].glob("*.json")):
            try:
                u = _parse_exec_json(p)
                if u["exec_start"]:
                    units[u["name"]] = u
            except Exception:
                pass

    if paths["daemonbox_units"].is_dir():
        for p in sorted(paths["daemonbox_units"].glob("*.service")):
            try:
                u = parse_service_file(p)
                if u["exec_start"]:
                    units[u["name"]] = u
            except Exception:
                pass

    if paths["brew_opt"].is_dir():
        for opt_dir in sorted(paths["brew_opt"].iterdir()):
            if not opt_dir.is_dir():
                continue
            for pat in ("sh.brew.*.service", "homebrew.*.service"):
                for p in sorted(opt_dir.glob(pat)):
                    try:
                        u = parse_service_file(p, _brew_service_unit_name(p))
                        if u["exec_start"]:
                            units[u["name"]] = u
                    except Exception:
                        pass

    if paths["user_units"].is_dir():
        for p in sorted(paths["user_units"].glob("*.service")):
            if p.is_dir():
                continue
            try:
                u = parse_service_file(p)
                if u["exec_start"]:
                    units[u["name"]] = u
            except Exception:
                pass

    return units


def resolve_log_path(unit, paths=None):
    paths = paths or get_paths()
    spec = unit.get("standard_output")
    if spec:
        for prefix in ("append:", "file:"):
            if spec.startswith(prefix):
                return Path(os.path.expanduser(spec[len(prefix):]))
        if spec.startswith("/"):
            return Path(spec)
    return paths["log_dir"] / f"{unit['name']}.log"


def _send_once(sock_addr, payload):
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
        s.settimeout(15.0)
        s.connect(sock_addr)
        s.sendall((json.dumps(payload) + "\n").encode("utf-8"))
        chunks = []
        while True:
            data = s.recv(65536)
            if not data:
                break
            chunks.append(data)
            if b"\n" in data:
                break
        raw = b"".join(chunks).decode("utf-8").strip()
        if not raw:
            raise RuntimeError("empty response from systemd-userd")
        return json.loads(raw.splitlines()[0])


def _hap_descriptor_installed(paths):
    for prefix in (paths["prefix"], REAL_HOME / ".harmonybrew", Path("/opt/harmonybrew")):
        if (prefix / "opt" / "harbor-desktop" / "share" / "harbor-desktop"
                / "ohos" / "app.json").is_file():
            return True
    return False


def _should_use_hap(paths):
    return (
        os.environ.get("OHOS_SYSTEMD_NO_HAP") != "1"
        and paths["home"] == REAL_HOME
        and _hap_descriptor_installed(paths)
    )


def _daemon_owner(paths):
    try:
        info = json.loads(paths["daemon_owner"].read_text(encoding="utf-8"))
        pid_text = paths["daemon_pid"].read_text(encoding="utf-8").strip()
        if info.get("pid") == int(pid_text):
            return info.get("owner", "")
    except Exception:
        pass
    return ""


def _aa_binary():
    return shutil.which("aa") or next(
        (p for p in ("/usr/bin/aa", "/system/bin/aa") if os.path.isfile(p)), None
    )


def _aa_start_hap():
    """Start/show the HAP hidden in the tray. `aa start` exits 0 even when the
    bundle is not installed, so inspect its diagnostic output instead.
    """
    aa = _aa_binary()
    if not aa:
        return False
    try:
        proc = subprocess.run(
            [aa, "start", "-a", "EntryAbility", "-b", HAP_BUNDLE, "--pb", "hide", "true"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=5,
        )
    except Exception:
        return False
    output = (proc.stdout or "") + (proc.stderr or "")
    return "start ability successfully" in output


def _wait_for_ping(paths, timeout):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        try:
            return _send_once(paths["sock_addr"], {"cmd": "ping"})
        except OSError:
            pass
        time.sleep(0.1)
    return None


def _shutdown_daemon(paths, timeout=15.0):
    try:
        _send_once(paths["sock_addr"], {"cmd": "shutdown"})
    except Exception:
        pass
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if not paths["daemon_pid"].exists():
            try:
                _send_once(paths["sock_addr"], {"cmd": "ping"})
            except OSError:
                return True
        time.sleep(0.1)
    try:
        pid = int(paths["daemon_pid"].read_text(encoding="utf-8").strip())
        os.kill(pid, 15)
    except Exception:
        pass
    return False


def _spawn_shell_daemon(paths, autostart=False):
    daemon_script = Path(__file__).resolve().parent / "systemd-userd.py"
    paths["runtime_dir"].mkdir(parents=True, exist_ok=True)
    paths["state_dir"].mkdir(parents=True, exist_ok=True)
    log_f = open(paths["daemon_log"], "a", encoding="utf-8")
    env = os.environ.copy()
    env["OHOS_SYSTEMD_OWNER"] = "shell"
    cmd = [sys.executable, str(daemon_script)]
    if autostart:
        cmd.append("--autostart")
    try:
        subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=log_f,
            stderr=log_f,
            start_new_session=True,
            close_fds=True,
            env=env,
        )
    finally:
        log_f.close()

    deadline = time.monotonic() + 5.0
    while time.monotonic() < deadline:
        try:
            return _send_once(paths["sock_addr"], {"cmd": "ping"})
        except OSError:
            pass
        time.sleep(0.05)
    raise RuntimeError(f"systemd-userd failed to start (log: {paths['daemon_log']})")


def ensure_daemon(paths=None):
    paths = paths or get_paths()
    sock_addr = paths["sock_addr"]
    try:
        existing = _send_once(sock_addr, {"cmd": "ping"})
    except OSError:
        existing = None

    use_hap = _should_use_hap(paths)
    if existing is not None:
        if use_hap and _daemon_owner(paths) != "hap":
            # Migrate a legacy shell-hosted daemon into the HAP cgroup. Launch
            # the HAP first so an absent/broken app never kills live services.
            if _aa_start_hap():
                _shutdown_daemon(paths)
                _wait_for_ping(paths, 1.0)
                _aa_start_hap()
                hap_ping = _wait_for_ping(paths, 8.0)
                if hap_ping is not None:
                    return hap_ping
                # HAP failed after the old daemon stopped; restore via shell.
                return _spawn_shell_daemon(paths, autostart=True)
        return existing

    if use_hap and _aa_start_hap():
        hap_ping = _wait_for_ping(paths, 8.0)
        if hap_ping is not None:
            return hap_ping
    return _spawn_shell_daemon(paths, autostart=False)


def rpc(cmd, **params):
    paths = get_paths()
    ensure_daemon(paths)
    return _send_once(paths["sock_addr"], {"cmd": cmd, **params})


def rpc_existing(cmd, **params):
    paths = get_paths()
    return _send_once(paths["sock_addr"], {"cmd": cmd, **params})
