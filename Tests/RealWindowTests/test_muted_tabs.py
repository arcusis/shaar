# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the test of muted tabs decides whether the app is heard. The app itself runs only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from browser import Browser, BrowserError
import evidence
from scenarios import muted_tabs
from scenarios.temporary_pages import RIGHT
import steps


HELPER = "Contents/Frameworks/Chromium Framework.framework/Helpers/Shaar Helper.app/Contents/MacOS/Shaar Helper"


LOW = {"x": 156, "y": 621, "width": 26, "height": 24}
HIGH = LOW | {"y": 601}


def holds(frame, x, y):
    return frame["x"] <= x < frame["x"] + frame["width"] and frame["y"] <= y < frame["y"] + frame["height"]


def tries(condition, *_):
    """Asks some times, without waiting."""
    return next((value for value in (condition() for _ in range(5)) if value), False)


class HeardTests(unittest.TestCase):
    def heard(self, *paths):
        app = Path("/Applications/Shaar.app")
        browser = mock.Mock(app=app)
        browser.desktop.sounding.return_value = [{"pid": 1, "path": str(path)} for path in paths]
        return Browser.is_heard(browser)

    def test_a_helper_inside_the_app_counts(self):
        self.assertTrue(self.heard("/usr/bin/afplay", f"/Applications/Shaar.app/{HELPER}"))

    def test_other_programs_do_not_count(self):
        self.assertFalse(self.heard())
        self.assertFalse(self.heard("/usr/bin/afplay", "", f"/Applications/Shaar.app.old/{HELPER}"))


class SilenceTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.browser = mock.Mock()
        self.case = steps.Case(self.browser, evidence.Evidence(Path(directory.name)), "case")
        self.results = {}
        for name, value in {"check": self.note, "look": lambda *_: None}.items():
            patch = mock.patch.object(self.case, name, side_effect=value)
            patch.start()
            self.addCleanup(patch.stop)
        limit = mock.patch.object(muted_tabs, "LISTEN_SECONDS", 0.5)
        limit.start()
        self.addCleanup(limit.stop)
        self.browser.element.return_value = None

    def note(self, name, passed, detail=""):
        self.results[name] = bool(passed)
        return bool(passed)

    def listen(self, heard, before=None, after=None):
        video = {"paused": False, "muted": False, "audioBytes": 10}
        states = [video | (before or {}), video | {"audioBytes": 20} | (after or {})]
        self.browser.is_heard.side_effect = heard
        with mock.patch.object(muted_tabs, "video", side_effect=states):
            muted_tabs.stays_silent(self.case, "tune")
        return self.results["control: the page plays, and has not muted itself"], self.results["the tab stays silent"]

    def test_a_page_that_plays_in_silence_passes(self):
        self.assertEqual(self.listen(lambda: False), (True, True))

    def test_a_short_sound_is_a_fault(self):
        answers = iter([False, True])
        self.assertEqual(self.listen(lambda: next(answers, False)), (True, False))

    def test_silence_proves_nothing_when_the_page_does_not_play(self):
        for after in ({"paused": True}, {"muted": True}, {"audioBytes": 10}):
            with self.subTest(after=after):
                self.assertEqual(self.listen(lambda: False, after=after), (False, True))

    def test_a_player_that_forgot_the_mute_is_reported_and_not_pressed(self):
        self.browser.element.return_value = {"label": "Mute", "frame": LOW}
        with mock.patch.object(muted_tabs, "click_tabs"):
            muted_tabs.unmute(self.case, "front")
        self.assertEqual(self.results, {"the player still says that the tab is muted": False})
        self.browser.desktop.click.assert_not_called()

    def player(self, works=True):
        """A player that grows when the pointer is on its button, so that the volume comes to the button's old place."""
        state = {"label": "Mute", "frame": LOW}

        def move(x, y):
            if holds(state["frame"], x, y):
                state["frame"] = HIGH

        def click(x, y):
            if works and holds(state["frame"], x, y):
                state["label"] = muted_tabs.OPPOSITE[state["label"]]

        self.browser.desktop.move.side_effect = move
        self.browser.desktop.click.side_effect = click
        self.browser.element.side_effect = lambda name: dict(state)
        for name, value in {"wait_until": tries, "time": mock.Mock()}.items():
            patch = mock.patch.object(muted_tabs, name, value)
            patch.start()
            self.addCleanup(patch.stop)
        return state

    def test_the_pointer_follows_the_button(self):
        state = self.player()
        muted_tabs.press_in_player(self.case, "Mute")
        self.assertEqual(state["label"], "Unmute")
        self.browser.desktop.click.assert_called_once_with(169, 613)
        self.assertEqual(self.results, {"control: Mute is pressed, and the player offers Unmute": True})

    def test_a_click_without_effect_is_not_a_muted_tab(self):
        self.player(works=False)
        with self.assertRaises(BrowserError):
            muted_tabs.press_in_player(self.case, "Mute")
        self.assertEqual(self.results, {"control: Mute is pressed, and the player offers Unmute": False})

    def test_the_wrong_button_is_never_pressed(self):
        self.browser.element.return_value = {"label": "Unmute", "frame": LOW}
        with self.assertRaises(BrowserError):
            muted_tabs.press_in_player(self.case, "Mute")
        self.browser.desktop.click.assert_not_called()


class WayTests(unittest.TestCase):
    """The ways of a person to Restart Page and to the video in the other window."""

    def test_the_button_restart_page_has_the_name_that_the_app_gives_it(self):
        source = (ROOT / "Sources/ArcusisBrowser/SiteControlsModel.swift").read_text(encoding="utf-8")
        self.assertIn(f'case .restartPage: ShellL10n.string("{muted_tabs.RESTART}")', source)

    def test_restart_page_is_brought_into_view_before_the_click(self):
        """The helper's own tests show that it scrolls and never clicks beside the panel."""
        case, steps_taken = mock.Mock(), mock.Mock()
        with mock.patch.multiple(muted_tabs, open_panel=steps_taken.open, click_entry=steps_taken.click):
            muted_tabs.press_restart_page(case)
        self.assertEqual(steps_taken.mock_calls, [mock.call.open(case), mock.call.click(case, muted_tabs.RESTART)])
        case.desktop.click.assert_not_called()

    def test_the_other_window_comes_into_view_before_the_click_on_its_video(self):
        case = mock.Mock()
        case.browser.window.return_value = {"frame": RIGHT}
        case.desktop.place_window.side_effect = lambda pid, frame, target: setattr(
            case.browser.window, "return_value", {"frame": target})
        with mock.patch.multiple(muted_tabs, wait_until=tries, time=mock.Mock()):
            muted_tabs.show_whole_window(case)
            case.desktop.place_window.assert_called_once_with(case.browser.pid, RIGHT, muted_tabs.LEFT)
            case.browser.window.return_value = {"frame": RIGHT}
            case.desktop.place_window.side_effect = None
            with self.assertRaises(BrowserError):
                muted_tabs.show_whole_window(case)


if __name__ == "__main__":
    unittest.main()
