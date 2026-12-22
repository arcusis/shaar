# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Leaving a video that keeps jumping (#4135), without an app. What is tested is how the page's reports are read."""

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
import evidence
from fake_desktop import fake_desktop
from scenarios import departures, jumping_clip
from site_server import Site


def report(ms, event, /, **data):
    return {"ms": ms, "event": event, "data": data, "state": {"userActive": False}}


def jumps(start=-5, with_data=(), ms=2000):
    return [report(start, "jumping starts"), report(start + ms, "jumping ends", ms=ms, withData=list(with_data))]


JUMPS = jumping_clip.STARTS, jumping_clip.ENDS
JUMPS_AND_FLOATS = jumping_clip.STARTS, jumping_clip.FLOATS, jumping_clip.ENDS
FLOATS = report(200, "enterpictureinpicture")
ASKED = report(120, "user activation", active=True)


class JumpingClipTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.evidence = evidence.Evidence(Path(directory.name))
        self.desktop = fake_desktop(mock.MagicMock)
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

    def stays(self, *plays, opens=True, ready=1):
        """Runs the case in which the user stays, after a departure in which the same page jumped and floated.

        The real server keeps the reports. "plays" is what the page says until the key is pressed.
        """
        self.evidence.checks.clear()
        site = self.browser.site = Site()
        self.addCleanup(site.server_close)
        self.addCleanup(site.shutdown)

        def says(*events):
            for event in events:
                site.receive({"page": jumping_clip.JUMPING_CLIP.page, "event": event, "data": {},
                              "state": {"video": {"readyState": ready}}})

        says(*JUMPS_AND_FLOATS)
        self.browser.floating_windows.return_value = []
        self.desktop.key.side_effect = lambda _: says("asks for its floating video", *[jumping_clip.FLOATS] * opens)
        case = jumping_clip.Case(self.browser, self.evidence, "the clip jumps and the user stays")
        with (mock.patch.object(departures.FullscreenCase, "start_video", lambda _: says(*plays)),
              mock.patch.object(case, "look"), mock.patch.object(jumping_clip, "PATIENCE", 0.05),
              mock.patch.object(jumping_clip, "OPENING_SECONDS", 0.05)):
            jumping_clip.jumps_while_the_user_stays(case)
        return [check.status == evidence.PASS for check in self.evidence.checks]

    def test_jumps_alone_open_nothing_and_the_page_can_open_the_video_during_them(self):
        self.assertEqual(self.stays(*JUMPS), [True, True, True])
        self.assertEqual(self.stays(*JUMPS, opens=False), [True, False])
        self.assertEqual(self.stays(*JUMPS, ready=4), [True, False, True])

    def test_a_video_that_floats_during_the_jumps_is_named_with_its_time(self):
        self.assertEqual(self.stays(*JUMPS_AND_FLOATS), [False, True, True])
        self.assertRegex(self.evidence.checks[0].detail,
                         r'"\d+ jumping starts", "\d+ enterpictureinpicture", "\d+ jumping ends"')

    def test_the_jumps_of_an_earlier_case_do_not_count(self):
        with self.assertRaises(BrowserError):
            self.stays()
        self.assertEqual(self.evidence.checks, [])

    def test_only_the_departure_with_jumps_is_recorded_and_only_before_engine_71(self):
        builds = json.loads((ROOT / "Tests/RealWindowTests/builds.json").read_text(encoding="utf-8"))
        with mock.patch.object(jumping_clip, "run_cases") as cases:
            jumping_clip.run(self.browser, self.evidence)
        jumps, *controls = cases.call_args.args[2]
        checks = ("leaving opens picture-in-picture", departures.STAYS_OPEN, departures.DRAWN)
        for build, engine, wanted in (("baseline", 67, checks), ("candidate", 70, checks), ("candidate", 71, ())):
            known, sometimes = evidence.expected_failures(builds[build], engine)
            with self.subTest(build=build, engine=engine):
                self.assertCountEqual([key for key in known if key.startswith(f"{jumps} / ")],
                                      [f"{jumps} / {check} (round n)" for check in wanted])
                self.assertFalse([key for key in [*known, *sometimes] if key.startswith(tuple(controls))])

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
