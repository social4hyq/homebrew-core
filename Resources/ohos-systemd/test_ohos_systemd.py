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

    def run_ctl(self, *args):
        return subprocess.run(
            [sys.executable, SYSTEMCTL, "--user", *args],
            env=self.env,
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


if __name__ == "__main__":
    unittest.main()
