class BrewServices < Formula
  desc "Drop-in brew services replacement for HarmonyOS PC: pure-CLI service manager"
  homepage "https://github.com/social4hyq/homebrew-core"
  url "https://github.com/social4hyq/homebrew-core/archive/1813872eb245924df49b0fcf040045654302fed1.tar.gz"
  version "0.1.0"
  sha256 "8c888f1ca934ace35985b1513b24af5e4ed5dd983ead9b158cf47e19050ede51"
  license "MIT"
  revision 2

  bottle do
    root_url "https://atomgit.com/social4hyq/homebrew-core/releases/download/brew-services-v0.1.0-r5"
    sha256 cellar: :any_skip_relocation, arm64_ohos: "fec58578f4fb1f3f10f8db0560da99130058eca86d4ebb42b470d63877bbf353"
  end

  # The manager is a tap-owned script shipped inline in this single-file
  # formula: non-desktop formulas keep out of Resources/, and a pure CLI
  # needs no HAP build (the host shell spawns the services directly).
  depends_on "python@3.15"

  def install
    (libexec/"brew-services").mkpath
    (libexec/"brew-services/brew-services.py").write <<~'PYTHON_SCRIPT'
      #!/usr/bin/env python3
      """brew-services — brew services 的鸿蒙替代（纯 CLI 服务管理器）。

      `brew services` 在 OpenHarmony 上不可用；本命令以相同的使用方式直接在宿主侧
      管理常驻服务：拉起、停止、重启、状态查询，无需任何 HAP 或 GUI。

      子命令：
        list [--json]         列出所有服务状态（默认）
        start <name>|--all    启动服务（并标记为启用）
        stop <name>|--all     停止服务（并标记为禁用）
        restart <name>|--all  重启服务
        run <name>            前台运行一次（调试用，Ctrl+C 结束）
        status [name]         单个或全部服务状态
        info <name>           服务详情（Command/Log/Env）
        discover              列出所有会被自动纳入的服务来源
        cleanup [--prune]     清理 brew 已卸载 formula 的失效服务

      服务来源：<Harmonybrew 前缀>/opt/*/sh.brew.*.service、~/.config/daemonbox/units/*.service
               以及 ~/.config/brew-services/exec.d/*.json
      状态：  ~/.config/brew-services/state.json（禁用清单）、pid/（pidfile）、log/（默认日志）
      迁移：  首次运行自动导入 ~/.config/harbor 的旧状态与 exec.d（Harbor HAP 时代的配置）。
      """

      import glob
      import json
      import os
      import signal
      import subprocess
      import sys
      import time

      HOME = os.path.expanduser("~")
      # Harmonybrew lives under HOME today; a future system-wide install uses
      # /opt/harmonybrew. Use whichever prefix actually contains brew.
      PREFIX = os.environ.get("HOMEBREW_PREFIX")
      if not PREFIX:
          PREFIX = "/opt/harmonybrew" if os.path.isdir("/opt/harmonybrew/opt") else os.path.join(HOME, ".harmonybrew")
      BREW_OPT = os.path.join(PREFIX, "opt")
      CELLAR = os.path.join(PREFIX, "Cellar")
      CONFIG_DIR = os.path.join(HOME, ".config", "brew-services")
      STATE = os.path.join(CONFIG_DIR, "state.json")
      EXEC_DIR = os.path.join(CONFIG_DIR, "exec.d")
      PID_DIR = os.path.join(CONFIG_DIR, "pid")
      LOG_DIR = os.path.join(CONFIG_DIR, "log")
      MANUAL_UNITS = os.path.expanduser("~/.config/daemonbox/units")
      # Harbor HAP 时代的旧位置（只读迁移源，不再使用）
      LEGACY_DIR = os.path.join(HOME, ".config", "harbor")
      LEGACY_STATE = os.path.join(LEGACY_DIR, "state.json")
      LEGACY_EXEC_DIR = os.path.join(LEGACY_DIR, "exec.d")
      LEGACY_APPS = os.path.join(LEGACY_DIR, "apps.json")

      TERM_TIMEOUT = 2.0
      KILL_TIMEOUT = 1.0


      # ---------- 配置与迁移 ----------

      def _read_json(path, default):
          try:
              with open(path, encoding="utf-8") as f:
                  return json.load(f)
          except (OSError, json.JSONDecodeError):
              return default


      def _write_json(path, obj):
          os.makedirs(os.path.dirname(path), exist_ok=True)
          with open(path, "w", encoding="utf-8") as f:
              json.dump(obj, f, indent=2, ensure_ascii=False)
              f.write("\n")


      def migrate_legacy():
          """一次性导入 Harbor HAP 时代的配置：exec.d、禁用清单、legacy apps.json。"""
          if os.path.exists(STATE):
              return  # 新配置已存在，不再迁移
          os.makedirs(EXEC_DIR, exist_ok=True)
          disabled = []
          if os.path.isdir(LEGACY_EXEC_DIR):
              for src in sorted(glob.glob(os.path.join(LEGACY_EXEC_DIR, "*.json"))):
                  dst = os.path.join(EXEC_DIR, os.path.basename(src))
                  try:
                      with open(src, encoding="utf-8") as f:
                          data = f.read()
                      with open(dst, "w", encoding="utf-8") as f:
                          f.write(data)
                  except OSError:
                      pass
          legacy_state = _read_json(LEGACY_STATE, {})
          if isinstance(legacy_state, dict):
              disabled = list(legacy_state.get("disabled", []))
          legacy_apps = _read_json(LEGACY_APPS, None)
          if isinstance(legacy_apps, dict):
              for app in legacy_apps.get("apps", []):
                  if app.get("type") != "unit" and app.get("bin"):
                      _write_json(os.path.join(EXEC_DIR, app["name"] + ".json"), {
                          "name": app["name"], "bin": app["bin"], "args": app.get("args", []),
                          "log": app.get("log", ""), "env": app.get("env", {}),
                      })
                  if app.get("enabled") is False and app["name"] not in disabled:
                      disabled.append(app["name"])
          if disabled or os.path.isdir(LEGACY_EXEC_DIR) or isinstance(legacy_apps, dict):
              _write_json(STATE, {"disabled": disabled})
              print("已从 ~/.config/harbor 迁移旧配置（exec.d 与禁用清单；timer 不随迁，"
                    "纯 CLI 无常驻调度器）", file=sys.stderr)


      def read_state() -> dict:
          migrate_legacy()
          state = _read_json(STATE, {})
          return state if isinstance(state, dict) else {}


      def write_state(state: dict):
          _write_json(STATE, state)


      # ---------- 服务发现 ----------

      def parse_unit(path: str) -> dict:
          """从 .service 提取 ExecStart/Environment/StandardOutput(append:)。"""
          out = {"bin": "", "args": [], "env": {}, "log": ""}
          with open(path, encoding="utf-8") as f:
              in_service = False
              for raw in f:
                  line = raw.strip()
                  if line.startswith("["):
                      in_service = line == "[Service]"
                      continue
                  if not in_service or not line or line.startswith(("#", ";")):
                      continue
                  if "=" not in line:
                      continue
                  key, val = (part.strip() for part in line.split("=", 1))
                  if key == "ExecStart":
                      out["bin"], out["args"] = tokenize(val)
                  elif key == "Environment":
                      for item in tokenize_single(val):
                          if "=" in item:
                              k, v = item.split("=", 1)
                              out["env"][k] = v
                  elif key in ("StandardOutput", "StandardError") and val.startswith("append:"):
                      out["log"] = val[len("append:"):]
          return out


      def tokenize(line: str):
          """按 shell 风格切分 ExecStart，返回 [bin, args...]。"""
          import shlex
          parts = shlex.split(line)
          return (parts[0], parts[1:]) if parts else ("", [])


      def tokenize_single(line: str):
          import shlex
          return shlex.split(line)


      def opt_unit(name: str) -> str:
          """brew formula 的稳定 unit 路径（opt/ 是 symlink，升级后自动指向新版）。"""
          return os.path.join(BREW_OPT, name, f"sh.brew.{name}.service")


      def unit_bin(unit: str) -> str:
          """unit 的 ExecStart 二进制名（旧 pidfile 没有 bin 记录时的 cmdline 兜底）。"""
          try:
              return os.path.basename(parse_unit(unit)["bin"])
          except (OSError, KeyError):
              return ""


      def discover_units() -> list:
          """扫描已装 brew formula 的 .service（同名多版本只留一个）。"""
          seen, out = set(), []
          for path in sorted(glob.glob(os.path.join(CELLAR, "*", "*", "sh.brew.*.service"))):
              name = os.path.basename(path).replace("sh.brew.", "").replace(".service", "")
              unit = opt_unit(name)
              if name not in seen and os.path.exists(unit):
                  seen.add(name)
                  out.append((name, unit))
          return out


      def discover_apps() -> list:
          """服务清单：brew opt units + daemonbox units + exec.d/*.json。"""
          apps, seen = [], set()
          for name, unit in discover_units():
              if name in seen:
                  continue
              seen.add(name)
              apps.append({"name": name, "type": "unit", "unit": unit,
                           "pidfile": pidfile_of(name), "exec_hint": unit_bin(unit)})
          if os.path.isdir(MANUAL_UNITS):
              for unit in sorted(glob.glob(os.path.join(MANUAL_UNITS, "*.service"))):
                  name = os.path.basename(unit)[:-len(".service")]
                  if name in seen:
                      continue
                  seen.add(name)
                  apps.append({"name": name, "type": "unit", "unit": unit,
                               "pidfile": pidfile_of(name), "exec_hint": unit_bin(unit)})
          if os.path.isdir(EXEC_DIR):
              for path in sorted(glob.glob(os.path.join(EXEC_DIR, "*.json"))):
                  entry = _read_json(path, None)
                  if not isinstance(entry, dict) or not entry.get("name") or not entry.get("bin"):
                      continue
                  name = entry["name"]
                  if name in seen:
                      continue
                  seen.add(name)
                  apps.append({"name": name, "type": "exec", "bin": entry["bin"],
                               "args": entry.get("args", []), "log": entry.get("log", ""),
                               "env": entry.get("env", {}),
                               "pidfile": pidfile_of(name), "bin_hint": os.path.basename(entry["bin"])})
          return apps


      def read_config() -> dict:
          state = read_state()
          disabled = set(state.get("disabled", []))
          apps = discover_apps()
          for app in apps:
              app["enabled"] = app["name"] not in disabled
          return {"apps": apps, "disabled": disabled}


      def write_config(apps: list, drop_names=frozenset()):
          """只持久化用户状态（禁用清单）；服务本身由磁盘发现。"""
          state = read_state()
          disabled = set(state.get("disabled", [])) - set(drop_names)
          for app in apps:
              if app.get("enabled") is False:
                  disabled.add(app["name"])
              else:
                  disabled.discard(app["name"])
          _write_json(STATE, {"disabled": sorted(disabled)})


      # ---------- pidfile 与进程 ----------

      def pidfile_of(name: str) -> str:
          return os.path.join(PID_DIR, name + ".pid")


      def read_pid_entry(pidfile: str) -> dict:
          data = _read_json(pidfile, None)
          if isinstance(data, dict) and isinstance(data.get("pid"), int) and data["pid"] > 1:
              return data
          # 兼容纯数字 pidfile
          try:
              with open(pidfile, encoding="utf-8") as f:
                  pid = int(f.read().strip())
              return {"pid": pid, "bin": ""} if pid > 1 else {}
          except (OSError, ValueError):
              return {}


      def proc_cmdline(pid: int):
          try:
              with open(f"/proc/{pid}/cmdline", "rb") as f:
                  return f.read().replace(b"\x00", b" ").decode(errors="replace")
          except OSError:
              return None


      def proc_starttime(pid: int):
          """进程启动时刻（/proc/<pid>/stat 第 22 字段，jiffies）；pid 复用会改变它。"""
          try:
              with open(f"/proc/{pid}/stat", "rb") as f:
                  stat = f.read().decode(errors="replace")
              # comm 可含空格：取最后一个 ')' 之后的字段，starttime 是其中第 20 个
              fields = stat[stat.rindex(")") + 2:].split()
              return int(fields[19])
          except (OSError, ValueError, IndexError):
              return None


      def pid_alive(pid: int, start=None, bin_hint: str = "") -> bool:
          """存活判定：kill(pid,0) 通过；记录过 starttime 时以它为准（pid 复用必变），
          否则退回 cmdline 匹配（兼容旧 pidfile）。"""
          if pid <= 1:
              return False
          try:
              os.kill(pid, 0)
          except ProcessLookupError:
              return False
          except PermissionError:
              pass  # 存在但非本 uid（EPERM 也算存活）
          except OSError:
              return False
          if start is not None:
              return proc_starttime(pid) == start
          cmdline = proc_cmdline(pid)
          if cmdline is None:
              return True  # 读不到 cmdline（权限/瞬时），以 kill 结果为准
          if not bin_hint:
              return True
          return bin_hint in cmdline


      def service_pid(app: dict):
          entry = read_pid_entry(app["pidfile"])
          pid = entry.get("pid", 0)
          start = entry.get("start")
          hint = entry.get("bin") or app.get("exec_hint") or ""
          return (pid if pid_alive(pid, start, hint) else 0), entry


      # ---------- 启动 / 停止 ----------

      def resolve_svc(app: dict) -> dict:
          """把 unit/exec.d 条目解析成 {bin,args,env,log}；解析失败抛 OSError。"""
          if app["type"] == "unit" and app.get("unit"):
              return parse_unit(app["unit"])
          return {"bin": app.get("bin", ""), "args": app.get("args", []),
                  "env": app.get("env", {}) or {}, "log": app.get("log", "")}


      def start_service(app: dict) -> str:
          try:
              svc = resolve_svc(app)
          except OSError as e:
              return f"ERR cannot read unit: {e}"
          bin_path, args = svc["bin"], svc["args"]
          if not bin_path:
              return "ERR no ExecStart/bin"
          pid, _ = service_pid(app)
          if pid > 0:
              return "already running"
          if not os.access(bin_path, os.X_OK) and "/" not in bin_path:
              return f"ERR not executable: {bin_path}"
          log = svc["log"] or os.path.join(LOG_DIR, app["name"] + ".log")
          os.makedirs(os.path.dirname(log), exist_ok=True)
          env = dict(os.environ)
          env.update(svc["env"])
          log_fd = open(log, "a", encoding="utf-8")
          try:
              proc = subprocess.Popen(
                  [bin_path] + args,
                  stdout=log_fd, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                  start_new_session=True, cwd=HOME, env=env,
              )
          except OSError as e:
              return f"ERR spawn failed: {e}"
          finally:
              log_fd.close()
          os.makedirs(PID_DIR, exist_ok=True)
          _write_json(app["pidfile"], {"pid": proc.pid, "bin": os.path.basename(bin_path),
                                       "start": proc_starttime(proc.pid)})
          return "started"


      def stop_service(app: dict) -> str:
          pid, entry = service_pid(app)
          if pid <= 0:
              return "not running"
          try:
              os.kill(pid, signal.SIGTERM)
          except OSError:
              return "not running"
          deadline = time.monotonic() + TERM_TIMEOUT
          while time.monotonic() < deadline:
              if not pid_alive(pid, entry.get("start"), entry.get("bin") or ""):
                  return "stopped"
              time.sleep(0.1)
          try:
              os.kill(pid, signal.SIGKILL)
          except OSError:
              pass
          deadline = time.monotonic() + KILL_TIMEOUT
          while time.monotonic() < deadline:
              if not pid_alive(pid, entry.get("start"), entry.get("bin") or ""):
                  return "stopped"
              time.sleep(0.1)
          return f"old process will not die (pid {pid})"


      def restart_service(app: dict) -> str:
          stop_service(app)
          return start_service(app)


      # ---------- brew 失效服务清理 ----------

      def is_brew_unit(unit: str) -> bool:
          try:
              return os.path.commonpath([os.path.abspath(unit), os.path.abspath(BREW_OPT)]) \
                  == os.path.abspath(BREW_OPT)
          except ValueError:
              return False


      def find_stale_brew_apps(cfg: dict) -> list:
          stale = []
          for app in cfg.get("apps", []):
              if app.get("type") != "unit":
                  continue
              unit = app.get("unit", "")
              if unit and is_brew_unit(unit) and not os.path.exists(unit):
                  stale.append(app)
          return stale


      def report_stale_brew_apps(cfg: dict) -> int:
          stale = find_stale_brew_apps(cfg)
          if not stale:
              return 0
          print(f"[提示] {len(stale)} 个 brew 服务已失效（unit 文件不存在，formula 可能已卸载）：",
                file=sys.stderr)
          for app in stale:
              print(f"    - {app['name']}: {app.get('unit', '')}", file=sys.stderr)
          print("    运行 'brew-services cleanup' 清理（--prune 彻底移除）。", file=sys.stderr)
          return len(stale)


      # ---------- 子命令 ----------

      COLOR = {"started": "\033[32m", "error": "\033[31m", "not-found": "\033[31m"}


      def status_rows():
          cfg = read_config()
          rows = []
          for app in cfg["apps"]:
              pid, _ = service_pid(app)
              if app["type"] == "unit" and app.get("unit") and app["enabled"] and is_brew_unit(app["unit"]) \
                      and not os.path.exists(app["unit"]):
                  status = "not-found"
              elif pid > 0:
                  status = "started"   # 运行中（即使被禁用也如实显示）
              elif os.path.exists(app["pidfile"]):
                  status = "stopped"   # 曾启动、进程已退
              elif not app["enabled"]:
                  status = "disabled"
              else:
                  status = "none"
              rows.append({"name": app["name"], "status": status, "pid": pid})
          return rows


      def cmd_list(args):
          rows = status_rows()
          if args == ["--json"]:
              print(json.dumps(rows, ensure_ascii=False))
              return
          if args:
              sys.exit("Usage: brew-services list [--json]")
          if not rows:
              print("无服务")
              return
          name_w = max(len(r["name"]) for r in rows)
          print(f"{'Name':<{name_w}}  {'Status':<12}  PID")
          print(f"{'-' * name_w}  {'-' * 12}  ---")
          for r in rows:
              color = COLOR.get(r["status"], "")
              reset = "\033[0m" if color else ""
              print(f"{r['name']:<{name_w}}  {color}{r['status']:<12}{reset}  {r['pid'] or '-'}")
          if any(r["status"] == "not-found" for r in rows):
              print("提示：not-found = brew formula 已卸载，运行 'brew-services cleanup' 清理（--prune 彻底移除）。")


      def cmd_status(args):
          target = args[0] if args else None
          for r in status_rows():
              if target is None or r["name"] == target:
                  print(f"{r['name']}: {r['status']} (pid {r['pid'] or '-'})")


      def cmd_simple(args, action: str):
          if not args:
              print(f"ERR {action.lower()} 需要服务名或 --all", file=sys.stderr)
              sys.exit(2)
          cfg = read_config()
          arg = args[0]
          if arg == "--all":
              targets = []
              for app in cfg["apps"]:
                  pid, _ = service_pid(app)
                  running = pid > 0
                  # --all 对齐 brew 语义：start 只补已启用的缺席者；
                  # stop/restart 只处理正在运行的，不惊动 disabled 的缺席者。
                  if action == "START" and app["enabled"] and not running:
                      targets.append(app)
                  elif action in ("STOP", "RESTART") and running:
                      targets.append(app)
          else:
              app = next((a for a in cfg["apps"] if a["name"] == arg), None)
              if not app:
                  print(f"ERR 无此服务: {arg}", file=sys.stderr)
                  sys.exit(1)
              if action in ("START", "RESTART"):
                  app["enabled"] = True   # start/restart 后应处于启用态（对齐 brew）
              elif action == "STOP":
                  app["enabled"] = False
              targets = [app]
          results = []
          for app in targets:
              if action == "START":
                  result = start_service(app)
              elif action == "STOP":
                  result = stop_service(app)
              else:
                  result = restart_service(app)
              results.append((app["name"], result))
          write_config(cfg["apps"])
          for name, result in results:
              print(f"{name}: {result}")


      def cmd_run(args):
          if not args:
              print("ERR run 需要服务名", file=sys.stderr)
              sys.exit(2)
          cfg = read_config()
          app = next((a for a in cfg["apps"] if a["name"] == args[0]), None)
          if not app:
              print(f"ERR 无此服务: {args[0]}", file=sys.stderr)
              sys.exit(1)
          try:
              svc = resolve_svc(app)
          except OSError as e:
              print(f"ERR cannot read unit: {e}", file=sys.stderr)
              sys.exit(1)
          if not svc["bin"]:
              print("ERR no ExecStart/bin", file=sys.stderr)
              sys.exit(1)
          env = dict(os.environ)
          env.update(svc["env"])
          try:
              proc = subprocess.run([svc["bin"]] + svc["args"], env=env, cwd=HOME)
          except OSError as e:
              print(f"ERR spawn failed: {e}", file=sys.stderr)
              sys.exit(1)
          sys.exit(proc.returncode)


      def cmd_info(args):
          if not args:
              print("ERR info 需要服务名", file=sys.stderr)
              sys.exit(2)
          cfg = read_config()
          app = next((a for a in cfg["apps"] if a["name"] == args[0]), None)
          if not app:
              print(f"ERR 无此服务: {args[0]}", file=sys.stderr)
              sys.exit(1)
          pid, _ = service_pid(app)
          print(f"Name:    {app['name']}")
          print(f"Type:    {app.get('type', 'exec')}")
          print(f"Enabled: {app.get('enabled', True)}")
          print(f"Pidfile: {app['pidfile']}")
          if app["type"] == "unit" and app.get("unit"):
              print(f"Unit:    {app['unit']}")
          try:
              svc = resolve_svc(app)
              print(f"Command: {svc['bin']} {' '.join(svc['args'])}".rstrip())
              print(f"Log:     {svc['log'] or os.path.join(LOG_DIR, app['name'] + '.log')}")
              for k, v in svc["env"].items():
                  print(f"Env:     {k}={v}")
          except OSError as e:
              print(f"Log:     (unit 不可读: {e})")
          print(f"Pid:     {pid or '-'}")


      def cmd_discover(args):
          if args and args[0] == "--add":
              if len(args) < 2:
                  print("ERR --add 需要 formula 名（如 zellij）", file=sys.stderr)
                  sys.exit(2)
              unit = opt_unit(args[1])
              if not os.path.exists(unit):
                  print(f"ERR 无此 brew service: {unit}", file=sys.stderr)
                  sys.exit(1)
              print(f"{args[1]} 由 .service 自动发现，无需加入配置：{unit}")
              return
          units = discover_units()
          print(f"发现 {len(units)} 个 brew service（稳定 opt/ 路径）：")
          for name, u in units:
              print(f" [ ] {name:<16} {u}")
          if os.path.isdir(MANUAL_UNITS):
              for unit in sorted(glob.glob(os.path.join(MANUAL_UNITS, "*.service"))):
                  print(f" [ ] {os.path.basename(unit)[:-len('.service')]:<16} {unit}")
          print("所有来源都会被自动发现；exec.d 条目放 ~/.config/brew-services/exec.d/*.json。")


      def cmd_cleanup(args):
          prune = "--prune" in args
          cfg = read_config()
          stale = find_stale_brew_apps(cfg)
          if not stale:
              print("所有 brew 服务状态正常，无需清理。")
              return
          stale_names = {a["name"] for a in stale}
          if prune:
              cfg["apps"] = [a for a in cfg["apps"] if a["name"] not in stale_names]
              for name in sorted(stale_names):
                  print(f"已移除失效服务: {name}")
          else:
              for a in cfg["apps"]:
                  if a["name"] in stale_names and a.get("enabled") is not False:
                      a["enabled"] = False
                      print(f"已禁用失效服务: {a['name']}（可逆）")
          write_config(cfg["apps"], drop_names=stale_names if prune else frozenset())


      def usage():
          print(__doc__)


      def main():
          argv = sys.argv[1:]
          if not argv or argv[0] in ("-h", "--help", "help"):
              usage()
              return
          sub, rest = argv[0], argv[1:]
          cfg = read_config()
          try:
              if (sub, rest) != ("list", ["--json"]):
                  report_stale_brew_apps(cfg)
          except (OSError, ValueError, KeyError):
              pass
          if sub == "list":
              cmd_list(rest)
          elif sub == "start":
              cmd_simple(rest, "START")
          elif sub == "stop":
              cmd_simple(rest, "STOP")
          elif sub == "restart":
              cmd_simple(rest, "RESTART")
          elif sub == "run":
              cmd_run(rest)
          elif sub == "status":
              cmd_status(rest)
          elif sub == "info":
              cmd_info(rest)
          elif sub == "discover":
              cmd_discover(rest)
          elif sub == "cleanup":
              cmd_cleanup(rest)
          else:
              print(f"ERR 未知子命令: {sub}", file=sys.stderr)
              usage()
              sys.exit(2)


      if __name__ == "__main__":
          main()
    PYTHON_SCRIPT
    chmod 0755, libexec/"brew-services/brew-services.py"

    (bin/"brew-services").write_env_script(formula_opt_bin("python@3.15")/"python3",
                                           opt_libexec/"brew-services/brew-services.py", {})
    chmod 0755, bin/"brew-services"
  end

  test do
    assert_match "brew services", shell_output("#{bin}/brew-services --help")
    assert_match "discover", shell_output("#{bin}/brew-services --help")
    # A real start/stop cycle against a throwaway unit proves the manager,
    # not just the help text. HOME points at testpath to isolate state.
    (testpath/".config/brew-services/exec.d").mkpath
    (testpath/".config/brew-services/exec.d/hello.json").write <<~JSON
      {"name":"hello","bin":"/bin/sh","args":["-c","echo hello-brew-services; sleep 30"]}
    JSON
    with_env("HOME" => testpath.to_s) do
      shell_output("#{bin}/brew-services start hello")
      assert_match "started", shell_output("#{bin}/brew-services status hello")
      service = JSON.parse(shell_output("#{bin}/brew-services list --json")).find { |row| row["name"] == "hello" }
      assert_equal "started", service.fetch("status")
      assert_operator service.fetch("pid"), :>, 0
      system "#{bin}/brew-services", "stop", "hello"
      assert_match "stopped", shell_output("#{bin}/brew-services status hello")
    end
  end
end
