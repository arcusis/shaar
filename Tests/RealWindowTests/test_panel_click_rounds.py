# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the tests say about a click that closes the command panel. The app itself runs only in CI."""

import json
from pathlib import Path
import sys
import tempfile
import threading
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from desktop import ClickNotCounted
import evidence
from fake_desktop import fake_desktop
from scenarios import command_panel_clicks as clicks
from scenarios import panel_click_rounds
import site_server
import steps


PRESS = ("pointerdown", "mousedown", "pointerup", "mouseup", "click")


class Clock:
    """Time that passes only when somebody reads it or waits, so that a slow Mac changes nothing."""

    def __init__(self):
        self.now, self.planned = 1000.0, []

    def monotonic(self):
        self.now += 0.000001
        return self.now

    time = monotonic

    def later(self, seconds, action):
        self.planned.append((self.now + seconds, action))

    def sleep(self, seconds):
        end = self.now + seconds
        while self.planned and self.planned[0][0] <= end:
            self.now, action = self.planned.pop(0)
            action()
        self.now = max(self.now, end)


class Page:
    """The controls page. It counts events the way report.js does, and can lose the report of one."""

    def __init__(self, site, clock):
        self.site, self.clock, self.counted = site, clock, {}

    def report(self, event):
        self.site.receive({"page": clicks.PAGE, "event": event, "data": {"target": "press"},
                           "at": self.clock.time(), "state": {"counted": dict(self.counted)}})

    def get(self, *events, lost=()):
        for event in events:
            self.counted[event] = self.counted.get(event, 0) + 1
            if event not in lost:
                self.report(event)


class ClickTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.clock = Clock()
        for module in (clicks, site_server):
            self.enterContext(mock.patch.object(module, "time", self.clock))
        self.site = site_server.Site.__new__(site_server.Site)
        self.site.reports, self.site.changed = [], threading.Condition()
        self.site.changed.wait = self.clock.sleep
        self.page, self.panel_open = Page(self.site, self.clock), False
        self.page.report("load")
        self.desktop = fake_desktop()
        self.desktop.button_down.return_value = False
        app = mock.Mock(desktop=self.desktop, site=self.site)
        app.keyboard_state.return_value = {"active": True}
        self.case = steps.Case(app, evidence.Evidence(Path(directory.name)), "one click")
        self.enterContext(mock.patch.object(clicks, "panel_is_open", lambda _: self.panel_open))
        self.enterContext(mock.patch.object(self.case, "look"))

    def mac(self, action, lost=()):
        """The click of the desktop: what it does to the page, and what macOS did not count at first."""
        def click(*_):
            now = self.clock.time()
            action()
            return {"down": 1, "up": 1, "posted": {"down": [now], "up": [now + 0.06]}, "lost at first": list(lost)}
        return click

    def click(self, action, lost=()):
        self.desktop.click.side_effect = self.mac(action, lost)
        return clicks.watched_click(self.case, (1, 2), "pressed", "round-1")

    def test_a_click_that_works_is_not_looked_at_any_further(self):
        result = self.click(lambda: self.page.get("blur", "focus", *PRESS, "pressed"))
        self.assertEqual((result["worked"], result["arrived"], "what happened" in result), (True, 1, False))
        self.assertEqual((result["page counted"]["blur"], result["page counted"]["click"]), (1, 1))
        self.case.look.assert_not_called()

    def test_a_late_report_is_told_and_still_fails(self):
        late = clicks.REPORT_LIMIT + 1
        result = self.click(lambda: self.clock.later(late, lambda: self.page.get(*PRESS, "pressed")))
        self.assertEqual((result["worked"], result["arrived"], result["arrived later"]), (False, 0, 1))
        self.assertEqual(result["what happened"], "the report was late")
        self.assertEqual((result["reports"][0]["in the page"], result["reports"][0]["arrived"]), (late, late))

    def test_each_way_to_fail_has_its_own_words(self):
        def nothing():
            pass

        cases = {
            "the page got nothing of the click": nothing,
            "the page got the press only": lambda: self.page.get(*PRESS[:2]),
            "the page got the release only": lambda: self.page.get(*PRESS[2:4]),
            "the page got press and release, but no click": lambda: self.page.get(*PRESS[:4]),
            "the page reported it more than once": lambda: self.page.get(*PRESS, "pressed", "pressed"),
        }
        for expected, action in cases.items():
            with self.subTest(expected):
                result = self.click(action)
                self.assertEqual((result["worked"], result["what happened"]), (False, expected))

    def test_a_report_that_gets_lost_is_found_by_the_counts(self):
        def press():
            self.page.get(*PRESS, lost=PRESS)
            self.page.report("state")

        result = self.click(press)
        self.assertEqual(result["what happened"], "the page counted a click, but the button reported none")
        self.assertEqual(result["page counted"], {"pointerdown": 1, "mousedown": 1, "pointerup": 1, "mouseup": 1,
                                                  "click": 1})

    def test_only_what_the_page_counted_since_the_click_is_named(self):
        self.page.get(*PRESS)
        self.clock.sleep(0.01)
        self.assertEqual(self.click(lambda: self.page.report("state"))["page counted"], {})

    def test_an_old_report_that_arrives_last_hides_nothing(self):
        def press():
            old = dict(self.page.counted)
            self.page.get(*PRESS[:4])
            self.page.counted = old
            self.page.report("state")

        self.assertEqual(self.click(press)["what happened"], "the page got press and release, but no click")

    def test_a_panel_that_stays_open_fails_although_the_button_was_pressed(self):
        self.panel_open = True
        with mock.patch.object(clicks, "wait_until", lambda condition, _: condition()):
            result = self.click(lambda: self.page.get(*PRESS, "pressed"))
        self.assertEqual((result["worked"], result["what happened"]), (False, "the panel stayed open"))

    def test_a_click_that_macos_did_not_take_is_neither_a_pass_nor_a_failure(self):
        self.desktop.click.side_effect = ClickNotCounted("macOS did not count a click")
        result = clicks.watched_click(self.case, (1, 2), "pressed", "round-1")
        self.assertEqual(result, {"worked": False, "not tested": "macOS did not count a click"})
        self.case.look.assert_called_once()

        works, fails = {"worked": True}, {"worked": False}
        for rounds, expected in (([works, result], "not tested"), ([result], "not tested"),
                                 ([works, result, fails], "fail"), ([works], "pass")):
            with self.subTest(expected, rounds=len(rounds)):
                clicks.judge(self.case, "one click", rounds, "")
                self.assertEqual(self.case.evidence.checks[-1].status, expected)

    def test_a_click_says_when_it_was_posted_and_what_was_repeated(self):
        result = self.click(lambda: self.page.get(*PRESS, "pressed"), lost=("the release",))
        self.assertEqual((result["worked"], result["lost at first"]), (True, ["the release"]))
        press, release = result["posted"]["down"][0], result["posted"]["up"][0]
        self.assertAlmostEqual(release - press, 0.06, places=1)
        self.assertLess(press, 1)

    def test_the_longest_silence_of_the_page_is_measured(self):
        now = self.clock.monotonic()
        reports = [{"received": now - 9}, {"received": now - 8}, {"received": now - 3}, {"received": now}]
        self.assertAlmostEqual(clicks.longest_silence(now - 10, reports), 5, places=1)

    def rounds(self, lost=()):
        """The check after a run in which these rounds failed, and the file with all of them."""
        def click(number):
            return ({"worked": False, "seconds": None, "what happened": "the report was late"} if number in lost
                    else {"worked": True, "seconds": number / 100})

        with mock.patch.object(clicks, "close_panel") as close:
            clicks.check_rounds(self.case, "one click", "rounds", click)
        self.assertEqual(close.call_count, len(lost))
        saved = json.loads(self.case.path("rounds.json").read_text(encoding="utf-8"))
        self.assertEqual([item["round"] for item in saved], list(range(1, clicks.ROUNDS + 1)))
        check = self.case.evidence.checks[-1]
        return check.status, json.loads(check.detail)

    def test_one_lost_click_fails_and_the_other_rounds_still_run(self):
        self.assertEqual(self.rounds()[0], "pass")
        status, detail = self.rounds(lost=(11,))
        self.assertEqual((status, detail), ("fail", {
            "failed rounds": [11], "not tested": {}, "lost by macOS at first": {},
            "what happened": {"the report was late": 1}, "slowest report in seconds": 0.5}))

    def test_the_rounds_before_a_stop_are_kept(self):
        def click(number):
            if number == 3:
                raise clicks.BrowserError("The command panel did not open")
            return {"worked": True, "seconds": 0.1}

        with self.assertRaises(clicks.BrowserError):
            clicks.check_rounds(self.case, "one click", "rounds", click)
        self.assertEqual(len(json.loads(self.case.path("rounds.json").read_text(encoding="utf-8"))), 2)

    def test_the_measurement_clicks_five_hundred_times_with_and_without_the_panel(self):
        with mock.patch.object(panel_click_rounds, "run_cases") as run:
            panel_click_rounds.run(mock.Mock(), mock.Mock())
        self.assertEqual(len(run.call_args.args[2]) * clicks.ROUNDS, 500)

        self.case.browser.box.return_value = {"x": 0, "y": 0, "width": 2, "height": 2}
        self.desktop.click.side_effect = self.mac(lambda: self.page.get(*PRESS, "pressed"))
        with mock.patch.multiple(clicks, open_panel=mock.DEFAULT) as opened, \
                mock.patch.object(panel_click_rounds, "open_page"):
            panel_click_rounds.count_clicks(self.case)
        self.assertEqual(self.desktop.click.call_count, 2 * clicks.ROUNDS)
        self.assertEqual([call.args[1] for call in opened["open_panel"].call_args_list],
                         ["l", "t"] * (clicks.ROUNDS // 2))
        self.assertEqual([item.status for item in self.case.evidence.checks], ["pass", "pass"])
