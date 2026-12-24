# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Leaving a video while it starts again (#4135), and what is kept of every departure."""

import contextlib
import json
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import BrowserError
from desktop import Desktop, DesktopError
import evidence
from fake_desktop import fake_desktop
from scenarios import departures, loop_restart

NOW = 1000.0


def report(at, event="state", position=5.0, active=False):
    """What the page sent at this time. Its clip is ten seconds long."""
    return {"at": NOW + at, "event": event, "data": {}, "state": {
        "boxes": {"clip": {}}, "userActive": active, "video": {"time": position, "duration": 10.0}}}


class LoopRestartTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.evidence = evidence.Evidence(Path(directory.name))
        self.desktop = fake_desktop(mock.MagicMock)
        self.browser = mock.Mock(desktop=self.desktop)
        self.departure = loop_restart.LoopDeparture(self.browser, self.evidence, "x", loop_restart.SHORT_CLIP, False)
        self.clock = 0.0
        self.slept = []

    @contextlib.contextmanager
    def fake_time(self):
        def sleep(seconds):
            self.slept.append(round(seconds, 3))
            self.clock += seconds

        with (mock.patch.object(time, "time", lambda: NOW + self.clock),
              mock.patch.object(time, "monotonic", lambda: self.clock), mock.patch.object(time, "sleep", sleep)):
            yield

    def wait(self, *reports):
        """Waits with one report of the page for each quarter of a second."""
        pending = iter(reports)

        def next_report(*_, **__):
            self.clock += 0.25
            return next(pending, None)

        self.browser.site.wait.side_effect = next_report
        with self.fake_time():
            self.departure.wait_until_before_the_end(0.2)

    def test_the_rounds_spread_the_new_start_over_the_whole_time(self):
        planned = [loop_restart.planned(number) for number in range(1, loop_restart.ROUNDS + 1)]
        self.assertAlmostEqual(planned[0], 0.130)
        self.assertAlmostEqual(planned[-1], 0.395)
        self.assertEqual(planned, sorted(set(planned)))

    def test_it_leaves_shortly_before_the_clip_ends(self):
        self.wait(report(0.25, position=5), report(0.5, position=9.0))
        self.assertEqual(self.slept, [0.8])

    def test_it_waits_for_the_next_end_when_this_one_is_too_near(self):
        self.wait(report(0.25, position=9.6), report(0.5, position=0.1), report(0.75, position=8.8))
        self.assertEqual(self.slept, [1.0])

    def test_it_does_not_leave_while_the_last_click_still_counts(self):
        self.wait(report(0.25, position=9.0, active=True), report(0.5, position=9.25))
        self.assertEqual(self.slept, [0.55])

    def test_a_video_that_stands_still_stops_the_case(self):
        with self.assertRaises(BrowserError):
            self.wait(*[report(0.25, position=2)] * 10)

    def kept(self, departure, *reports):
        """What one departure keeps when the page sent these reports."""
        departure.log = departure.view.path("round 1-macos.jsonl")
        departure.log.parent.mkdir(parents=True, exist_ok=True)
        departure.log.write_text("", encoding="utf-8")
        self.browser.site.events.side_effect = lambda *_, since=None: [] if since is not None else list(reports)
        with self.fake_time():
            departure.record("round 1", 0.0)
        return json.loads(departure.view.path("round 1-page.json").read_text(encoding="utf-8"))

    def test_every_departure_keeps_what_the_page_reported(self):
        plain = departures.Departure(self.browser, self.evidence, "y", departures.VIDEO, False)
        saved = self.kept(plain, report(-1.5), report(-0.2), report(0.1, "mousemove"), report(0.256, "seeking"))
        self.assertEqual([(item["ms"], item["event"]) for item in saved], [(-200, "state"), (256, "seeking")])
        self.assertEqual(saved[0]["state"], {"userActive": False, "video": {"time": 5.0, "duration": 10.0}})
        self.assertEqual(self.evidence.checks, [])

    def restart(self, *reports):
        self.kept(self.departure, *reports)
        check = self.evidence.checks[-1]
        self.assertEqual(check.name, f"{loop_restart.RESTARTS} (round 1)")
        return check.status, json.loads(check.detail)

    def test_a_round_says_when_the_clip_started_again(self):
        status, times = self.restart(report(-0.4, "seeking"), report(0.21, "user activation"), report(0.2, "seeking"),
                                     report(0.26, "seeked"), report(10.3, "seeking"))
        self.assertEqual(status, evidence.PASS)
        self.assertEqual(times, {"clip starts again": 200, "clip has data again": 260, "video floats": None,
                                 "page became active": 210})

    def test_a_round_that_missed_the_moment_counts_as_not_tested(self):
        for reports in ((), (report(-0.1, "seeking"),), (report(0.049, "seeking"),), (report(0.401, "seeking"),)):
            self.assertEqual(self.restart(*reports)[0], evidence.NOT_TESTED, reports)

    def leave(self, *events, front=7, video=False, rounds=1):
        """Leaves in so many rounds. macOS names the app in front and what became active, in seconds after the way out."""
        self.browser.pid = 7
        self.desktop.session.side_effect = lambda: {"frontmostPID": front}
        self.browser.site.events.side_effect = lambda *_, **__: []
        self.departure.log = self.departure.view.path("macos.jsonl")
        self.departure.log.parent.mkdir(parents=True, exist_ok=True)
        self.departure.log.write_text("".join(
            json.dumps({"event": "NSWorkspaceDidActivateApplicationNotification", "app": app, "time": NOW + at}) + "\n"
            for app, at in events), encoding="utf-8")
        away = mock.Mock()
        with (self.fake_time(), mock.patch.object(self.departure, "opened", return_value=video),
              mock.patch.object(self.departure, "wait_for_the_moment"),
              mock.patch.object(departures.Departure, "check_away", away),
              mock.patch.object(self.departure, "check_above_dock", side_effect=BrowserError("The round went on")),
              mock.patch.object(self.departure.view, "shoot")):
            for number in range(1, rounds + 1):
                self.departure.leave_and_return(number, lambda _: contextlib.nullcontext(mock.MagicMock()))
        return away

    def test_a_round_that_never_left_is_not_tested_and_says_why(self):
        away = self.leave(("desktop", -5))
        away.assert_not_called()
        self.assertEqual([(item.name, item.status, item.detail) for item in self.evidence.checks],
                         [(f"{loop_restart.RESTARTS} (round 1)", evidence.NOT_TESTED, loop_restart.NOT_LEFT)])

    def test_a_second_round_that_never_left_stops_the_case(self):
        with self.assertRaisesRegex(BrowserError, "in 2 rounds"):
            self.leave(rounds=2)
        self.assertEqual([item.status for item in self.evidence.checks], [evidence.NOT_TESTED] * 2)

    def test_a_missing_video_still_fails_when_the_user_left(self):
        for name, how in (("another app is in front", {"front": 8}), ("the video is there", {"video": True}),
                          ("the app came back by itself", {"events": (("desktop", 0.1), ("Shaar", 0.4))})):
            with self.subTest(name), self.assertRaisesRegex(BrowserError, "The round went on"):
                self.leave(*how.pop("events", ()), **how)
        self.assertNotIn(loop_restart.NOT_LEFT, [item.detail for item in self.evidence.checks])

    def test_both_ways_out_get_twenty_rounds(self):
        order = []
        click = mock.Mock(side_effect=lambda: order.append("click"))
        self.desktop.prepared_click.return_value.__enter__.return_value = click
        self.desktop.other_app.side_effect = lambda place: (order.append(place), mock.MagicMock())[1]

        def leave_only(departure, number, leave):
            with leave(self.browser):
                order.append(number)

        with (mock.patch.object(loop_restart.LoopDeparture, "wait_until_before_the_end",
                                lambda _, seconds: order.append("wait")),
              mock.patch.object(departures.Departure, "leave_and_return", leave_only),
              mock.patch.object(departures.FullscreenCase, "start_video")):
            loop_restart.run(self.browser, self.evidence)
        rounds = range(1, 21)
        self.assertEqual(order, [step for number in rounds for step in ("corner", "wait", "click", number)]
                         + [step for number in rounds for step in ("wait", "space", number)])

    def test_the_record_of_the_last_release_names_checks_that_exist(self):
        builds = json.loads((ROOT / "Tests/RealWindowTests/builds.json").read_text(encoding="utf-8"))
        listed = {key for key, issue in builds["baseline"]["intermittent_failures"].items()
                  if issue == "#4135" and "as the clip starts again" in key}
        with mock.patch.object(loop_restart, "run_cases") as cases:
            loop_restart.run(self.browser, self.evidence)
        checks = ("leaving opens picture-in-picture", departures.STAYS_OPEN, departures.DRAWN)
        self.assertEqual(len(listed), 5)
        self.assertLessEqual(listed, {f"{name} / {check} (round n)" for name in cases.call_args.args[2]
                                      for check in checks})


class PreparedClickTests(unittest.TestCase):
    """With a helper that only writes down what it is told."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.log = Path(directory.name) / "log"
        self.desktop = Desktop.__new__(Desktop)
        self.desktop.helper = Path(directory.name) / "helper"

    def helper(self, answer, status=0):
        self.desktop.helper.write_text(f'#!/bin/sh\necho "$@" > "{self.log}"\necho {answer}\n'
                                       f'read line && echo "$line" >> "{self.log}"\nexit {status}\n', encoding="utf-8")
        self.desktop.helper.chmod(0o755)

    def test_it_clicks_only_when_told(self):
        self.helper("ready")
        with self.desktop.prepared_click(3, 4.5):
            pass
        self.assertEqual(self.log.read_text(), "click-when-told 3 4.5\n")
        with self.desktop.prepared_click(3, 4.5) as click:
            click()
        self.assertEqual(self.log.read_text(), "click-when-told 3 4.5\nclick\n")

    def test_a_helper_that_fails_is_noticed(self):
        for answer, status in (("no", 0), ("ready", 1)):
            self.helper(answer, status)
            with self.subTest(answer=answer), self.assertRaises(DesktopError):
                with self.desktop.prepared_click(1, 2) as click:
                    click()


if __name__ == "__main__":
    unittest.main()
