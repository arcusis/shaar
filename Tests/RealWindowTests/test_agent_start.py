# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The scenario for a start by AI agents tells a good answer from a bad one."""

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

import evidence
from fake_desktop import fake_desktop
from scenarios import agent_start as scenario
import steps


OTHER, SHAAR = 5, 7
TABS = {"result": [{"id": name, "url": f"http://127.0.0.1/titled.html?name={name}"} for name in scenario.NAMES]}
CLOSED = {"error": {"code": "notRunning", "message": "Shaar does not run."}}
OFF = {"error": {"code": "switchedOff", "message": "AI control is off."}}
CAME_FORWARD = '{"event": "NSWorkspaceDidActivateApplicationNotification", "app": "Shaar"}\n'


class AgentStartTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.enterContext(mock.patch("time.sleep"))
        app = mock.Mock(desktop=fake_desktop(), pid=SHAAR, info={"CFBundleName": "Shaar"})
        app.pids.return_value, app.running.return_value, app.is_heard.return_value = [SHAAR], SHAAR, False
        self.case = steps.Case(app, evidence.Evidence(Path(directory.name)), "case")
        self.case.look = mock.Mock()
        self.tool = mock.Mock()
        self.log = ""
        self.front = OTHER
        for step in ("close_with_tabs", "quit_app"):
            self.enterContext(mock.patch.object(scenario, step))
        self.enterContext(mock.patch.object(scenario, "AgentTool", return_value=self.tool))
        self.enterContext(mock.patch.object(scenario, "click_dock_icon", return_value=True))
        self.enterContext(mock.patch.object(scenario, "another_app_active", self.other))
        self.enterContext(mock.patch.object(scenario, "wait_until", lambda condition, *_: condition()))

    @contextlib.contextmanager
    def other(self, *_):
        yield mock.Mock(pid=OTHER)

    @contextlib.contextmanager
    def watch(self, pid, log):
        log.parent.mkdir(parents=True, exist_ok=True)
        log.write_text('{"event": "watching"}\n' + self.log, encoding="utf-8")
        yield

    def failed(self, action) -> list[str]:
        self.case.evidence.checks.clear()
        action(self.case)
        return [item.name for item in self.case.evidence.checks if item.status == evidence.FAIL]

    def opened(self, *replies: dict) -> list[str]:
        self.case.desktop.watch = self.watch
        self.case.desktop.session = mock.Mock(return_value={"frontmostPID": self.front})
        self.tool.reply.side_effect = replies or [TABS] * 3
        return self.failed(scenario.opened_by_agents)

    def test_a_quiet_start_passes(self):
        self.assertEqual(self.opened(), [])

    def test_every_agent_needs_the_tabs_of_the_user(self):
        for bad in (CLOSED, {"result": TABS["result"][:1]}):
            self.assertEqual(len(self.opened(TABS, bad, TABS)), 1)

    def test_a_second_copy_or_a_sound_is_a_failure(self):
        self.case.browser.pids.return_value = [SHAAR, 8]
        self.case.browser.is_heard.return_value = True
        self.assertEqual(self.opened(), ["one copy of Shaar runs", "it starts without a sound"])

    def test_shaar_may_not_come_to_the_front_even_for_a_moment(self):
        name = "the other program keeps the keyboard all the time"
        self.log = CAME_FORWARD
        self.assertEqual(self.opened(), [name])
        self.log, self.front = "", SHAAR
        self.assertEqual(self.opened(), [name])

    def clicked(self, before: int, after: int, has_keyboard: bool = True) -> list[str]:
        self.case.browser.window.return_value = {"frame": {"x": 0, "y": 0, "width": 800, "height": 600}}
        self.case.browser.address_field_opens.return_value = has_keyboard
        self.case.desktop.session = mock.Mock(side_effect=[{"frontmostPID": before}, {"frontmostPID": after}])
        return self.failed(scenario.comes_with(scenario.click_window))

    def test_a_click_must_bring_it_to_the_front_with_the_keyboard(self):
        came, keyboard = "the click brings Shaar to the front", "Shaar then has the keyboard"
        self.assertEqual(self.clicked(OTHER, SHAAR), [])
        self.assertEqual(self.clicked(SHAAR, SHAAR), [came])
        self.assertEqual(self.clicked(OTHER, OTHER), [came, keyboard])
        self.assertEqual(self.clicked(OTHER, SHAAR, has_keyboard=False), [keyboard])

    def test_the_setup_waits_for_the_user(self):
        self.case.browser.data_directories.return_value = [self.case.evidence.directory]
        self.case.desktop.session = mock.Mock(return_value={"frontmostPID": OTHER})
        shown = {"title": "Skip Setup"}
        for seen, failures in (([None, shown], 0), ([shown, shown], 1), ([None, None], 1)):
            self.case.browser.element.side_effect = seen
            self.assertEqual(len(self.failed(scenario.setup_waits)), failures)

    def test_a_quit_by_the_user_holds(self):
        quit_by_user = {"error": {"code": "notRunning", "message": "The user has quit Shaar."}}
        self.case.browser.pids.return_value = []
        for replies, failures in (([quit_by_user, TABS], 0), ([CLOSED, TABS], 1), ([quit_by_user, CLOSED], 1)):
            self.tool.reply.side_effect = replies
            self.assertEqual(len(self.failed(scenario.left_closed)), failures)
        self.case.browser.pids.return_value = [SHAAR]
        self.tool.reply.side_effect = [quit_by_user, TABS]
        self.assertEqual(len(self.failed(scenario.left_closed)), 1)

    def test_status_and_a_refused_command_leave_it_closed(self):
        self.case.browser.pids.return_value = []
        self.tool.reply.side_effect = [CLOSED, OFF]
        self.assertEqual(self.failed(scenario.stays_closed), [])
        self.tool.reply.side_effect = [CLOSED, CLOSED]
        self.assertEqual(len(self.failed(scenario.stays_closed)), 1)
        self.case.browser.pids.return_value = [SHAAR]
        self.tool.reply.side_effect = [CLOSED, OFF]
        self.assertEqual(len(self.failed(scenario.stays_closed)), 2)


if __name__ == "__main__":
    unittest.main()
