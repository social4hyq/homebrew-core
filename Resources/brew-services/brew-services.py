#!/usr/bin/env python3
"""brew-services — brew services replacement backed by ohos-systemd.

Delegates all process supervision, restart-on-crash, and log management to
`ohos-systemd` (`systemctl --user` / `systemd-userd`) so there is a single
supervisor process tree on HarmonyOS PC.

Subcommands:
  list [--json]         List all services and their status
  start <name>|--all    Start (and enable) service(s)
  stop <name>|--all     Stop (and disable) service(s)
  restart <name>|--all  Restart service(s)
  run <name>            Run service in foreground for debugging
  status [name]         Show status for one or all services
  info <name>           Show unit details (Command/Log/Pid/Restarts)
  discover              List discovered service units
  cleanup [--prune]     Remove broken unit symlinks
"""

import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

HOME = Path.home()
PREFIX = Path(
    os.environ.get("HOMEBREW_PREFIX")
    or ("/opt/harmonybrew" if Path("/opt/harmonybrew/opt").is_dir() else str(HOME / ".harmonybrew"))
)
WANTS_DIR = Path(os.environ.get("XDG_CONFIG_HOME") or (HOME / ".config")) / "systemd" / "user" / "default.target.wants"


def _systemctl_bin():
    return os.environ.get("OHOS_SYSTEMCTL") or shutil.which("systemctl") or str(PREFIX / "bin" / "systemctl")


def _run_ctl(args, check=True):
    res = subprocess.run(
        [_systemctl_bin(), "--user", *args],
        capture_output=True,
        text=True,
    )
    if check and res.returncode != 0:
        msg = (res.stderr or res.stdout).strip()
        if msg:
            print(msg, file=sys.stderr)
        sys.exit(res.returncode)
    return res


def _short_name(unit_name):
    return unit_name[:-len(".service")] if unit_name.endswith(".service") else unit_name


def _list_units():
    res = _run_ctl(["list-unit-files", "--json"])
    return json.loads(res.stdout)


def _status_label(u):
    if u.get("active_state") in ("active", "activating"):
        return "started"
    return "stopped"


def cmd_list(args):
    units = _list_units()
    rows = [
        {"name": _short_name(u["name"]), "status": _status_label(u), "pid": u.get("pid", 0)}
        for u in units
    ]
    if "--json" in args:
        print(json.dumps(rows, indent=2))
        return
    print(f"{'Name':<20} {'Status':<12} PID")
    print(f"{'-' * 19:<20} {'-' * 11:<12} ---")
    for r in rows:
        pid_str = str(r["pid"]) if r["pid"] else "-"
        print(f"{r['name']:<20} {r['status']:<12} {pid_str}")


def _resolve_targets(args):
    if not args:
        print("ERR missing service name (or --all)", file=sys.stderr)
        sys.exit(2)
    if args[0] == "--all":
        return [_short_name(u["name"]) for u in _list_units()]
    return args


def cmd_start(args):
    for name in _resolve_targets(args):
        _run_ctl(["enable", "--now", name])
        print(f"==> Successfully started `{name}`")


def cmd_stop(args):
    for name in _resolve_targets(args):
        _run_ctl(["disable", "--now", name])
        print(f"==> Successfully stopped `{name}`")


def cmd_restart(args):
    for name in _resolve_targets(args):
        _run_ctl(["restart", name])
        print(f"==> Successfully restarted `{name}`")


def cmd_status(args):
    units = _list_units()
    by_name = {_short_name(u["name"]): u for u in units}
    targets = args if args else sorted(by_name)
    for name in targets:
        u = by_name.get(_short_name(name))
        if not u:
            print(f"{name}: unknown")
            continue
        st = _status_label(u)
        pid_info = f" (pid {u['pid']})" if u.get("pid") else ""
        print(f"{_short_name(u['name'])}: {st}{pid_info}")


def cmd_info(args):
    if not args:
        print("ERR missing service name", file=sys.stderr)
        sys.exit(2)
    res = _run_ctl(["status", "--json", args[0]], check=False)
    if res.returncode not in (0, 3):
        msg = (res.stderr or res.stdout).strip()
        if msg:
            print(msg, file=sys.stderr)
        sys.exit(res.returncode)
    u = json.loads(res.stdout)
    print(f"Name:     {_short_name(u['name'])}")
    print(f"Unit:     {u['source']}")
    print(f"Enabled:  {u['enabled']}")
    print(f"Status:   {_status_label(u)} ({u['active_state']}/{u['sub_state']})")
    print(f"Command:  {' '.join(u.get('exec_start', []))}")
    print(f"Log:      {u.get('log_path', '-')}")
    print(f"Pid:      {u.get('pid') or '-'}")
    print(f"Restarts: {u.get('restarts', 0)}")


def cmd_run(args):
    if not args:
        print("ERR missing service name", file=sys.stderr)
        sys.exit(2)
    res = _run_ctl(["status", "--json", args[0]], check=False)
    if res.returncode not in (0, 3):
        sys.exit(res.returncode)
    u = json.loads(res.stdout)
    cmd = u.get("exec_start") or []
    if not cmd:
        print(f"ERR {args[0]} has no ExecStart", file=sys.stderr)
        sys.exit(1)
    os.execvp(cmd[0], cmd)


def cmd_discover():
    units = _list_units()
    print(f"Discovered {len(units)} service(s) via ohos-systemd:")
    for u in units:
        mark = "x" if u["enabled"] == "enabled" else " "
        print(f" [{mark}] {_short_name(u['name']):<20} {u['source']}")


def cmd_cleanup():
    removed = 0
    if WANTS_DIR.is_dir():
        for link in sorted(WANTS_DIR.iterdir()):
            if link.is_symlink() and not link.exists():
                link.unlink()
                print(f"Removed broken unit link: {link.name}")
                removed += 1
    if not removed:
        print("All service links are clean.")


def main():
    argv = sys.argv[1:]
    if not argv or argv[0] in ("-h", "--help", "help"):
        print(__doc__)
        return
    sub, rest = argv[0], argv[1:]
    if sub == "list":
        cmd_list(rest)
    elif sub == "start":
        cmd_start(rest)
    elif sub == "stop":
        cmd_stop(rest)
    elif sub == "restart":
        cmd_restart(rest)
    elif sub == "status":
        cmd_status(rest)
    elif sub == "info":
        cmd_info(rest)
    elif sub == "run":
        cmd_run(rest)
    elif sub == "discover":
        cmd_discover()
    elif sub == "cleanup":
        cmd_cleanup()
    else:
        print(f"ERR unknown subcommand: {sub}", file=sys.stderr)
        print(__doc__)
        sys.exit(2)


if __name__ == "__main__":
    main()
