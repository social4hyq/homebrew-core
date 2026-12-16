#!/usr/bin/env python3
"""systemctl — user-mode systemctl compatibility CLI for HarmonyOS PC."""

import json
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from systemd_common import (  # noqa: E402
    ensure_daemon,
    get_paths,
    is_valid_env_name,
    normalize_unit_name,
    read_env_file,
    rpc,
    rpc_existing,
    write_env_file,
)

HELP = """systemctl [OPTIONS...] COMMAND [UNIT...]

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
"""


def _show_props(unit):
    load_state = "loaded"
    sub = unit["sub_state"]
    active = unit["active_state"]
    return {
        "Id": unit["name"],
        "Names": unit["name"],
        "Description": unit["description"],
        "LoadState": load_state,
        "ActiveState": active,
        "SubState": sub,
        "MainPID": str(unit["pid"]),
        "UnitFileState": unit["enabled"],
        "FragmentPath": unit["source"],
        "ExecMainPID": str(unit["pid"]),
        "NRestarts": str(unit["restarts"]),
        "ExecStart": " ".join(unit["exec_start"]),
    }


def _print_status_unit(u):
    dot = "●" if u["active_state"] == "active" else "○"
    print(f"{dot} {u['name']} - {u['description']}")
    print(f"     Loaded: loaded ({u['source']}; {u['enabled']})")
    pid_info = f" (PID {u['pid']})" if u["pid"] else ""
    print(f"     Active: {u['active_state']} ({u['sub_state']}){pid_info}")
    print(f"   Restarts: {u['restarts']}")
    print(f"        Log: {u['log_path']}")


def _parse_args(argv):
    opts = {
        "quiet": False,
        "now": False,
        "all": False,
        "plain": False,
        "json": False,
        "props": [],
    }
    pos = []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--user" or a == "--no-pager" or a.startswith("--type="):
            pass
        elif a == "--system":
            print("System-wide systemd is unavailable on HarmonyOS PC; use --user.", file=sys.stderr)
            sys.exit(1)
        elif a in ("-h", "--help"):
            print(HELP)
            sys.exit(0)
        elif a == "--version":
            print("systemd 256 (ohos-systemd 0.1.0)")
            sys.exit(0)
        elif a in ("-q", "--quiet"):
            opts["quiet"] = True
        elif a == "--now":
            opts["now"] = True
        elif a in ("-a", "--all"):
            opts["all"] = True
        elif a == "--plain":
            opts["plain"] = True
        elif a == "--json":
            opts["json"] = True
        elif a == "-p" and i + 1 < len(argv):
            i += 1
            opts["props"].extend(argv[i].split(","))
        elif a.startswith("--property="):
            opts["props"].extend(a.split("=", 1)[1].split(","))
        elif a in ("-t", "--type") and i + 1 < len(argv):
            i += 1
        elif a.startswith("-"):
            pass
        else:
            pos.append(a)
        i += 1
    return opts, pos


_VOLATILE_ENV_KEYS = {
    "_", "PWD", "OLDPWD", "SHLVL", "TERM", "COLORTERM", "LINES", "COLUMNS",
    "PS1", "PS2", "PROMPT", "RANDOM", "SECONDS", "EPOCHSECONDS", "EPOCHREALTIME",
    "TMUX", "TMUX_PANE", "STY",
}
_VOLATILE_ENV_PREFIXES = (
    "SSH_CONNECTION", "SSH_CLIENT", "SSH_TTY", "ITERM_", "KITTY_",
    "WEZTERM_", "I3SOCK", "SWAYSOCK",
)


def _is_volatile_env(key):
    if key in _VOLATILE_ENV_KEYS:
        return True
    return any(key.startswith(prefix) for prefix in _VOLATILE_ENV_PREFIXES)


def _import_environment(opts, names):
    imported_path = get_paths()["config_home"] / "environment.d" / "10-harbor-imported.conf"
    imported = read_env_file(imported_path)
    if names:
        for name in names:
            if not is_valid_env_name(name):
                print(f"Invalid environment variable name: {name}", file=sys.stderr)
                return 1
        for name in names:
            if name in os.environ:
                imported[name] = os.environ[name]
            else:
                imported.pop(name, None)
    else:
        imported = {
            key: val for key, val in os.environ.items()
            if is_valid_env_name(key) and not _is_volatile_env(key)
        }
    write_env_file(
        imported_path,
        imported,
        header="Generated by systemctl --user import-environment; environment.d drop-in",
    )
    res = rpc("daemon-reload")
    ok = bool(res.get("ok"))
    if opts["json"]:
        print(json.dumps({
            "ok": ok,
            "path": str(imported_path),
            "variables": sorted(imported),
        }))
    elif not ok:
        print("Failed to reload service manager environment.", file=sys.stderr)
    return 0 if ok else 1


def main(argv=None):
    opts, pos = _parse_args(sys.argv[1:] if argv is None else argv)
    cmd = pos[0] if pos else "list-units"
    args = pos[1:]

    if cmd == "daemon-reload":
        res = rpc("daemon-reload")
        if opts["json"]:
            print(json.dumps(res))
        return 0

    if cmd == "is-system-running":
        rpc("ping")
        if not opts["quiet"]:
            print("running")
        return 0

    if cmd == "show-environment":
        res = rpc("show-environment")
        env = res.get("environment", {})
        if opts["json"]:
            print(json.dumps(env, indent=2))
            return 0
        for k, v in sorted(env.items()):
            print(f"{k}={v}")
        return 0

    if cmd == "import-environment":
        return _import_environment(opts, args)

    if cmd in ("default", "start-enabled"):
        res = rpc("start-enabled")
        if opts["json"]:
            print(json.dumps(res))
        return 0

    if cmd in ("migrate-hap", "migrate"):
        res = ensure_daemon()
        if opts["json"]:
            print(json.dumps(res))
        elif not opts["quiet"]:
            print("systemd-userd: running")
        return 0

    if cmd in ("shutdown", "exit"):
        try:
            res = rpc_existing("shutdown")
        except OSError:
            res = {"ok": True, "note": "systemd-userd is not running"}
        if opts["json"]:
            print(json.dumps(res))
        elif not opts["quiet"]:
            print("Shutting down.")
        return 0

    if cmd == "list-units":
        res = rpc("list-units")
        units = res.get("units", [])
        if not opts["all"]:
            units = [u for u in units if u["active_state"] != "inactive" or u["enabled"] == "enabled"]
        if opts["json"]:
            print(json.dumps(units, indent=2))
            return 0
        if not opts["plain"]:
            print(f"{'UNIT':<32} {'LOAD':<8} {'ACTIVE':<11} {'SUB':<13} DESCRIPTION")
        for u in units:
            print(f"{u['name']:<32} {'loaded':<8} {u['active_state']:<11} {u['sub_state']:<13} {u['description']}")
        return 0

    if cmd == "list-unit-files":
        res = rpc("list-unit-files")
        units = res.get("units", [])
        if opts["json"]:
            print(json.dumps(units, indent=2))
            return 0
        if not opts["plain"]:
            print(f"{'UNIT FILE':<36} {'STATE':<10} PRESET")
        for u in units:
            print(f"{u['name']:<36} {u['enabled']:<10} enabled")
        return 0

    if cmd == "status" and not args:
        res = rpc("list-units")
        units = res.get("units", [])
        if opts["json"]:
            print(json.dumps(units, indent=2))
            return 0
        for u in units:
            _print_status_unit(u)
        return 0

    if not args:
        print(f"Missing unit argument for '{cmd}'.", file=sys.stderr)
        return 1

    if cmd in ("start", "stop", "restart", "reload"):
        rc = 0
        for raw in args:
            res = rpc(cmd, unit=raw)
            if not res.get("ok"):
                print(res.get("error", f"Failed to {cmd} {raw}"), file=sys.stderr)
                rc = res.get("code", 1)
        return rc

    if cmd == "enable":
        rc = 0
        for raw in args:
            res = rpc("enable", unit=raw)
            if not res.get("ok"):
                print(res.get("error", f"Failed to enable {raw}"), file=sys.stderr)
                rc = res.get("code", 1)
                continue
            if opts["now"]:
                sres = rpc("start", unit=raw)
                if not sres.get("ok"):
                    print(sres.get("error", f"Failed to start {raw}"), file=sys.stderr)
                    rc = sres.get("code", 1)
        return rc

    if cmd == "disable":
        rc = 0
        for raw in args:
            if opts["now"]:
                rpc("stop", unit=raw)
            res = rpc("disable", unit=raw)
            if not res.get("ok"):
                print(res.get("error", f"Failed to disable {raw}"), file=sys.stderr)
                rc = res.get("code", 1)
        return rc

    if cmd == "is-active":
        res = rpc("is-active", unit=args[0])
        if not opts["quiet"]:
            print(res.get("active_state", "inactive"))
        return res.get("code", 3)

    if cmd == "is-enabled":
        res = rpc("is-enabled", unit=args[0])
        if not opts["quiet"]:
            print(res.get("enabled", "not-found"))
        return res.get("code", 4)

    if cmd == "status":
        rc = 0
        for raw in args:
            res = rpc("status", unit=raw)
            if not res.get("ok"):
                print(res.get("error", f"Unit {normalize_unit_name(raw)} could not be found."), file=sys.stderr)
                rc = max(rc, res.get("code", 4))
                continue
            u = res["unit"]
            if opts["json"]:
                print(json.dumps(u, indent=2))
            else:
                _print_status_unit(u)
            if u["active_state"] != "active" and rc == 0:
                rc = 3
        return rc

    if cmd == "show":
        rc = 0
        for raw in args:
            res = rpc("show", unit=raw)
            if not res.get("ok"):
                print(res.get("error", f"Unit {normalize_unit_name(raw)} could not be found."), file=sys.stderr)
                rc = res.get("code", 4)
                continue
            props = _show_props(res["unit"])
            if opts["props"]:
                for k in opts["props"]:
                    if k in props:
                        print(f"{k}={props[k]}")
            else:
                for k, v in props.items():
                    print(f"{k}={v}")
        return rc

    print(f"Unknown command verb {cmd}.", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
