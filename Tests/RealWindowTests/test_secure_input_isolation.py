# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit tests for the secure_input_isolation real-window scenario."""

from __future__ import annotations

import contextlib
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from agent_tool import AgentTool
import evidence
from fake_desktop import fake_desktop
from scenarios import secure_input_isolation as scenario
import select_runs
import steps


OUTLINE = '- textbox "Passphrase" [e4]'


def state(enabled: bool, pid: int | None, autofill_windows: list[dict] | None = None,
          autofill_pids: list[int] | None = None) -> dict:
    return {
        "enabled": enabled,
        "pid": pid,
        "frontmost": "Shaar" if enabled else "Other",
        "frontmostPID": pid or 999,
        "autoFillPanel": {
            "running": bool(autofill_pids or autofill_windows),
            "pids": autofill_pids or [],
            "windows": autofill_windows or [],
        },
    }


class SecureInputIsolationTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.enterContext(mock.patch("time.sleep"))
        self.desktop = fake_desktop()
        self.browser = mock.Mock(desktop=self.desktop, pid=4242, window_id=10)
        self.browser.site.origin = "http://127.0.0.1:1234"
        self.browser.quit.return_value = True
        self.browser.large_windows.side_effect = [[{"id": 10}], [{"id": 10}, {"id": 20}]]
        self.case = steps.Case(self.browser, evidence.Evidence(Path(directory.name)), "case")
        self.tool = mock.Mock(spec=AgentTool)

    def results(self):
        return {item.name: item.status for item in self.case.evidence.checks}

    def test_registered_in_select_runs(self):
        shard_members = [name for _, members in select_runs.SHARDS for name in members]
        self.assertIn("secure_input_isolation", shard_members)

    def test_case2_agent_detects_secure_input_and_autofill_panel_leaks(self):
        panel_win = [{"id": 77, "pid": 8888, "owner": "AutoFillPanelService", "layer": 101, "onScreen": False}]
        self.desktop.secure_input.side_effect = [
            state(False, None),                                # control
            state(True, 4242),                                 # hidden click leak
            state(False, None, panel_win, [8888]),             # hidden fill AutoFillPanel window leak
            state(True, 8888, panel_win, [8888]),              # visible click leak
            state(True, 4242),                                 # visible fill leak
            state(False, None),                                # navigate away
            state(False, None),                                # close hidden tab
            state(False, None),                                # after agent finishes
        ]
        self.tool.tab.return_value = "T-visible"
        self.tool.ask.side_effect = lambda *args: (
            {"id": "T-hidden"} if args[:2] == ("tab", "open")
            else {"snapshot": OUTLINE} if args[0] == "snapshot"
            else {}
        )
        self.tool.value.side_effect = ["invented-hidden-1", "invented-visible-2"]
        with (mock.patch.object(scenario, "AgentTool", return_value=self.tool),
              mock.patch.object(scenario, "another_app_active", return_value=contextlib.nullcontext())):
            scenario.agent_background_password_field(self.case)
        results = self.results()
        self.assertEqual(results["control: no secure input before agent touches password fields"], "pass")
        self.assertEqual(results["no secure input or AutoFillPanel leak after agent click (hidden tab)"], "fail")
        self.assertEqual(results["no secure input or AutoFillPanel leak after agent fill (hidden tab)"], "fail")
        self.assertEqual(results["no secure input or AutoFillPanel leak after agent click (visible tab)"], "fail")
        self.assertEqual(results["no secure input leak after agent finishes"], "pass")

    def test_case1_person_transitions_pass_when_secure_input_clears_every_time(self):
        self.browser.site.state.return_value = {"focus": "pw"}
        self.desktop.secure_input.side_effect = [
            state(True, 4242),   # person-app focused
            state(False, None),  # switched to other app
            state(True, 4242),   # switched back to Shaar
            state(False, None),  # switched to another tab
            state(True, 4242),   # person-nav focused
            state(False, None),  # navigated away
            state(False, None),  # switched to other app after navigating away
            state(False, None),  # switched back to Shaar on non-password page
            state(True, 4242),   # person-close-tab focused
            state(False, None),  # closed tab
            state(True, 4242),   # person-close-win focused
            state(False, None),  # closed window
            state(True, 4242),   # person-quit focused
            state(False, None),  # quit Shaar
        ]
        self.tool.tab.return_value = "T-person"
        self.tool.value.return_value = "abc"
        with (mock.patch.object(scenario, "AgentTool", return_value=self.tool),
              mock.patch.object(scenario, "another_app_active", return_value=contextlib.nullcontext())):
            scenario.person_password_field_transitions(self.case)
        results = self.results()
        self.assertTrue(all(status == "pass" for status in results.values()), results)

    def test_case1_detects_stuck_autofill_panel_after_quit(self):
        self.browser.site.state.return_value = {"focus": "pw"}
        stuck = state(True, 8888, [{"id": 77, "pid": 8888, "owner": "AutoFillPanelService", "layer": 101,
                                    "onScreen": False}], [8888])
        calls = iter([
            state(True, 4242),   # person-app focused
            state(False, None),  # switched to other app
            state(True, 4242),   # switched back to Shaar
            state(False, None),  # switched to another tab
            state(True, 4242),   # person-nav focused
            state(False, None),  # navigated away
            state(False, None),  # switched to other app after navigating away
            state(False, None),  # switched back to Shaar on non-password page
            state(True, 4242),   # person-close-tab focused
            state(False, None),  # closed tab
            state(True, 4242),   # person-close-win focused
            state(False, None),  # closed window
            state(True, 4242),   # person-quit focused
        ])
        self.desktop.secure_input.side_effect = lambda: next(calls, stuck)
        self.tool.tab.return_value = "T-person"
        self.tool.value.return_value = "abc"
        with (mock.patch.object(scenario, "AgentTool", return_value=self.tool),
              mock.patch.object(scenario, "SETTLE_SECONDS", 0.0),
              mock.patch.object(scenario, "another_app_active", return_value=contextlib.nullcontext())):
            scenario.person_password_field_transitions(self.case)
        results = self.results()
        self.assertEqual(results["secure input clears immediately after quitting Shaar"], "fail")


if __name__ == "__main__":
    unittest.main()
