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
    header = ()  # What the header of the sidebar says, one after the other.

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

    typed = scenario.TEXT + scenario.LETTER

    def drive(self, action, *, sheets, loaded=True, notice=False, beside=(True,), text=scenario.TEXT, ends=True):
        """The checks of a case and whether they pass. `sheets`: when a question comes. `beside`: where the row is."""
        case = mock.MagicMock(**{"wait_sheet.side_effect": list(sheets),
                                 "site.wait.return_value": loaded and {"data": {"value": self.typed}},
                                 "browser.element.return_value": notice, "press.return_value": 0,
                                 "sheet.return_value": {}, "browser.running.return_value": not ends,
                                 "check.side_effect": lambda name, passed, detail="": bool(passed)})
        clock = mock.Mock(**{"monotonic.return_value": 0})
        with mock.patch.multiple(scenario, write=mock.DEFAULT, side_by_side=mock.DEFAULT, drag_to_window=mock.DEFAULT,
                                 is_beside=mock.Mock(side_effect=list(beside)), time=clock,
                                 has_text=mock.Mock(return_value=text), check_on_screen=mock.DEFAULT,
                                 wait_until=lambda ready, *_: ready(), press=mock.DEFAULT,
                                 text_of=mock.Mock(side_effect=list(self.header)),
                                 row=mock.Mock(return_value={"frame": scenario.LEFT})):
            action(case)
        self.waits = [call.args[0] for call in clock.sleep.call_args_list]
        self.case = case
        return {call.args[0]: bool(call.args[1]) for call in case.check.call_args_list}

    def test_the_answer_comes_after_three_looks(self):
        checks = self.drive(scenario.late_answer(behind=False), sheets=[True])
        self.assertTrue(all(checks.values()), checks)
        self.assertEqual(len(checks), 3)
        self.assertEqual(self.waits[-3:], [1, 3, 6])
        self.case.press.assert_called_once_with(scenario.LEAVE)

    def test_a_tab_that_stays_empty_or_keeps_its_notice_fails(self):
        checks = self.drive(scenario.late_answer(behind=True), sheets=[True], loaded=False, notice=True)
        self.assertEqual([name for name, passed in checks.items() if not passed],
                         ["after a late answer the tab opens in its new window",
                          "nothing says any more that the tab could not be moved"])

    def test_without_a_question_the_case_says_whether_the_app_quits(self):
        for ends in (True, False):
            checks = self.drive(scenario.late_answer(behind=False), sheets=[None, None], ends=ends)
            self.assertEqual(checks, {"the page asks whether to leave": False, "Command-Q quits or asks": ends})
            self.assertEqual(self.case.browser.start_clean.called, not ends)

    def test_after_stay_the_tab_and_its_text_are_where_they_were(self):
        checks = self.drive(scenario.page_stays, sheets=[True, True], beside=[True, False])
        self.assertTrue(all(checks.values()), checks)
        self.assertEqual([call.args[0] for call in self.case.press.call_args_list], [scenario.STAY, scenario.LEAVE])

    def test_after_stay_the_mouse_goes_to_the_old_window(self):
        with mock.patch.object(scenario, "open_target", return_value=242):
            self.drive(scenario.page_stays, sheets=[True, True], beside=[True, False])
        self.assertEqual(self.case.browser.window_id, 242)
        self.case.browser.bring_window_forward.assert_called_once_with(242)

    def test_a_page_that_takes_no_key_after_stay_fails(self):
        for typed, loaded in ((scenario.TEXT, True), (scenario.TEXT, False)):
            self.typed = typed
            checks = self.drive(scenario.page_stays, sheets=[True, True], beside=[True, False], loaded=loaded)
            self.assertEqual([name for name, passed in checks.items() if not passed],
                             ["after Stay the page takes a key"])

    def test_a_tab_that_moved_after_stay_or_lost_its_text_fails(self):
        checks = self.drive(scenario.page_stays, sheets=[True, True], beside=[False], text="")
        self.assertFalse(checks["after Stay the tab is in its old window"])
        self.assertFalse(checks["after Stay the page has its text"])

    def test_a_deleted_space_asks_nobody_and_the_app_quits(self):
        self.header = ["Work, Profile: Work"] * 9
        checks = self.drive(scenario.deleted_space, sheets=[None])
        self.assertEqual([name for name, passed in checks.items() if not passed], ["its page ended"])
        checks = self.drive(scenario.deleted_space, sheets=[True], ends=False)
        self.assertFalse(checks["nobody is asked about the page of a deleted Space"])

    def test_another_profile_only_after_leave(self):
        self.header = ["Personal, Profile: Personal"] * 2 + ["Personal, Profile: Work"] * 2
        checks = self.drive(scenario.other_profile, sheets=[True, True])
        self.assertTrue(all(checks.values()), checks)
        self.assertEqual(len(checks), 5)
        checks = self.drive(scenario.other_profile, sheets=[None], ends=False)
        self.assertFalse(any(checks.values()))

    def test_the_control_page_has_no_leave_handler(self):
        pages = Path(__file__).parent / "pages"
        quiet = (pages / "quiet.html").read_text(encoding="utf-8")
        self.assertLess(quiet.index("name === 'pagehide'"), quiet.index("/report.js"))
        self.assertIn("addEventListener('pagehide'", (pages / "report.js").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
