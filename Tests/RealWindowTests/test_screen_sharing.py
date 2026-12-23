# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the whole screen is chosen, in the sheet of older builds and in the picker of macOS. The app runs only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from browser import BrowserError
import evidence
from scenarios import screen_sharing as scenario, upgrade_retention
from scenarios.dialogs import PromptCase


PICKER = {"alpha": 1, "title": "SharedContentPicker 1", "id": 3}


class WholeScreenTests(unittest.TestCase):
    def share(self, *entries, picker=PICKER, colour=scenario.SCREEN_BUTTON_COLOUR, stream=True, keyboard=True):
        """The checks of one try, what was pressed in the sheet and where the picker of macOS was clicked."""
        with tempfile.TemporaryDirectory() as directory:
            case = PromptCase(mock.Mock(), evidence.Evidence(Path(directory)), "case")
            case.desktop.visible_area.return_value = {"x": 0, "y": 31, "width": 1024, "height": 677}
            case.desktop.windows.return_value = [picker] if picker else []
            case.desktop.pixels.return_value = [list(colour)]
            case.browser.has_keyboard.return_value = keyboard
            case.browser.keyboard_state.return_value = {}
            case.site.wait.return_value = {"data": {"state": "live"}} if stream else None
            self.pressed = []
            sheet = {"children": [{"title": entry} for entry in entries]}
            with mock.patch.multiple(scenario, open_picker=mock.Mock(return_value=sheet),
                                     allow_system_prompt=mock.Mock(return_value=None),
                                     wait_until=lambda condition, *_: condition()), \
                    mock.patch.multiple(case, press=lambda title: self.pressed.append(title) or 1.0, gone=lambda: True,
                                        look=mock.DEFAULT, shoot=mock.DEFAULT), \
                    mock.patch.object(scenario.time, "sleep"), mock.patch("builtins.print"):
                try:
                    self.started = scenario.share_whole_screen(case, "first time")
                finally:
                    self.clicks = [call.args for call in case.desktop.click.call_args_list]
            return {check.name: check.status for check in case.evidence.checks}

    def test_a_newer_build_shares_the_screen_through_the_picker_of_macos(self):
        checks = self.share("Window\u2026", "Entire Screen\u2026", "Tab: Sharing", "Cancel")
        self.assertEqual((self.pressed, self.clicks), (["Entire Screen\u2026"], [(947, 30)]))
        self.assertEqual(checks["first time: the page receives a stream"], evidence.PASS)
        self.assertEqual(set(checks.values()), {evidence.PASS})
        self.assertEqual(self.started, 1.0)

    def test_an_older_build_lists_its_screens(self):
        checks = self.share("Screen: Main Display", "Tab: Sharing", "Cancel")
        self.assertEqual((self.pressed, self.clicks), (["Screen: Main Display"], []))
        self.assertEqual(checks, {"first time: the page receives a stream": evidence.PASS})

    def after_an_update(self, *entries):
        """What the upgrade test gets from a sheet with these entries, and what it pressed."""
        pressed, frame = [], {"x": 0, "y": 0, "width": 9, "height": 9}
        with tempfile.TemporaryDirectory() as directory:
            case = PromptCase(mock.Mock(), evidence.Evidence(Path(directory)), "case")
            case.desktop.visible_area.return_value = {"x": 0, "y": 31, "width": 1024, "height": 677}
            case.desktop.windows.return_value = [PICKER]
            case.desktop.pixels.return_value = [list(scenario.SCREEN_BUTTON_COLOUR)]
            case.browser.keyboard_state.return_value = {}
            case.site.wait.return_value = {"data": {"state": "live"}}
            sheet = {"children": [{"title": entry, "frame": frame} for entry in entries]}
            with mock.patch.multiple(upgrade_retention, tab_count=lambda _: 1,
                                     allow_system_prompt=lambda *_, **__: None), \
                    mock.patch.object(scenario, "wait_until", lambda condition, *_: condition()), \
                    mock.patch.multiple(case, press=lambda title: pressed.append(title) or 1.0, gone=lambda: True,
                                        open=mock.DEFAULT, click_page=mock.DEFAULT, look=mock.DEFAULT,
                                        shoot=mock.DEFAULT, expect_sheet=mock.Mock(return_value=sheet)), \
                    mock.patch.object(scenario.time, "sleep"), mock.patch("builtins.print"):
                return upgrade_retention.share_screen(case, "candidate"), pressed, case.desktop.click.call_count

    def test_the_upgrade_test_shares_in_the_way_of_each_build(self):
        live = (None, {"state": "live"})
        self.assertEqual(self.after_an_update("Screen: Main Display", "Cancel"), (live, ["Screen: Main Display"], 0))
        self.assertEqual(self.after_an_update("Entire Screen\u2026", "Cancel"), (live, ["Entire Screen\u2026"], 1))
        self.assertEqual(self.after_an_update("Tab: Sharing", "Cancel"), (None, ["Cancel"], 0))

    def test_no_stream_and_no_keyboard_are_failures(self):
        checks = self.share("Entire Screen\u2026", stream=False, keyboard=False)
        self.assertEqual([name for name, status in checks.items() if status == evidence.FAIL],
                         ["first time: the window has the keyboard again", "first time: the page receives a stream"])

    def test_a_picker_that_does_not_open_or_has_no_button_stops_the_case(self):
        for broken in ({"picker": None}, {"colour": (0, 0, 0)}):
            with self.subTest(broken=broken), self.assertRaises(BrowserError):
                self.share("Entire Screen\u2026", **broken)
            self.assertEqual(self.clicks, [])

    def test_a_sheet_without_any_screen_is_not_tested(self):
        self.assertEqual(self.share("Tab: Sharing", "Cancel"), {"sharing the screen": evidence.NOT_TESTED})
        self.assertIsNone(self.started)


if __name__ == "__main__":
    unittest.main()
