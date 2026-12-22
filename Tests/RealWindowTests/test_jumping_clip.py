# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Leaving a video that keeps jumping (#4135), without an app. What is tested is how the page's reports are read."""

from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from browser import BrowserError
from desktop import Desktop
import evidence
from scenarios import departures, jumping_clip


def report(ms, event, /, **data):
    return {"ms": ms, "event": event, "data": data, "state": {"userActive": False}}


def jumps(start=-5, with_data=(), ms=2000):
    return [report(start, "jumping starts"), report(start + ms, "jumping ends", ms=ms, withData=list(with_data))]


FLOATS = report(200, "enterpictureinpicture")
ASKED = report(120, "user activation", active=True)


class JumpingClipTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.evidence = evidence.Evidence(Path(directory.name))
        self.desktop = mock.MagicMock(spec=Desktop)
        self.browser = mock.Mock(desktop=self.desktop)

    def departure(self, kind=jumping_clip.JumpingDeparture):
        return kind(self.browser, self.evidence, "x", jumping_clip.JUMPING_CLIP, False)

    def moment(self, *reports, kind=jumping_clip.JumpingDeparture):
        self.departure(kind).check_moment("round 1", sorted(reports, key=lambda item: item["ms"]))
        return self.evidence.checks[-1].status

    def test_the_records_say_what_became_of_the_request(self):
        for found, wanted in (([FLOATS], "accepted"), ([ASKED], "refused"), ([ASKED, FLOATS], "accepted"), ([], "none seen")):
            with self.subTest(wanted=wanted, reports=len(found)):
                self.assertEqual(jumping_clip.gap([*jumps(), *found])["request"], wanted)

    def test_a_round_without_data_until_the_video_floats_counts(self):
        for found in ([FLOATS], [ASKED], []):
            self.assertEqual(self.moment(*jumps(), *found), evidence.PASS)

    def test_only_data_between_leaving_and_the_video_matters(self):
        before, during, after = (0, 4), (100, 150), (300, 1900)
        self.assertEqual(jumping_clip.gap([*jumps(with_data=[before, during, after]), FLOATS])["ms with data"], 50)
        self.assertEqual(self.moment(*jumps(with_data=[before, after]), FLOATS), evidence.PASS)
        self.assertEqual(self.moment(*jumps(with_data=[during]), FLOATS), evidence.NOT_TESTED)
        self.assertEqual(self.moment(*jumps(with_data=[after])), evidence.NOT_TESTED)

    def test_a_round_outside_the_jumps_counts_as_not_tested(self):
        for name, reports in (("no jumps", [FLOATS]), ("they start after leaving", [*jumps(start=10), FLOATS]),
                              ("they never end", [*jumps()[:1], FLOATS]),
                              ("they end before the video floats", [*jumps(ms=150), FLOATS])):
            with self.subTest(name):
                self.assertEqual(self.moment(*reports), evidence.NOT_TESTED)

    def test_the_quiet_round_needs_a_clip_that_does_not_jump(self):
        quiet = jumping_clip.QuietDeparture
        self.assertEqual(self.moment(FLOATS, report(7900, "seeking"), kind=quiet), evidence.PASS)
        self.assertEqual(self.moment(kind=quiet), evidence.PASS)
        self.assertEqual(self.moment(FLOATS, report(150, "seeking"), kind=quiet), evidence.NOT_TESTED)

    def wait(self, *active):
        """Lets the clip start to jump every ten seconds, with or without a click that still counts."""
        self.clock, pending = 0.0, iter(active)

        def next_jumps(*_, **__):
            self.clock += 10
            state = next(pending, None)
            return None if state is None else {"state": {"userActive": state}}

        self.browser.site.wait.side_effect = next_jumps
        with mock.patch.object(time, "monotonic", lambda: self.clock):
            self.departure().wait_for_the_moment(1)
        return self.clock

    def test_it_leaves_at_the_first_jumps_after_the_last_click_is_forgotten(self):
        self.assertEqual(self.wait(False), 10)
        self.assertEqual(self.wait(True, False), 20)

    def test_a_clip_that_never_jumps_stops_the_case(self):
        with self.assertRaises(BrowserError):
            self.wait()

    def stays(self, floats_alone=False, opens=True, ready=1):
        """Runs the case in which the user stays, and gives the result of each check."""
        self.evidence.checks.clear()
        entered = {"event": "enterpictureinpicture"}
        reports = {"asks for its floating video": [{"state": {"video": {"readyState": ready}}}],
                   "enterpictureinpicture": [entered] if floats_alone else [], "floating video refused": []}
        self.browser.site.events.side_effect = lambda _, event, since=0: reports[event]
        self.browser.site.wait.side_effect = lambda _, event, **__: (
            {"event": event} if event == jumping_clip.ENDS or opens else None)
        self.browser.floating_windows.return_value = []
        case = jumping_clip.Case(self.browser, self.evidence, "the clip jumps and the user stays")
        with mock.patch.object(departures.FullscreenCase, "start_video"), mock.patch.object(case, "look"):
            jumping_clip.jumps_while_the_user_stays(case)
        return [check.status == evidence.PASS for check in self.evidence.checks]

    def test_jumps_alone_open_nothing_and_the_page_can_open_the_video_during_them(self):
        self.assertEqual(self.stays(), [True, True, True])
        self.assertEqual(self.stays(floats_alone=True), [False, True, True])
        self.assertEqual(self.stays(opens=False), [True, False])
        self.assertEqual(self.stays(ready=4), [True, False, True])

    def test_it_leaves_four_times_with_jumps_and_twice_without(self):
        left = []

        def leave_only(departure, number, leave):
            with leave(self.browser):
                left.append((type(departure), number))

        def quiet(_, seconds):
            self.assertEqual(seconds, 8)

        self.browser.site.wait.return_value = {"state": {"userActive": False}}
        with (mock.patch.object(departures.Departure, "leave_and_return", leave_only),
              mock.patch.object(jumping_clip.TimedDeparture, "wait_until_before_the_end", quiet),
              mock.patch.object(departures.FullscreenCase, "start_video"),
              mock.patch.object(jumping_clip, "jumps_while_the_user_stays")):
            jumping_clip.run(self.browser, self.evidence)
        self.assertEqual(left, [(jumping_clip.JumpingDeparture, number) for number in range(1, 5)]
                         + [(jumping_clip.QuietDeparture, number) for number in (1, 2)])


if __name__ == "__main__":
    unittest.main()
