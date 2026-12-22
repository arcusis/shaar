# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the scenario says about a page that is gone, and what brings it back. The app itself runs only in CI."""

from pathlib import Path
import sys
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from scenarios import move_between_windows as scenario


class MoveBetweenWindowsTests(unittest.TestCase):
    def brings_back(self, *drawn):
        """What helps when the page is drawn or not after each step."""
        with mock.patch.multiple(scenario, is_drawn=mock.Mock(return_value=drawn[0]), time=mock.Mock(**{
                "sleep.return_value": None}), drawn_after_click=mock.Mock(side_effect=drawn[1:])):
            return scenario.what_brings_it_back(mock.Mock())

    def test_a_page_that_comes_back_by_itself_needs_no_click(self):
        self.assertEqual(self.brings_back(True), {"8 seconds": True})

    def test_only_another_tab_helps(self):
        self.assertEqual(self.brings_back(False, False, True, True),
                         {"8 seconds": False, "a click on its tab": False, "another tab and back": True})

    def test_the_colour_is_read_in_the_left_window(self):
        case = mock.Mock(**{"desktop.pixels.return_value": [[255, 255, 255]]})
        self.assertFalse(scenario.is_drawn(case, "after"))
        ((_, points), _) = case.desktop.pixels.call_args
        self.assertLess(points[0][0], scenario.LEFT["x"] + scenario.LEFT["width"])
        case.desktop.pixels.return_value = [list(scenario.PAGE_COLOUR)]
        self.assertTrue(scenario.is_drawn(case, "after"))

    def test_the_control_page_has_no_leave_handler(self):
        pages = Path(__file__).parent / "pages"
        quiet = (pages / "quiet.html").read_text(encoding="utf-8")
        self.assertLess(quiet.index("name === 'pagehide'"), quiet.index("/report.js"))
        self.assertIn("addEventListener('pagehide'", (pages / "report.js").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
