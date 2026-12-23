# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the scenario measures and when it counts a window as closed. The app itself runs only in CI."""

from pathlib import Path
import re
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import BrowserError
import evidence
from fake_desktop import fake_desktop
from scenarios import close_window_time as scenario
from site_server import Site
from steps import Case

WINDOW, OTHER = 7, 8
PAGE = (Path(__file__).parent / "pages/many.html").read_text(encoding="utf-8")


class CloseWindowTimeTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.site = Site()
        self.addCleanup(self.site.server_close)
        self.addCleanup(self.site.shutdown)
        self.browser = mock.Mock(desktop=fake_desktop(), site=self.site)
        self.browser.window.return_value = {"id": WINDOW}
        self.browser.box.return_value = {"x": 0, "y": 0}
        self.case = Case(self.browser, evidence.Evidence(Path(directory.name)), "case")
        self.case.look, self.case.check = mock.Mock(), mock.Mock()
        self.lost = []
        self.browser.desktop.command_click.side_effect = self.follow_link

    def report(self, page, event):
        self.site.receive({"page": page, "event": event})

    def follow_link(self, x, y):
        number = int(y // scenario.CELL * scenario.COLUMNS + x // scenario.CELL)
        if number in self.lost:
            self.lost.remove(number)
        else:
            self.report(f"open-{number}", "load")

    def open_many(self, count):
        with mock.patch.object(scenario, "open_page", side_effect=lambda *_: self.report(scenario.LINKS, "load")), \
                mock.patch.object(scenario, "wait_until", side_effect=lambda condition, *_: condition()):
            scenario.open_many(self.case, count)

    def closing_time(self):
        with mock.patch.object(scenario.time, "sleep"):
            return scenario.closing_time(self.case)

    def test_each_link_is_clicked_once_and_a_lost_click_again(self):
        self.lost = [3, 27]
        self.open_many(60)
        self.assertEqual(scenario.open_pages(self.site), {scenario.LINKS, *(f"open-{number}" for number in range(59))})
        self.assertEqual(self.browser.desktop.command_click.call_count, 59 + 2)

    def test_pages_that_do_not_open_stop_the_case(self):
        self.lost = [3] * scenario.TRIES
        with self.assertRaisesRegex(BrowserError, "9 of 10"):
            self.open_many(10)

    def test_a_page_that_ended_is_not_open(self):
        for page in ("first", "second"):
            self.report(page, "load")
        time.sleep(0.001)
        self.report("first", "pagehide")
        self.assertEqual(scenario.open_pages(self.site), {"second"})

    def test_the_page_has_its_links_where_they_are_clicked(self):
        self.assertIn(f"repeat({scenario.COLUMNS}, {scenario.CELL}px); grid-auto-rows: {scenario.CELL}px", PAGE)
        self.assertTrue(re.search(r"titled\.html\?name=open-\$\{number\}", PAGE))

    def test_the_time_ends_when_this_window_is_gone(self):
        self.browser.windows.side_effect = [[{"id": WINDOW}, {"id": OTHER}], [{"id": WINDOW}], [{"id": OTHER}]]
        self.browser.desktop.key.side_effect = lambda *_: self.report("first", "pagehide")
        self.report("older", "pagehide")
        taken = scenario.closing_time(self.case)
        self.assertGreaterEqual(taken["window"], 20)
        self.assertEqual(taken["pages"], 1)
        self.assertLess(taken["last page"], taken["window"])
        self.browser.desktop.key.assert_called_once_with("w", "cmd+shift")

    def test_a_window_that_stays_has_no_time(self):
        with mock.patch.object(scenario, "wait_until", return_value=False):
            self.assertEqual(self.closing_time(), {"window": None, "pages": 0, "first page": None, "last page": None})

    def passes(self, action, *times):
        with mock.patch.multiple(scenario, open_page=mock.Mock(), open_many=mock.Mock(),
                                 closing_time=mock.Mock(side_effect=[{"window": taken} for taken in times])):
            action(self.case)
        return self.case.check.call_args.args[1]

    def test_every_window_has_to_close(self):
        times = [40] * scenario.SHORT_ROUNDS
        self.assertTrue(self.passes(scenario.one_page, *times))
        self.assertEqual(self.browser.open_window.call_count, scenario.SHORT_ROUNDS - 1)
        self.assertFalse(self.passes(scenario.one_page, *times[1:], None))
        self.assertTrue(self.passes(scenario.many_pages(100), 900))
        self.assertFalse(self.passes(scenario.many_pages(100), None))


if __name__ == "__main__":
    unittest.main()
