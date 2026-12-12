#!/usr/bin/env python3
"""Unit tests for the brewui-host command allowlist (no jobs are started)."""

import importlib.util
import unittest
from pathlib import Path

SPEC = importlib.util.spec_from_file_location("brewui_host", Path(__file__).with_name("brewui-host.py"))
HOST = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(HOST)


class BrewOperations(unittest.TestCase):
    def test_read_commands(self):
        for arguments in (
            ["info", "--installed", "--json=v2"],
            ["doctor", "--json"],
            ["config"],
            ["tap"],
            ["cleanup", "--dry-run"],
        ):
            executable, argv, kind = HOST.resolve_command(arguments)
            self.assertEqual((executable, argv, kind), (HOST.BREW, arguments, "read"))

    def test_write_and_preview_commands(self):
        self.assertEqual(HOST.resolve_command(["install", "--formula", "wget"])[2], "write")
        self.assertEqual(HOST.resolve_command(["reinstall", "--formula", "wget"])[2], "write")
        self.assertEqual(HOST.resolve_command(["upgrade", "--dry-run", "--formula", "wget"])[2], "preview")
        self.assertEqual(HOST.resolve_command(["upgrade", "--dry-run", "--cask", "demo"])[2], "preview")
        self.assertEqual(HOST.resolve_command(["upgrade", "--formula", "wget"])[2], "write")
        self.assertEqual(HOST.resolve_command(["upgrade", "--cask", "demo"])[2], "write")
        self.assertEqual(HOST.resolve_command(["uninstall", "--formula", "wget"])[2], "write")
        self.assertEqual(HOST.resolve_command(["uninstall", "--cask", "demo"])[2], "write")
        self.assertEqual(HOST.resolve_command(["pin", "wget"])[2], "write")
        self.assertEqual(HOST.resolve_command(["unpin", "wget"])[2], "write")
        self.assertEqual(HOST.resolve_command(["tap", "user/repo"])[2], "write")
        self.assertEqual(HOST.resolve_command(["untap", "user/repo"])[2], "write")
        self.assertEqual(HOST.resolve_command(["update"])[2], "write")
        self.assertEqual(HOST.resolve_command(["cleanup"])[2], "write")
        self.assertEqual(HOST.resolve_command(["cleanup", "--prune=all"])[2], "write")

    def test_self_management_stays_in_the_terminal(self):
        for name in ("brewui-desktop", "harbor-app", "harbor-desktop"):
            with self.assertRaises(ValueError):
                HOST.resolve_command(["uninstall", "--formula", name])
            with self.assertRaises(ValueError):
                HOST.resolve_command(["reinstall", "--formula", name])

    def test_brew_services_operations(self):
        for cmd in ("start", "stop", "restart"):
            exe, argv, kind = HOST.resolve_command(["brew-services", cmd, "mihomo"])
            self.assertEqual((exe, argv, kind), (HOST.BREW_SERVICES, [cmd, "mihomo"], "write"))
        self.assertEqual(HOST.resolve_command(["brew-services", "cleanup"])[2], "write")
        for self_svc in ("brewui-desktop", "harbor-desktop"):
            with self.assertRaises(ValueError):
                HOST.resolve_command(["brew-services", "stop", self_svc])
        with self.assertRaises(ValueError):
            HOST.resolve_command(["brew-services", "start", "--all"])

    def test_unsupported_brew_operation(self):
        with self.assertRaises(ValueError):
            HOST.resolve_command(["ohos-app-not-a-command"])
        with self.assertRaises(ValueError):
            HOST.resolve_command(["install", "wget"])
        with self.assertRaises(ValueError):
            HOST.resolve_command(["search", "wget"])


class OhosAppState(unittest.TestCase):
    def test_state_is_a_read_operation(self):
        for arguments in (["ohos-app", "state"], ["ohos-app", "state", "--json"]):
            executable, argv, kind = HOST.resolve_command(arguments)
            self.assertEqual(executable, HOST.OHOS_APP)
            self.assertEqual(argv, arguments[1:])
            self.assertEqual(kind, "read")

    def test_state_accepts_a_short_or_canonical_desktop_id(self):
        for target in ("demo-desktop", "social4hyq/core/demo-desktop"):
            _, argv, kind = HOST.resolve_command(["ohos-app", "state", target])
            self.assertEqual(argv, ["state", target])
            self.assertEqual(kind, "read")
        _, argv, _ = HOST.resolve_command(["ohos-app", "state", "demo-desktop", "--json"])
        self.assertEqual(argv, ["state", "demo-desktop", "--json"])

    def test_state_rejects_other_commands_and_flags(self):
        for arguments in (
            ["ohos-app", "state", "demo-desktop", "--device", "tablet-1"],
            ["ohos-app", "state", "demo-desktop", "extra"],
            ["ohos-app", "state", "wget"],
            ["ohos-app", "list"],
            ["ohos-app", "info", "demo-desktop"],
            ["ohos-app"],
        ):
            with self.assertRaises(ValueError, msg=str(arguments)):
                HOST.resolve_command(arguments)


class OhosAppInstall(unittest.TestCase):
    def test_install_is_a_write_operation(self):
        executable, argv, kind = HOST.resolve_command(["ohos-app", "install", "demo-desktop"])
        self.assertEqual(executable, HOST.OHOS_APP)
        self.assertEqual(argv, ["install", "demo-desktop"])
        self.assertEqual(kind, "write")

    def test_install_allows_variant_start_and_json(self):
        _, argv, kind = HOST.resolve_command(
            ["ohos-app", "install", "social4hyq/core/demo-desktop", "--variant", "acl", "--start", "--json"])
        self.assertEqual(argv, ["install", "social4hyq/core/demo-desktop", "--variant", "acl", "--start", "--json"])
        self.assertEqual(kind, "write")
        _, argv, _ = HOST.resolve_command(["ohos-app", "install", "demo-desktop", "--json", "--variant", "basic"])
        self.assertEqual(argv, ["install", "demo-desktop", "--json", "--variant", "basic"])

    def test_install_rejects_device_selection_and_arbitrary_flags(self):
        for arguments in (
            ["ohos-app", "install", "demo-desktop", "--device", "tablet-1"],
            ["ohos-app", "install", "demo-desktop", "--method", "sideload"],
            ["ohos-app", "install", "demo-desktop", "--signing-profile", "other"],
            ["ohos-app", "install", "demo-desktop", "--purge"],
            ["ohos-app", "install", "demo-desktop", "--variant"],
            ["ohos-app", "install", "demo-desktop", "--variant", "../etc"],
            ["ohos-app", "install", "--variant", "acl"],
            ["ohos-app", "install", "demo-desktop", "extra"],
            ["ohos-app", "install", "../demo-desktop"],
            ["ohos-app", "install", "demo-desktop.rb"],
            ["ohos-app", "uninstall", "demo-desktop"],
        ):
            with self.assertRaises(ValueError, msg=str(arguments)):
                HOST.resolve_command(arguments)

    def test_brewui_and_harbor_haps_stay_in_the_terminal(self):
        for target in ("harbor-desktop",
                       "social4hyq/core/harbor-desktop"):
            with self.assertRaises(ValueError, msg=target):
                HOST.resolve_command(["ohos-app", "install", target])


class JobEnvironment(unittest.TestCase):
    def test_ohos_app_receives_the_real_homebrew_prefix(self):
        # ohos-app discovers desktop descriptors under $HOMEBREW_PREFIX/opt;
        # without it the state report silently comes back empty.
        env = HOST.brew_environment()
        self.assertEqual(env["HOMEBREW_PREFIX"], str(HOST.BREW.parent.parent))
        self.assertEqual(env["HOME"], str(HOST.HOME))
        self.assertTrue(env["PATH"].startswith(str(HOST.BREW.parent)))


if __name__ == "__main__":
    unittest.main()
