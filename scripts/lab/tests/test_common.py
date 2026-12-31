# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit tests for scripts/lab/common.py."""

from __future__ import annotations

from pathlib import Path
import plistlib
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from lab import common


class CommonTests(unittest.TestCase):
    def test_assert_test_machine_fails_closed_without_marker_or_allowlist(self) -> None:
        with self.assertRaises(common.LabSafetyError):
            common.assert_test_machine("personal-laptop.example")
        with self.assertRaises(common.LabSafetyError):
            common.assert_test_machine("test-mac.example", allowed_hosts=(), authorized_marker=False)

    def test_assert_test_machine_allows_marker_or_explicit_allowlist(self) -> None:
        common.assert_test_machine("test-mac.example", authorized_marker=True)
        common.assert_test_machine("test-mac.example", allowed_hosts=("test-mac.example",))
        common.assert_test_machine("TEST-MAC.EXAMPLE.", allowed_hosts=("test-mac.example",))
        with self.assertRaises(common.LabSafetyError):
            common.assert_test_machine("personal-laptop.example", allowed_hosts=("test-mac.example",))

    def test_parse_uptime_load(self) -> None:
        mac_uptime = "15:10  up 4 days,  2:14, 2 users, load averages: 2.34 3.12 2.89"
        load = common.parse_uptime_load(mac_uptime)
        self.assertIsNotNone(load)
        assert load is not None
        self.assertAlmostEqual(load.one, 2.34)
        self.assertAlmostEqual(load.five, 3.12)
        self.assertAlmostEqual(load.fifteen, 2.89)

        sysctl_out = "{ 0.75 1.20 1.05 }"
        load2 = common.parse_uptime_load(sysctl_out)
        self.assertIsNotNone(load2)
        assert load2 is not None
        self.assertAlmostEqual(load2.one, 0.75)

    def test_parse_df_free_gb(self) -> None:
        df_out = (
            "Filesystem 1024-blocks Used Available Capacity iused ifree %iused Mounted on\n"
            "/dev/disk3s1s1 482797652 13631488 77594624 15% 493000 774000000 0% /\n"
        )
        self.assertEqual(common.parse_df_free_gb(df_out), 74.0)

    def test_parse_ioreg_screen_state(self) -> None:
        locked_plist = plistlib.dumps(
            {
                "IOConsoleLocked": True,
                "IOConsoleUsers": [
                    {
                        "kCGSSessionUserNameKey": "testuser",
                        "CGSSessionScreenIsLocked": True,
                        "kCGSSessionOnConsoleKey": True,
                    }
                ],
            }
        )
        self.assertEqual(common.parse_ioreg_screen_state(locked_plist), (True, True))

        unlocked_plist = plistlib.dumps(
            {
                "IOConsoleLocked": False,
                "IOConsoleUsers": [
                    {
                        "kCGSSessionUserNameKey": "testuser",
                        "CGSSessionScreenIsLocked": False,
                        "kCGSSessionOnConsoleKey": True,
                    }
                ],
            }
        )
        self.assertEqual(common.parse_ioreg_screen_state(unlocked_plist), (False, True))

    def test_parse_bluetooth_audio_ignores_not_connected_and_catches_connected(self) -> None:
        not_connected = """
Bluetooth:
      Connected:
          Magic Keyboard:
              Address: AA:BB:CC:DD:EE:FF
      Not Connected:
          Wireless AirPods:
              Address: 20:F4:D4:03:1F:F6
"""
        self.assertEqual(common.parse_bluetooth_audio(not_connected), ())

        connected = """
Bluetooth:
      Connected:
          Wireless AirPods:
              Address: 20:F4:D4:03:1F:F6
          Magic Trackpad:
              Address: 11:22:33:44:55:66
      Not Connected:
          Sony WH-1000XM5:
              Address: 77:88:99:AA:BB:CC
"""
        self.assertEqual(common.parse_bluetooth_audio(connected), ("Wireless AirPods",))
        with self.assertRaises(common.LabSafetyError):
            common.assert_no_bluetooth_audio(("Wireless AirPods",))

    def test_summarize_timings(self) -> None:
        summary = common.summarize_timings([1.0, 2.0, 3.0, 4.0, 10.0])
        self.assertEqual(summary.count, 5)
        self.assertEqual(summary.best, 1.0)
        self.assertEqual(summary.median, 3.0)
        self.assertEqual(summary.worst, 10.0)
        self.assertAlmostEqual(summary.mean, 4.0)
        self.assertEqual(summary.p95, 10.0)

    def test_build_rsync_and_ssh_commands(self) -> None:
        rsync = common.build_rsync_command(Path("/tmp/worktree"), "test-lab-host", "~/Library/Caches/shaar-lab/src")
        self.assertEqual(rsync[0], "rsync")
        self.assertIn("--delete", rsync)
        self.assertIn(".git", rsync)
        self.assertTrue(rsync[-1].startswith("test-lab-host:"))

        ssh = common.build_ssh_command("test-lab-host", "uptime")
        self.assertEqual(ssh[-2:], ["test-lab-host", "uptime"])
        self.assertIn("BatchMode=yes", ssh)

    def test_sanitize_slot_name(self) -> None:
        self.assertEqual(common.sanitize_slot_name("ci/lane-a test!"), "ci-lane-a-test")
        self.assertEqual(common.sanitize_slot_name("///"), "default")

    def test_rsync_target_guard_refuses_unsafe_targets(self) -> None:
        unsafe_targets = (
            "",
            "   ",
            "~",
            "~/",
            "$HOME",
            "$HOME/",
            "/",
            "///",
            "/tmp/shaar-lab/src",
            "/var/tmp/shaar-lab/src",
            "~other/Library/Caches/shaar-lab/src",
            "Library/Caches/shaar-lab/src",
            "~/Desktop",
            "~/Library/Caches",
            "~/Library/Caches/shaar-lab",
            "~/Library/Caches/shaar-lab/",
            "~/Library/Caches/shaar-lab/.",
            "$HOME/Library/Caches/shaar-lab",
            "~/Library/Caches/shaar-lab-evil/src",
            "~/Library/Caches/shaar-lab/..",
            "~/Library/Caches/shaar-lab/worktrees/../../Desktop",
            "$HOME/Library/Caches/shaar-lab/..",
            "~/Library/Caches/shaar-lab/src\nrm -rf ~",
        )
        for target in unsafe_targets:
            with self.subTest(target=target):
                with self.assertRaises(common.LabSafetyError):
                    common.assert_safe_rsync_target(target)
                with self.assertRaises(common.LabSafetyError):
                    common.build_rsync_command(Path("/tmp/worktree"), "test-lab-host", target)

    def test_rsync_target_guard_allows_subdirectories_inside_shaar_lab(self) -> None:
        self.assertEqual(
            common.assert_safe_rsync_target("~/Library/Caches/shaar-lab/src"),
            "Library/Caches/shaar-lab/src",
        )
        self.assertEqual(
            common.assert_safe_rsync_target("$HOME/Library/Caches/shaar-lab/worktrees/lane-a/src/"),
            "Library/Caches/shaar-lab/worktrees/lane-a/src",
        )


class PathQuotingTests(unittest.TestCase):
    def test_remote_shell_path_expands_tilde_via_home_not_literal_tilde(self) -> None:
        self.assertEqual(common.remote_shell_path("~/Library/Caches/shaar-lab"), '"$HOME/Library/Caches/shaar-lab"')
        self.assertEqual(common.remote_shell_path("$HOME/Library/Caches/shaar-lab"), '"$HOME/Library/Caches/shaar-lab"')
        self.assertNotIn('"~/', common.remote_shell_path("~/foo/bar"))
        self.assertEqual(common.rsync_remote_path("~/Library/Caches/shaar-lab/src"), "Library/Caches/shaar-lab/src")
        self.assertEqual(common.rsync_remote_path("$HOME/Library/Caches/shaar-lab/src"), "Library/Caches/shaar-lab/src")


if __name__ == "__main__":
    unittest.main()
