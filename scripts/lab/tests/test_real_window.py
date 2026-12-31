# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit tests for scripts/lab/real_window.py."""

from __future__ import annotations

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from lab import common, real_window


REPO_ROOT = Path(__file__).resolve().parents[3]

REQUIRED_BLOCKED_FROM_SPEC = (
    "permissions",
    "location_answers",
    "screen_sharing",
    "call_with_sharing",
    "notifications",
    "bluetooth_question",
    "certificate_choice",
    "certificate_and_media",
    "payments",
    "update",
    "upgrade_retention",
    "large_upgrade",
    "muted_tabs",
    "launch_shortcuts",
    "own_fullscreen_window",
    "agent_start",
    "public_sites",
)


class RealWindowTests(unittest.TestCase):
    def test_every_spec_forbidden_scenario_is_blocked(self) -> None:
        available = real_window.discover_scenarios(REPO_ROOT)
        for name in REQUIRED_BLOCKED_FROM_SPEC:
            self.assertIsNotNone(real_window.forbidden_reason(name), f"{name} must be blocked")
            if name in available:
                with self.assertRaises(common.LabSafetyError):
                    real_window.validate_requested_scenarios([name], available)

    def test_webkit_prefix_scenarios_are_all_blocked(self) -> None:
        available = real_window.discover_scenarios(REPO_ROOT)
        webkit_scenarios = [name for name in available if name.startswith("webkit_")]
        self.assertGreater(len(webkit_scenarios), 0)
        for name in webkit_scenarios:
            self.assertIsNotNone(real_window.forbidden_reason(name))
            with self.assertRaises(common.LabSafetyError):
                real_window.validate_requested_scenarios([name], available)

    def test_safe_partition_excludes_all_forbidden_and_allows_safe(self) -> None:
        available = real_window.discover_scenarios(REPO_ROOT)
        safe, blocked = real_window.partition_scenarios(available)
        self.assertIn("launch", safe)
        self.assertIn("windows", safe)
        self.assertIn("close_window_time", safe)
        for name in REQUIRED_BLOCKED_FROM_SPEC:
            self.assertNotIn(name, safe)
        for name in safe:
            self.assertFalse(name.startswith("webkit_"))
        self.assertGreater(len(blocked), len(REQUIRED_BLOCKED_FROM_SPEC))

    def test_unknown_scenario_raises_value_error(self) -> None:
        available = real_window.discover_scenarios(REPO_ROOT)
        with self.assertRaises(ValueError):
            real_window.validate_requested_scenarios(["definitely_not_a_scenario"], available)

    def test_refuses_personal_mac(self) -> None:
        personal = common.MachineSnapshot(
            hostname="personal-laptop.example",
            authorized_marker=False,
            load=common.LoadAverage(1.0, 1.0, 1.0),
            cpu_count=16,
            free_disk_gb=200.0,
            screen_locked=False,
            on_console=True,
            connected_audio_devices=(),
        )
        with self.assertRaises(common.LabSafetyError):
            real_window.enforce_test_mac_safety(personal)

    def test_refuses_connected_airpods(self) -> None:
        with_airpods = common.MachineSnapshot(
            hostname="test-mac.example",
            authorized_marker=True,
            load=common.LoadAverage(1.0, 1.0, 1.0),
            cpu_count=12,
            free_disk_gb=74.0,
            screen_locked=False,
            on_console=True,
            connected_audio_devices=("Wireless AirPods",),
        )
        with self.assertRaises(common.LabSafetyError):
            real_window.enforce_test_mac_safety(with_airpods)

    def test_refuses_locked_screen_with_unlock_and_vm_guidance(self) -> None:
        locked = common.MachineSnapshot(
            hostname="test-mac.example",
            authorized_marker=True,
            load=common.LoadAverage(1.0, 1.0, 1.0),
            cpu_count=12,
            free_disk_gb=74.0,
            screen_locked=True,
            on_console=True,
            connected_audio_devices=(),
        )
        with self.assertRaises(common.LabSafetyError) as ctx:
            real_window.enforce_test_mac_safety(locked)
        message = str(ctx.exception)
        self.assertIn("locked", message.lower())
        self.assertIn("74.0 GB", message)
        self.assertIn("Virtualization.framework", message)

    def test_unlocked_test_mac_passes_and_invokes_runner(self) -> None:
        unlocked = common.MachineSnapshot(
            hostname="test-mac.example",
            authorized_marker=True,
            load=common.LoadAverage(1.5, 1.2, 1.0),
            cpu_count=12,
            free_disk_gb=74.0,
            screen_locked=False,
            on_console=True,
            connected_audio_devices=(),
        )
        captured: list[tuple[str, str]] = []

        class FakeResult:
            returncode = 0

        def fake_exec(host: str, cmd: str, **_kwargs) -> FakeResult:
            captured.append((host, cmd))
            return FakeResult()

        config = real_window.RealWindowConfig(
            host="test-lab-host",
            local_repo=REPO_ROOT,
            scenarios=("launch", "windows"),
        )
        code = real_window.run_real_window(
            config,
            snapshot_fn=lambda _host: unlocked,
            exec_fn=fake_exec,
        )
        self.assertEqual(code, 0)
        self.assertEqual(len(captured), 1)
        self.assertEqual(captured[0][0], "test-lab-host")
        self.assertIn("GITHUB_ACTIONS=true", captured[0][1])
        self.assertIn("scripts/real_window/run.py", captured[0][1])
        self.assertIn("--scenarios launch,windows", captured[0][1])


if __name__ == "__main__":
    unittest.main()
