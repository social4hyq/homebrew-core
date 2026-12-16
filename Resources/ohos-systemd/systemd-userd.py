#!/usr/bin/env python3
"""systemd-userd — user-space service supervisor for HarmonyOS PC."""

import asyncio
import json
import os
import signal
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from systemd_common import (  # noqa: E402
    discover_units,
    get_paths,
    load_environment_d,
    normalize_unit_name,
    resolve_log_path,
)

MAX_LOG_BYTES = 10 * 1024 * 1024


def _rotate_log_if_needed(log_path):
    try:
        if log_path.exists() and log_path.stat().st_size > MAX_LOG_BYTES:
            rotated = log_path.with_suffix(log_path.suffix + ".1")
            if rotated.exists():
                rotated.unlink()
            log_path.rename(rotated)
    except OSError:
        pass


class UnitState:
    def __init__(self, unit):
        self.unit = unit
        self.proc = None
        self.pid = 0
        self.active_state = "inactive"
        self.sub_state = "dead"
        self.exit_code = None
        self.started_at = 0.0
        self.restarts = 0
        self.manual_stop = False
        self.watch_task = None
        self.restart_task = None

    def to_dict(self, enabled_state="disabled"):
        return {
            "name": self.unit["name"],
            "description": self.unit["description"],
            "source": self.unit["source"],
            "active_state": self.active_state,
            "sub_state": self.sub_state,
            "pid": self.pid,
            "exit_code": self.exit_code,
            "restarts": self.restarts,
            "enabled": enabled_state,
            "exec_start": self.unit["exec_start"],
            "log_path": str(resolve_log_path(self.unit)),
        }


class Supervisor:
    def __init__(self):
        self.paths = get_paths()
        self.base_env = os.environ.copy()
        self.manager_env = dict(self.base_env)
        self.units = {}
        self.states = {}
        self.stopping = False
        self.reload_environment()
        self.reload_units()

    def reload_environment(self):
        self.manager_env = dict(self.base_env)
        self.manager_env.update(load_environment_d(self.paths))

    def reload_units(self):
        self.units = discover_units()
        for name, unit in self.units.items():
            if name in self.states:
                self.states[name].unit = unit
            else:
                self.states[name] = UnitState(unit)
        for name in list(self.states):
            if name not in self.units and self.states[name].active_state == "inactive":
                del self.states[name]

    def _is_enabled(self, name):
        wants = self.paths["wants_dir"] / name
        if wants.is_symlink() or wants.exists():
            return "enabled"
        return "disabled"

    def _cancel_tasks(self, st):
        if st.restart_task and not st.restart_task.done():
            st.restart_task.cancel()
        st.restart_task = None

    async def _spawn_unit(self, name):
        st = self.states[name]
        u = st.unit
        if not u["exec_start"]:
            raise RuntimeError(f"{name}: missing ExecStart")

        log_path = resolve_log_path(u, self.paths)
        log_path.parent.mkdir(parents=True, exist_ok=True)
        _rotate_log_if_needed(log_path)
        log_f = open(log_path, "a", encoding="utf-8")

        env = dict(self.manager_env)
        env.update(u.get("environment") or {})
        cwd = u.get("working_directory") or str(self.paths["home"])
        if not os.path.isdir(cwd):
            cwd = str(self.paths["home"])

        try:
            proc = await asyncio.create_subprocess_exec(
                *u["exec_start"],
                stdin=asyncio.subprocess.DEVNULL,
                stdout=log_f,
                stderr=log_f,
                cwd=cwd,
                env=env,
                start_new_session=True,
            )
        finally:
            log_f.close()

        st.proc = proc
        st.pid = proc.pid
        st.started_at = time.monotonic()
        st.active_state = "active"
        st.sub_state = "running"
        st.exit_code = None
        st.manual_stop = False
        st.watch_task = asyncio.create_task(self._watch_child(name, proc))

    async def _watch_child(self, name, proc):
        rc = await proc.wait()
        st = self.states.get(name)
        if not st or st.proc is not proc:
            return
        st.proc = None
        st.pid = 0
        st.exit_code = rc
        uptime = time.monotonic() - st.started_at

        if st.manual_stop or self.stopping:
            st.active_state = "inactive"
            st.sub_state = "dead"
            return

        policy = st.unit.get("restart", "no")
        should_restart = policy == "always" or (policy == "on-failure" and rc != 0)
        if not should_restart:
            st.active_state = "inactive" if rc == 0 else "failed"
            st.sub_state = "dead" if rc == 0 else "failed"
            return

        st.restarts += 1
        base_delay = st.unit.get("restart_sec", 1.0)
        delay = base_delay if uptime >= 5.0 else min(30.0, base_delay * (2 ** min(st.restarts - 1, 5)))
        st.active_state = "activating"
        st.sub_state = "auto-restart"
        st.restart_task = asyncio.create_task(self._delayed_restart(name, delay))

    async def _delayed_restart(self, name, delay):
        try:
            await asyncio.sleep(delay)
            st = self.states.get(name)
            if st and not st.manual_stop and not self.stopping and st.proc is None:
                await self._spawn_unit(name)
        except asyncio.CancelledError:
            pass

    async def start_unit(self, raw_name):
        name = normalize_unit_name(raw_name)
        if name not in self.states:
            self.reload_units()
        st = self.states.get(name)
        if not st:
            return {"ok": False, "error": f"Unit {name} not found.", "code": 4}
        self._cancel_tasks(st)
        if st.proc is not None and st.proc.returncode is None:
            return {"ok": True, "unit": st.to_dict(self._is_enabled(name))}
        for dep in st.unit.get("requires", []):
            if dep in self.states:
                await self.start_unit(dep)
        await self._spawn_unit(name)
        return {"ok": True, "unit": st.to_dict(self._is_enabled(name))}

    async def stop_unit(self, raw_name):
        name = normalize_unit_name(raw_name)
        st = self.states.get(name)
        if not st:
            return {"ok": False, "error": f"Unit {name} not found.", "code": 4}
        st.manual_stop = True
        self._cancel_tasks(st)
        proc = st.proc
        if proc is None or proc.returncode is not None:
            st.active_state = "inactive"
            st.sub_state = "dead"
            st.pid = 0
            return {"ok": True, "unit": st.to_dict(self._is_enabled(name))}

        st.active_state = "deactivating"
        st.sub_state = "stop-sigterm"
        if st.unit.get("exec_stop"):
            try:
                stop_proc = await asyncio.create_subprocess_exec(
                    *st.unit["exec_stop"],
                    stdin=asyncio.subprocess.DEVNULL,
                    stdout=asyncio.subprocess.DEVNULL,
                    stderr=asyncio.subprocess.DEVNULL,
                )
                await asyncio.wait_for(stop_proc.wait(), timeout=5.0)
            except Exception:
                pass

        if proc.returncode is None:
            try:
                os.killpg(proc.pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
            try:
                await asyncio.wait_for(proc.wait(), timeout=3.0)
            except asyncio.TimeoutError:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                try:
                    await asyncio.wait_for(proc.wait(), timeout=2.0)
                except asyncio.TimeoutError:
                    pass

        st.proc = None
        st.pid = 0
        st.active_state = "inactive"
        st.sub_state = "dead"
        return {"ok": True, "unit": st.to_dict(self._is_enabled(name))}

    async def restart_unit(self, raw_name):
        res = await self.stop_unit(raw_name)
        if not res.get("ok"):
            return res
        return await self.start_unit(raw_name)

    async def reload_unit(self, raw_name):
        name = normalize_unit_name(raw_name)
        st = self.states.get(name)
        if not st:
            return {"ok": False, "error": f"Unit {name} not found.", "code": 4}
        if st.proc and st.proc.returncode is None:
            try:
                os.killpg(st.proc.pid, signal.SIGHUP)
                return {"ok": True, "unit": st.to_dict(self._is_enabled(name))}
            except ProcessLookupError:
                pass
        return await self.restart_unit(name)

    def enable_unit(self, raw_name):
        name = normalize_unit_name(raw_name)
        if name not in self.states:
            self.reload_units()
        st = self.states.get(name)
        if not st:
            return {"ok": False, "error": f"Unit {name} not found.", "code": 4}
        wants = self.paths["wants_dir"]
        wants.mkdir(parents=True, exist_ok=True)
        link = wants / name
        if link.is_symlink() or link.exists():
            link.unlink()
        link.symlink_to(st.unit["source"])
        return {"ok": True, "unit": st.to_dict("enabled")}

    def disable_unit(self, raw_name):
        name = normalize_unit_name(raw_name)
        wants = self.paths["wants_dir"] / name
        if wants.is_symlink() or wants.exists():
            wants.unlink()
        st = self.states.get(name)
        if not st:
            return {"ok": True, "name": name, "enabled": "disabled"}
        return {"ok": True, "unit": st.to_dict("disabled")}

    async def start_enabled(self):
        self.reload_units()
        started = []
        if self.paths["wants_dir"].is_dir():
            for p in sorted(self.paths["wants_dir"].iterdir()):
                name = normalize_unit_name(p.name)
                if name in self.states:
                    try:
                        res = await self.start_unit(name)
                    except Exception:
                        continue
                    if res.get("ok"):
                        started.append(name)
        return {"ok": True, "started": started}

    async def stop_all(self):
        self.stopping = True
        for name, st in list(self.states.items()):
            if st.proc is not None and st.proc.returncode is None:
                await self.stop_unit(name)

    async def handle_request(self, req):
        cmd = req.get("cmd")
        if cmd == "ping":
            return {"ok": True, "pid": os.getpid()}
        if cmd == "show-environment":
            return {"ok": True, "environment": self.manager_env}
        if cmd == "daemon-reload":
            self.reload_environment()
            self.reload_units()
            return {"ok": True, "count": len(self.states)}
        if cmd == "start":
            return await self.start_unit(req["unit"])
        if cmd == "stop":
            return await self.stop_unit(req["unit"])
        if cmd == "restart":
            return await self.restart_unit(req["unit"])
        if cmd == "reload":
            return await self.reload_unit(req["unit"])
        if cmd == "enable":
            return self.enable_unit(req["unit"])
        if cmd == "disable":
            return self.disable_unit(req["unit"])
        if cmd == "start-enabled":
            return await self.start_enabled()
        if cmd == "is-enabled":
            name = normalize_unit_name(req["unit"])
            if name not in self.states:
                self.reload_units()
            if name not in self.states:
                return {"ok": False, "enabled": "not-found", "code": 4}
            state = self._is_enabled(name)
            return {"ok": state == "enabled", "enabled": state, "code": 0 if state == "enabled" else 1}
        if cmd == "is-active":
            name = normalize_unit_name(req["unit"])
            st = self.states.get(name)
            if not st:
                return {"ok": False, "active_state": "inactive", "code": 3}
            return {
                "ok": st.active_state == "active",
                "active_state": st.active_state,
                "code": 0 if st.active_state == "active" else 3,
            }
        if cmd in ("status", "show"):
            name = normalize_unit_name(req["unit"])
            if name not in self.states:
                self.reload_units()
            st = self.states.get(name)
            if not st:
                return {"ok": False, "error": f"Unit {name} could not be found.", "code": 4}
            return {"ok": True, "unit": st.to_dict(self._is_enabled(name))}
        if cmd in ("list-units", "list-unit-files"):
            self.reload_units()
            items = [st.to_dict(self._is_enabled(n)) for n, st in sorted(self.states.items())]
            return {"ok": True, "units": items}
        if cmd == "shutdown":
            asyncio.get_running_loop().call_later(0.05, lambda: asyncio.create_task(self.stop_all()))
            return {"ok": True}
        return {"ok": False, "error": f"Unknown command: {cmd}", "code": 1}


async def serve(autostart=False):
    paths = get_paths()
    paths["runtime_dir"].mkdir(parents=True, exist_ok=True)
    paths["state_dir"].mkdir(parents=True, exist_ok=True)
    paths["log_dir"].mkdir(parents=True, exist_ok=True)
    sock_addr = paths["sock_addr"]

    sup = Supervisor()
    stop_event = asyncio.Event()

    async def client_cb(reader, writer):
        try:
            line = await reader.readline()
            if not line:
                return
            req = json.loads(line.decode("utf-8"))
            resp = await sup.handle_request(req)
            writer.write((json.dumps(resp) + "\n").encode("utf-8"))
            await writer.drain()
            if req.get("cmd") == "shutdown":
                stop_event.set()
        except Exception as exc:
            try:
                writer.write((json.dumps({"ok": False, "error": str(exc), "code": 1}) + "\n").encode("utf-8"))
                await writer.drain()
            except Exception:
                pass
        finally:
            writer.close()
            try:
                await writer.wait_closed()
            except Exception:
                pass

    server = await asyncio.start_unix_server(client_cb, path=sock_addr)
    # Publish the pid/owner only after the socket bind succeeds, so a losing
    # second daemon cannot clobber the live daemon's pidfile.
    paths["daemon_pid"].write_text(f"{os.getpid()}\n", encoding="utf-8")
    owner = os.environ.get("OHOS_SYSTEMD_OWNER", "shell")
    paths["daemon_owner"].write_text(
        json.dumps({"pid": os.getpid(), "owner": owner}) + "\n",
        encoding="utf-8",
    )
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        loop.add_signal_handler(sig, stop_event.set)

    if autostart:
        try:
            res = await sup.start_enabled()
            print(f"autostart: started {res.get('started', [])}", flush=True)
        except Exception as exc:
            print(f"autostart failed: {exc}", flush=True)

    try:
        await stop_event.wait()
    finally:
        server.close()
        await server.wait_closed()
        await sup.stop_all()
        try:
            if paths["daemon_pid"].exists():
                paths["daemon_pid"].unlink()
            if paths["daemon_owner"].exists():
                paths["daemon_owner"].unlink()
        except OSError:
            pass


def main():
    asyncio.run(serve(autostart="--autostart" in sys.argv[1:]))


if __name__ == "__main__":
    main()
