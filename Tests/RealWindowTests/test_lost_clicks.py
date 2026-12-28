# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the tests do when macOS loses a part of a click that they made."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from desktop import ClickNotCounted, Desktop
import evidence
from fake_desktop import fake_desktop
import run as runner
from scenarios import setup_clicks
import steps


def counted(down, up):
    return {"down": down, "up": up, "posted": {"down": [1.0], "up": [1.06]}}


CLICK, RELEASE = ("click", 3, 4, 1), ("release",)


class LostClickTests(unittest.TestCase):
    def setUp(self):
        self.desktop = Desktop.__new__(Desktop)
        self.desktop.lost_clicks, self.calls = [], []

    def click(self, *answers, count=1):
        """One click. macOS answers each request of the test tool with the next of these counts."""
        waiting = iter(answers)

        def call(*arguments):
            self.calls.append(arguments)
            return next(waiting)

        with mock.patch.object(self.desktop, "call", call):
            return self.desktop.click(3, 4, count)

    def lost(self):
        return [item["lost"] for item in self.desktop.lost_clicks]

    def test_a_click_that_macos_counted_is_never_repeated(self):
        """The app can still ignore it, and that must stay a failure."""
        self.assertEqual(self.click(counted(1, 1))["lost at first"], [])
        self.assertEqual((self.calls, self.lost()), ([CLICK], []))

    def test_a_click_that_macos_did_not_count_at_all_is_made_once_more(self):
        self.assertEqual(self.click(counted(0, 0), counted(1, 1))["lost at first"], ["the whole click"])
        self.assertEqual(self.calls, [CLICK, CLICK])

    def test_only_the_release_is_repeated_when_macos_counted_the_press(self):
        result = self.click(counted(1, 0), counted(0, 1))
        self.assertEqual((result["down"], result["up"], result["lost at first"]), (1, 1, ["the release"]))
        self.assertEqual(self.calls, [CLICK, RELEASE])
        self.assertEqual(self.desktop.lost_clicks, [
            {"lost": "the release", **counted(1, 0), "repeated": counted(0, 1)}])

    def test_nothing_is_repeated_a_second_time(self):
        for answers in ([counted(0, 0)] * 2, [counted(1, 0), counted(0, 0)],
                        [counted(0, 0), counted(1, 0), counted(0, 0)]):
            with self.subTest(answers=len(answers)):
                self.calls.clear()
                with self.assertRaises(ClickNotCounted):
                    self.click(*answers)
                self.assertEqual(len(self.calls), len(answers))

    def test_half_of_a_double_click_is_not_made_a_whole_one(self):
        with self.assertRaises(ClickNotCounted):
            self.click(counted(1, 1), count=2)
        self.assertEqual(len(self.calls), 1)

    def drag(self, counts, *answers):
        """One drag. The helper prints these counts, and macOS answers the repeated release with the next ones."""
        started, self.desktop.helper = subprocess.Popen, "helper"
        with (mock.patch("desktop.subprocess.Popen", lambda command, **options: started(
                [sys.executable, "-c", f"print({json.dumps(json.dumps(counts))})"], **options)),
              mock.patch.object(self.desktop, "call", mock.Mock(side_effect=answers)) as call):
            try:
                return self.desktop.drag((1, 2), (3, 4))
            finally:
                self.calls = [made.args for made in call.call_args_list]

    def test_a_drag_whose_release_got_lost_lets_go_once_more(self):
        """macOS believes that the button is held, so the thing would hang on the pointer until the next release."""
        self.assertEqual(self.drag(counted(1, 1))["lost at first"], [])
        self.assertEqual((self.calls, self.lost()), ([], []))
        result = self.drag(counted(1, 0), counted(0, 1))
        self.assertEqual((result["up"], result["lost at first"], self.calls), (1, ["the release"], [RELEASE]))

    def test_a_drag_that_macos_did_not_count_is_not_judged(self):
        for answers in ([counted(0, 0)], [counted(0, 1)], [counted(1, 0), counted(0, 0)]):
            with self.subTest(answers=answers), self.assertRaises(ClickNotCounted):
                self.drag(*answers)

    def test_the_first_click_on_the_setup_is_judged_as_it_came(self):
        answers = {"click-counts": {}, "click": counted(0, 0), "button": {"down": False}}
        with mock.patch.object(self.desktop, "call", lambda name, *_: self.calls.append(name) or answers[name]):
            self.desktop.counted_click("Skip Setup", 1, 2)
        self.assertEqual((self.calls.count("click"), self.lost()), (1, []))

    def test_the_other_app_leaves_skip_setup_uncovered_on_a_small_screen(self):
        case = mock.Mock()
        case.browser.element.return_value = None
        with mock.patch.object(setup_clicks, "open_setup"), \
                mock.patch.object(setup_clicks, "another_app_active") as active:
            setup_clicks.skip_while_inactive(case)
        active.assert_called_once_with(case, "corner")  # Right of Skip Setup at (209, 593) on a 1024-point screen.
        case.browser.click_control.assert_called_once_with("Skip Setup")


class ReportTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.evidence = evidence.Evidence(self.directory)

    def report(self, *lost):
        items = [{"lost": part} for part in lost]
        text = evidence.write_report(self.directory, {"name": "candidate"}, [], items)
        self.assertEqual((self.directory / "results.md").read_text(encoding="utf-8"), text)
        self.assertEqual(json.loads((self.directory / "results.json").read_text())["lost_clicks"], items)
        return text

    def test_the_report_says_what_was_lost_and_how_often(self):
        self.assertNotIn("did not count", self.report())
        self.assertIn("macOS did not count 1 click of the test tool at first (the release: 1).",
                      self.report("the release"))
        self.assertNotIn("too many", self.report("the release", "the whole click"))

    def test_more_than_two_lost_clicks_are_said_clearly(self):
        self.assertIn("**macOS did not count 3 clicks of the test tool at first (the release: 1, the whole click: 2). "
                      "That is too many: this Mac loses input.**",
                      self.report("the release", "the whole click", "the whole click"))

    def status(self):
        return [(item.name, item.status) for item in self.evidence.checks]

    def test_a_case_that_macos_stopped_is_no_failure_of_the_app(self):
        for error, expected in ((ClickNotCounted("lost"), evidence.NOT_TESTED), (steps.DesktopError("no"), evidence.FAIL)):
            self.evidence.checks.clear()
            with self.subTest(expected), mock.patch.object(steps.Case, "look"):
                app = mock.Mock(desktop=fake_desktop())
                steps.run_cases(app, self.evidence, {"one": mock.Mock(side_effect=error)}, Quiet)
                self.assertEqual(self.status(), [("the case runs to its end", expected)])
                self.evidence.checks.clear()
                runner.report_stop("one", self.evidence, error)
                self.assertEqual(self.status(), [("the scenario runs to its end", expected)])


class Quiet(steps.Case):
    """A case without the steps around it."""

    def begin(self):
        """Nothing."""

    def recover(self):
        """Nothing."""


if __name__ == "__main__":
    unittest.main()
