#!/usr/bin/env python3
"""Integration tests for ohos-systemd (isolated under a temp HOME)."""

import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SYSTEMCTL = str(HERE / "systemctl.py")
JOURNALCTL = str(HERE / "journalctl.py")


class OhosSystemdTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.home = Path(self.tmp.name)
        self.env = {
            **os.environ,
            "HOME": str(self.home),
            "XDG_CONFIG_HOME": str(self.home / ".config"),
            "XDG_STATE_HOME": str(self.home / ".local" / "state"),
            "XDG_RUNTIME_DIR": str(self.home / ".run"),
            "HOMEBREW_PREFIX": str(self.home / ".harmonybrew"),
        }
        (self.home / ".config" / "systemd" / "user").mkdir(parents=True, exist_ok=True)
        (self.home / ".harmonybrew" / "opt" / "demo").mkdir(parents=True, exist_ok=True)

    def tearDown(self):
        subprocess.run(
            [sys.executable, str(HERE / "systemd_common_shutdown_helper.py")],
            env=self.env,
            capture_output=True,
        ) if (HERE / "systemd_common_shutdown_helper.py").exists() else None
        # Shut down daemon cleanly if socket exists
        pid_file = self.home / ".run" / "ohos-systemd" / "systemd-userd.pid"
        if pid_file.exists():
            subprocess.run(
                [
                    sys.executable, "-c",
                    "import sys; sys.path.insert(0, sys.argv[1]); "
                    "from systemd_common import rpc; rpc('shutdown')",
                    str(HERE),
                ],
                env=self.env,
                capture_output=True,
            )
            time.sleep(0.2)
        self.tmp.cleanup()

    def run_ctl(self, *args, env=None):
        return subprocess.run(
            [sys.executable, SYSTEMCTL, "--user", *args],
            env=env or self.env,
            capture_output=True,
            text=True,
            timeout=15,
        )

    def test_unit_lifecycle_restart_and_journal(self):
        unit = self.home / ".config" / "systemd" / "user" / "demo.service"
        unit.write_text(
            "[Unit]\n"
            "Description=Demo Service\n\n"
            "[Service]\n"
            'Environment="GREETING=hello-ohos-systemd"\n'
            f'ExecStart={sys.executable} -c "import os, time; print(os.environ[\'GREETING\'], flush=True); time.sleep(30)"\n'
            "Restart=always\n"
            "RestartSec=0.2\n\n"
            "[Install]\n"
            "WantedBy=default.target\n",
            encoding="utf-8",
        )

        # Also test brew opt sh.brew.*.service discovery
        brew_unit = self.home / ".harmonybrew" / "opt" / "demo" / "sh.brew.brewtest.service"
        brew_unit.write_text(
            "[Service]\n"
            f'ExecStart={sys.executable} -c "import time; time.sleep(30)"\n',
            encoding="utf-8",
        )

        res = self.run_ctl("enable", "demo")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(self.run_ctl("is-enabled", "demo").returncode, 0)

        res = self.run_ctl("start", "demo")
        self.assertEqual(res.returncode, 0, res.stderr)
        self.assertEqual(self.run_ctl("is-active", "demo").returncode, 0)

        show = self.run_ctl("show", "demo", "-p", "MainPID,ActiveState,UnitFileState")
        self.assertEqual(show.returncode, 0, show.stderr)
        self.assertIn("ActiveState=active", show.stdout)
        self.assertIn("UnitFileState=enabled", show.stdout)

        # Verify brewtest.service discovered from opt/*/sh.brew.*.service
        lst = self.run_ctl("list-unit-files", "--json")
        self.assertEqual(lst.returncode, 0, lst.stderr)
        names = {u["name"] for u in json.loads(lst.stdout)}
        self.assertIn("demo.service", names)
        self.assertIn("brewtest.service", names)

        # Verify journalctl captures output
        time.sleep(0.3)
        j = subprocess.run(
            [sys.executable, JOURNALCTL, "--user", "-u", "demo", "-n", "10"],
            env=self.env,
            capture_output=True,
            text=True,
            timeout=10,
        )
        self.assertEqual(j.returncode, 0, j.stderr)
        self.assertIn("hello-ohos-systemd", j.stdout)

        # Stop & verify inactive (exit 3)
        self.assertEqual(self.run_ctl("stop", "demo").returncode, 0)
        self.assertEqual(self.run_ctl("is-active", "demo").returncode, 3)

        # Disable & verify disabled (exit 1)
        self.assertEqual(self.run_ctl("disable", "demo").returncode, 0)
        self.assertEqual(self.run_ctl("is-enabled", "demo").returncode, 1)

    def test_environment_d_precedence_and_unit_override(self):
        env_dir = self.home / ".config" / "environment.d"
        env_dir.mkdir(parents=True, exist_ok=True)
        (env_dir / "10-base.conf").write_text(
            "# base environment\n"
            "CORP_CERT=/certs/a.pem\n"
            'QUOTED_CERT="/certs/with space.pem"\n'
            "OVERRIDE_ME=global\n",
            encoding="utf-8",
        )
        (env_dir / "50-enterprise.conf").write_text(
            "export CORP_CERT=/certs/b.pem\n"
            "EXPORT_VALUE=from-export\n",
            encoding="utf-8",
        )
        out = self.home / "env-out.json"
        script = (
            "import json, os; "
            f"open({str(out)!r}, 'w').write("
            "json.dumps({k: os.environ.get(k) for k in "
            "['CORP_CERT', 'QUOTED_CERT', 'EXPORT_VALUE', 'OVERRIDE_ME']}))"
        )
        unit = self.home / ".config" / "systemd" / "user" / "env-demo.service"
        unit.write_text(
            "[Service]\n"
            "Environment=OVERRIDE_ME=unit\n"
            f'ExecStart={sys.executable} -c "{script}"\n',
            encoding="utf-8",
        )
        # Ensure the daemon is running first, then reload environment.d.
        self.assertEqual(self.run_ctl("list-unit-files").returncode, 0)
        res = self.run_ctl("daemon-reload")
        self.assertEqual(res.returncode, 0, res.stderr)
        res = self.run_ctl("start", "env-demo")
        self.assertEqual(res.returncode, 0, res.stderr)
        deadline = time.monotonic() + 5.0
        while time.monotonic() < deadline and not out.exists():
            time.sleep(0.05)
        self.assertTrue(out.exists(), "unit did not write env output")
        data = json.loads(out.read_text(encoding="utf-8"))
        self.assertEqual(data["CORP_CERT"], "/certs/b.pem")
        self.assertEqual(data["QUOTED_CERT"], "/certs/with space.pem")
        self.assertEqual(data["EXPORT_VALUE"], "from-export")
        self.assertEqual(data["OVERRIDE_ME"], "unit")

    def test_import_environment_persists_and_reloads(self):
        out = self.home / "import-out.json"
        script = (
            "import json, os; "
            f"open({str(out)!r}, 'w').write("
            "json.dumps({k: os.environ.get(k) for k in "
            "['HARBOR_IMPORT_CERT', 'HARBOR_IMPORT_PROXY']}))"
        )
        unit = self.home / ".config" / "systemd" / "user" / "import-demo.service"
        unit.write_text(
            "[Service]\n"
            f'ExecStart={sys.executable} -c "{script}"\n',
            encoding="utf-8",
        )
        # Start the daemon with the clean base environment first so the
        # imported values only come from environment.d.
        self.assertEqual(self.run_ctl("show-environment").returncode, 0)
        import_env = dict(self.env)
        import_env["HARBOR_IMPORT_CERT"] = "/tmp/certs/corp ca.pem"
        import_env["HARBOR_IMPORT_PROXY"] = "http://proxy.corp.example:8080"
        res = self.run_ctl("import-environment", "HARBOR_IMPORT_CERT", "HARBOR_IMPORT_PROXY", env=import_env)
        self.assertEqual(res.returncode, 0, res.stderr)
        imported = self.home / ".config" / "environment.d" / "10-harbor-imported.conf"
        self.assertTrue(imported.is_file())
        self.assertEqual(imported.stat().st_mode & 0o777, 0o640)
        show = self.run_ctl("show-environment")
        self.assertEqual(show.returncode, 0, show.stderr)
        self.assertIn("HARBOR_IMPORT_CERT=/tmp/certs/corp ca.pem", show.stdout)
        self.assertIn("HARBOR_IMPORT_PROXY=http://proxy.corp.example:8080", show.stdout)
        res = self.run_ctl("start", "import-demo")
        self.assertEqual(res.returncode, 0, res.stderr)
        deadline = time.monotonic() + 5.0
        while time.monotonic() < deadline and not out.exists():
            time.sleep(0.05)
        data = json.loads(out.read_text(encoding="utf-8"))
        self.assertEqual(data["HARBOR_IMPORT_CERT"], "/tmp/certs/corp ca.pem")
        self.assertEqual(data["HARBOR_IMPORT_PROXY"], "http://proxy.corp.example:8080")

        # Explicitly named variables missing from the calling shell are removed.
        import_env.pop("HARBOR_IMPORT_PROXY")
        res = self.run_ctl("import-environment", "HARBOR_IMPORT_PROXY", env=import_env)
        self.assertEqual(res.returncode, 0, res.stderr)
        show = self.run_ctl("show-environment")
        self.assertNotIn("HARBOR_IMPORT_PROXY=", show.stdout)
        self.assertIn("HARBOR_IMPORT_CERT=/tmp/certs/corp ca.pem", show.stdout)

    def test_auto_restart_on_crash(self):
        unit = self.home / ".config" / "systemd" / "user" / "crashy.service"
        unit.write_text(
            "[Service]\n"
            f'ExecStart={sys.executable} -c "import sys; sys.exit(1)"\n'
            "Restart=always\n"
            "RestartSec=0.1\n",
            encoding="utf-8",
        )
        self.assertEqual(self.run_ctl("start", "crashy").returncode, 0)
        time.sleep(0.6)
        show = self.run_ctl("show", "crashy", "-p", "NRestarts")
        self.assertEqual(show.returncode, 0)
        restarts = int(show.stdout.strip().split("=", 1)[1])
        self.assertGreaterEqual(restarts, 1)
        self.assertEqual(self.run_ctl("stop", "crashy").returncode, 0)

    def test_hap_mode_autostarts_enabled_units_and_records_owner(self):
        unit = self.home / ".config" / "systemd" / "user" / "boot-demo.service"
        unit.write_text(
            "[Unit]\n"
            "Description=Boot Demo\n\n"
            "[Service]\n"
            f'ExecStart={sys.executable} -c "import time; time.sleep(30)"\n'
            "Restart=no\n\n"
            "[Install]\n"
            "WantedBy=default.target\n",
            encoding="utf-8",
        )
        wants = self.home / ".config" / "systemd" / "user" / "default.target.wants"
        wants.mkdir(parents=True, exist_ok=True)
        (wants / "boot-demo.service").symlink_to(unit)

        env = dict(self.env)
        env["OHOS_SYSTEMD_OWNER"] = "hap"
        daemon = subprocess.Popen(
            [sys.executable, str(HERE / "systemd-userd.py"), "--autostart"],
            env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        try:
            pid_file = self.home / ".run" / "ohos-systemd" / "systemd-userd.pid"
            owner_file = self.home / ".run" / "ohos-systemd" / "systemd-userd.owner"
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline and not pid_file.exists():
                time.sleep(0.05)
            self.assertTrue(pid_file.exists(), "daemon did not write its pidfile")
            time.sleep(0.3)
            self.assertEqual(self.run_ctl("is-active", "boot-demo").returncode, 0)
            owner = json.loads(owner_file.read_text(encoding="utf-8"))
            self.assertEqual(owner["pid"], int(pid_file.read_text(encoding="utf-8").strip()))
            self.assertEqual(owner["owner"], "hap")

            shutdown = self.run_ctl("shutdown")
            self.assertEqual(shutdown.returncode, 0, shutdown.stderr)
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline and pid_file.exists():
                time.sleep(0.05)
            self.assertFalse(pid_file.exists())
            self.assertFalse(owner_file.exists())
        finally:
            if daemon.poll() is None:
                daemon.terminate()
                try:
                    daemon.wait(timeout=3)
                except subprocess.TimeoutExpired:
                    daemon.kill()


if __name__ == "__main__":
    unittest.main()
