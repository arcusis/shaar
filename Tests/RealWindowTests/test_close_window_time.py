# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the scenario measures and when it counts a window as closed. The app itself runs only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import evidence
from fake_desktop import fake_desktop
from scenarios import close_window_time as scenario
from steps import Case

WINDOW, OTHER = 7, 8


class CloseWindowTimeTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.browser = mock.Mock(desktop=fake_desktop())
        self.browser.window.return_value = {"id": WINDOW}
        self.case = Case(self.browser, evidence.Evidence(Path(directory.name)), "case")
        self.case.look = mock.Mock()
        self.case.check = mock.Mock()

    def test_the_time_ends_when_this_window_is_gone(self):
        self.browser.windows.side_effect = [[{"id": WINDOW}, {"id": OTHER}], [{"id": WINDOW}], [{"id": OTHER}]]
        self.assertGreaterEqual(scenario.closing_time(self.case), 20)
        self.browser.desktop.key.assert_called_once_with("w", "cmd+shift")

    def test_a_window_that_stays_has_no_time(self):
        with mock.patch.object(scenario, "wait_until", return_value=False):
            self.assertIsNone(scenario.closing_time(self.case))

    def passes(self, action, **replaced):
        with mock.patch.multiple(scenario, open_pages=mock.Mock(), **replaced):
            action(self.case)
        return self.case.check.call_args.args[1]

    def test_every_round_has_to_close(self):
        self.assertTrue(self.passes(scenario.one_page, closing_time=mock.Mock(return_value=40)))
        self.assertEqual(self.browser.open_window.call_count, scenario.SHORT_ROUNDS - 1)
        times = [40] * (scenario.SHORT_ROUNDS - 1) + [None]
        self.assertFalse(self.passes(scenario.one_page, closing_time=mock.Mock(side_effect=times)))

    def test_a_time_counts_only_with_all_pages_open(self):
        for tabs, taken, right in ((100, 900, True), (99, 900, False), (100, None, False)):
            with self.subTest(tabs=tabs, taken=taken):
                found = self.passes(scenario.many_pages, tab_count=lambda _, tabs=tabs: tabs,
                                    closing_time=lambda _, taken=taken: taken)
                self.assertEqual(bool(found), right)


if __name__ == "__main__":
    unittest.main()
