# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A round is red for a wrong end of the app, for a report of macOS and for a window that stays away."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
import app_ends
from browser import BrowserError
import rounds


APP, PID = "com.arcusis.browser", 4711


def line(kind=0, code=0, app=APP, pid=PID, service="app<application"):
    return (f"2026-12-24 15:00:00.123 Df runningboardd[402:1a2b] [com.apple.runningboard:process] "
            f"[{service}.{app}.123.456(501)>:{pid}] termination reported by launchd ({kind}, {code}, {code})")


class EndTests(unittest.TestCase):
    def test_a_normal_end_is_told_from_a_signal_and_from_force(self):
        for text, ends, normal in ((line(), ["0, 0"], True), (line(2, 5), ["2, 5"], False),
                                   (line(2, 9), ["2, 9"], False),
                                   (line(1, 1), ["1, 1"], False), (f"{line()}\n{line()}", ["0, 0"], True),
                                   (f"{line()}\n{line(2, 6)}", ["0, 0", "2, 6"], False)):
            with self.subTest(text=text):
                self.assertEqual(app_ends.ends_in(text, APP, PID), ends)
                self.assertEqual(app_ends.ended_normally(ends), normal)

    def test_other_programs_and_silence_say_nothing(self):
        for text in (line(pid=12), line(app="com.arcusis.other"), line(service="xpcservice<com.apple.x"), ""):
            with self.subTest(text=text):
                self.assertEqual(app_ends.ends_in(text, APP, PID), [])
        self.assertFalse(app_ends.ended_normally([]))


class FakeBrowser:
    """An app that opens a window for its keys, unless `stays_away`, and ends at Command-Q."""

    def __init__(self, folder):
        self.app, self.info = folder / "Shaar.app", {"CFBundleExecutable": "ArcusisBrowser", "CFBundleIdentifier": APP}
        self.pid, self.site, self.window_id, self.stays_away, self.ids = PID, mock.Mock(), None, False, [1]
        self.desktop = mock.Mock()
        self.desktop.session.return_value = {"frontmostPID": PID}
        self.desktop.tree.return_value = {}
        self.desktop.key.side_effect = self.key

    def key(self, name, modifiers=""):
        if name == "q":
            self.ids = []
        elif name == "n" and not self.stays_away:
            self.ids = [*self.ids, max(self.ids) + 1]
        elif name == "w":
            self.ids = self.ids[:-1]

    def running(self):
        return PID if self.ids else 0

    def launch(self):
        self.ids = [1]

    def windows(self):
        return [{"id": number, "frame": {"width": 900, "height": 700}} for number in self.ids]

    ordinary_windows = large_windows = windows

    def bring_to_front(self):
        pass


class RoundTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.browser, self.reports = FakeBrowser(Path(directory.name)), set()
        self.case = mock.Mock(browser=self.browser, desktop=self.browser.desktop)
        self.end, self.saved = ["0, 0"], list(rounds.ORDINARY)
        for patch in (mock.patch.object(rounds, "ends_of", lambda *_: self.end),
                      mock.patch.object(rounds, "reports_about", lambda _: set(self.reports)),
                      mock.patch.object(rounds, "saved_pages", lambda _: self.saved),
                      mock.patch.object(rounds, "wait_until", lambda ready, *_: ready()),
                      mock.patch.object(rounds.time, "sleep")):
            patch.start()
            self.addCleanup(patch.stop)

    def problems(self, steps=rounds.Round.command_q, keeps_pages=True):
        return rounds.one_round(self.case, 3, steps, keeps_pages).problems

    def test_a_good_round_has_no_problem(self):
        self.assertEqual(self.problems(), [])

    def test_a_wrong_end_is_a_problem(self):
        for self.end in (["2, 5"], ["0, 0", "2, 6"], []):
            with self.subTest(end=self.end):
                self.browser.launch()
                self.assertEqual(self.problems(), ["the app did not end normally"])

    def test_a_report_of_macos_is_a_problem(self):
        def steps(this):
            self.reports.add(Path("ArcusisBrowser-2026.ips"))
            this.command_q()
        self.assertEqual(self.problems(steps), ["macOS wrote a report"])

    def test_a_window_that_stays_away_is_a_problem_and_the_app_still_quits(self):
        self.browser.stays_away = True
        self.assertEqual(self.problems(rounds.Round.private_window), ["No new window came"])
        self.assertFalse(self.browser.running())

    def test_pages_that_are_not_saved_are_a_problem_only_when_they_should_be(self):
        self.saved = [rounds.ORDINARY[0]]
        self.assertEqual(self.problems(), ["the ordinary pages are not saved"])
        self.browser.launch()
        self.assertEqual(self.problems(keeps_pages=False), [])

    def test_an_app_that_does_not_quit_is_a_problem(self):
        self.browser.stop = mock.Mock(side_effect=lambda: self.browser.key("q"))
        with mock.patch.object(rounds, "QUIT_SECONDS", 0):
            self.assertEqual(self.problems(lambda _: None), ["the app did not quit"])
        self.browser.stop.assert_called_once()

    def test_no_key_goes_to_another_program(self):
        self.browser.desktop.session.return_value = {"frontmostPID": 1}
        with self.assertRaisesRegex(BrowserError, "Another program is in front"):
            rounds.Round(self.case, 1).command_q()
        self.browser.desktop.key.assert_not_called()

    def test_questions_are_answered_with_their_own_button(self):
        for question, button in ((rounds.LEAVE, "Leave"), (rounds.DOWNLOAD, "Close window"), (rounds.DOWNLOAD, "Quit")):
            texts = (question, "Cancel", button)
            frames = {text: {"x": 10 * place, "y": 0, "width": 2, "height": 2} for place, text in enumerate(texts)}
            self.browser.desktop.tree.return_value = {
                "children": [{"title": text, "frame": frame} for text, frame in frames.items()]}
            for yes, pressed in ((True, button), (False, "Cancel")):
                with self.subTest(question=question, pressed=pressed):
                    self.assertEqual(rounds.Round(self.case, 1).answer(yes), question)
                    self.browser.desktop.click.assert_called_with(frames[pressed]["x"] + 1, 1)


if __name__ == "__main__":
    unittest.main()
