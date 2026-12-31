# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit tests for the localhost_error_pill real-window scenario (#4578)."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from evidence import FAIL, NOT_TESTED, PASS, Evidence
from scenarios import localhost_error_pill
from steps import Case


PILL_NODE = {
    "role": "AXButton",
    "label": "Local errors: 2",
    "frame": {"x": 800, "y": 600, "width": 60, "height": 28},
}
OPEN_CONSOLE_NODE = {
    "role": "AXButton",
    "title": "Open Console",
    "frame": {"x": 700, "y": 540, "width": 100, "height": 24},
}
OPEN_NETWORK_NODE = {
    "role": "AXButton",
    "title": "Open Network",
    "frame": {"x": 810, "y": 540, "width": 100, "height": 24},
}
CLOSE_INSPECTOR_NODE = {
    "role": "AXButton",
    "title": "Close Inspector",
    "frame": {"x": 950, "y": 100, "width": 24, "height": 24},
}


class LocalhostErrorPillTests(unittest.TestCase):
    def make_case(self, has_old_setup: bool = False):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        evidence = Evidence(Path(directory.name))
        browser = mock.Mock()
        browser.has_old_setup = has_old_setup
        browser.desktop = mock.Mock()
        browser.site = mock.Mock()
        browser.running.return_value = 0
        case = Case(browser, evidence, "localhost error pill opens Local issues popover")
        return case, browser, evidence

    def test_old_baseline_records_not_tested(self):
        case, browser, evidence = self.make_case(has_old_setup=True)
        localhost_error_pill.click_localhost_error_pill(case)
        browser.open.assert_not_called()
        self.assertEqual([item.status for item in evidence.checks], [NOT_TESTED])

    def test_happy_path_clicks_pill_verifies_popover_and_opens_console(self):
        case, browser, evidence = self.make_case()
        popover_nodes = [
            PILL_NODE,
            {"role": "AXStaticText", "value": "Local issues"},
            OPEN_CONSOLE_NODE,
            OPEN_NETWORK_NODE,
        ]
        elements = {
            "Open Console": OPEN_CONSOLE_NODE,
            "Open Network": OPEN_NETWORK_NODE,
            "Close Inspector": CLOSE_INSPECTOR_NODE,
        }
        browser.element.side_effect = lambda name: elements.get(name)

        with (
            mock.patch.object(localhost_error_pill, "app_nodes", side_effect=[[PILL_NODE], popover_nodes]),
            mock.patch.object(localhost_error_pill.time, "sleep"),
            mock.patch.object(case, "look"),
        ):
            localhost_error_pill.click_localhost_error_pill(case)

        browser.open.assert_called_once_with(localhost_error_pill.PAGE, "localhost-errors")
        browser.desktop.move.assert_called_once_with(830.0, 614.0)
        self.assertEqual(
            browser.desktop.click.call_args_list,
            [mock.call(830.0, 614.0), mock.call(750.0, 552.0)],
        )
        browser.click_control.assert_called_once_with("Close Inspector")
        self.assertEqual([item.status for item in evidence.checks], [PASS, PASS, PASS])

    def test_popover_missing_fails_check(self):
        case, browser, evidence = self.make_case()
        browser.element.return_value = None

        with (
            mock.patch.object(localhost_error_pill, "app_nodes", return_value=[PILL_NODE]),
            mock.patch.object(localhost_error_pill, "wait_until", side_effect=[PILL_NODE, None]),
            mock.patch.object(localhost_error_pill.time, "sleep"),
            mock.patch.object(case, "look"),
        ):
            localhost_error_pill.click_localhost_error_pill(case)

        self.assertEqual([item.status for item in evidence.checks], [PASS, FAIL])
        browser.click_control.assert_not_called()


if __name__ == "__main__":
    unittest.main()
