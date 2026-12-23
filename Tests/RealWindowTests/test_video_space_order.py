# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The record of which comes first, the floating video or the other app's fullscreen Space (#4111)."""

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
import evidence
from fake_desktop import fake_desktop
from scenarios import departures, video_space_order
import space_order

LEFT = 1000.0
DESKTOP, OTHER_APP = 1, 8
VIDEO, CONTROLS, BROWSER = 40, 41, 7


def spaces(at, front=DESKTOP, *fullscreen):
    return {"event": "Spaces", "time": LEFT + at / 1000, "spaces": [
        {"id": number, "fullscreen": number != DESKTOP, "inFront": number == front}
        for number in (DESKTOP, *fullscreen)]}


def window(at, number, on_screen, members=None, title="", alpha=1):
    item = {"event": "window changed", "time": LEFT + at / 1000, "id": number, "title": title, "layer": 3,
            "alpha": alpha, "onScreen": on_screen}
    return item if members is None else {**item, "spaces": members}


def video(at, on_screen, members, alpha=1):
    return window(at, VIDEO, on_screen, members, "Picture in Picture", alpha)


class OrderTests(unittest.TestCase):
    """The numbers are from rounds on a hosted Mac."""

    def test_a_video_before_the_space(self):
        found = space_order.order([
            spaces(-20), video(355, False, []), video(477, True, [DESKTOP], 0), spaces(801, DESKTOP, OTHER_APP),
            video(855, True, [DESKTOP, OTHER_APP]), spaces(1270, OTHER_APP, OTHER_APP)], LEFT)
        self.assertEqual(found, {
            "Space exists": 801, "Space in front": 1270, "front Space": OTHER_APP, "video exists": 355,
            "video shown": 477, "video joined": 855, "video on screen": [[355, False], [477, True]],
            "video Spaces": [DESKTOP, OTHER_APP], "meaning": "the video is on the Space in front"})

    def test_the_window_of_the_round_before_counts_as_shown_when_it_fades_in(self):
        found = space_order.order([
            spaces(-20), video(-153, False, [DESKTOP]), spaces(392, DESKTOP, OTHER_APP),
            video(411, False, [DESKTOP, OTHER_APP]), video(587, True, [DESKTOP, OTHER_APP], 0.6),
            spaces(891, OTHER_APP, OTHER_APP)], LEFT)
        self.assertEqual((found["video exists"], found["video joined"], found["video shown"]), (-153, 411, 587))
        self.assertLess(found["Space exists"], found["video shown"])

    def meaning(self, *log):
        return space_order.order([spaces(-20, DESKTOP, OTHER_APP), *log], LEFT)["meaning"]

    def test_a_missing_video_says_why(self):
        in_front = spaces(637, OTHER_APP, OTHER_APP)
        self.assertEqual(self.meaning(in_front, video(658, False, [DESKTOP], 0)),
                         "the video was shown after the other Space came to the front")
        self.assertEqual(self.meaning(video(400, True, [DESKTOP], 0), in_front, video(640, False, [DESKTOP])),
                         "the video was shown before the other Space came to the front, and did not get that Space")
        self.assertEqual(self.meaning(video(-150, False, [DESKTOP]), in_front), "the video's window was never shown")
        self.assertEqual(self.meaning(video(400, True, [], 0)),
                         "no other Space came to the front, and the video is not on this one")
        self.assertEqual(space_order.order([video(400, True, [], 0)], LEFT)["meaning"],
                         "macOS did not say which Spaces there are")

    def test_a_space_from_before_the_departure(self):
        found = space_order.order([
            spaces(-20, DESKTOP, OTHER_APP), spaces(600, OTHER_APP, OTHER_APP), video(650, False, [DESKTOP])], LEFT)
        self.assertEqual((found["Space exists"], found["Space in front"]), ("before", 600))

    def test_a_space_that_is_just_closing_is_not_taken_for_the_new_one(self):
        found = space_order.order([spaces(-20, DESKTOP, 5), spaces(100), spaces(700, DESKTOP, OTHER_APP)], LEFT)
        self.assertEqual(found["Space exists"], 700)

    def test_a_window_counts_from_its_start_even_if_its_title_comes_later(self):
        found = space_order.order([
            spaces(-20), window(300, VIDEO, False), window(310, VIDEO, True, [DESKTOP]), video(340, True, [DESKTOP]),
            window(320, CONTROLS, True, [DESKTOP])], LEFT)
        self.assertEqual((found["video exists"], found["video shown"]), (300, 310))

    def test_nothing_happened(self):
        found = space_order.order([], LEFT)
        self.assertEqual([found["Space exists"], found["video shown"], found["video Spaces"]], [None, None, []])

    def test_windows_that_are_not_on_the_screen(self):
        log = [window(0, BROWSER, True), window(5, 9, False), video(300, True, [DESKTOP]), video(900, False, [DESKTOP]),
               {"event": "window closed", "time": LEFT + 1, "id": 9}]
        self.assertEqual([item["id"] for item in space_order.off_screen(log)], [VIDEO])

    def test_the_last_line_can_be_incomplete(self):
        self.assertEqual(space_order.read_log('{"event": "a"}\n{"event": "b"}\n{"eve'),
                         [{"event": "a"}, {"event": "b"}])
        self.assertEqual(space_order.read_log(""), [])


class ScenarioTests(unittest.TestCase):
    """The scenario without a Mac's screen."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.evidence = evidence.Evidence(Path(directory.name))
        self.desktop = fake_desktop(mock.MagicMock)
        self.desktop.windows.return_value = [{"owner": "WindowManager"}]
        self.browser = mock.Mock(desktop=self.desktop)

    def run_scenario(self, failing=None):
        """Runs it with departures that only leave. The named check fails in every round."""
        def leave_only(departure, number, leave):
            departure.view.check(f"{failing or 'x'} (round {number})", failing is None)
            with leave(self.browser):
                pass

        with (mock.patch.object(video_space_order.OrderedDeparture, "round", leave_only),
              mock.patch.object(departures.FullscreenCase, "start_video"),
              mock.patch("subprocess.run"), mock.patch("time.sleep")):
            video_space_order.run(self.browser, self.evidence)

    def cases(self):
        return list(dict.fromkeys(item.case for item in self.evidence.checks))

    def test_every_order_gets_ten_rounds(self):
        self.run_scenario()
        with_delay = [call.args for call in self.desktop.other_app.call_args_list]
        expected = [("space", delay) for delay in (0, 100, 200, 300, 500) for _ in range(10)]
        self.assertEqual(with_delay, [*expected, ("space",), *[("space", 500)] * 10])
        self.assertEqual(len(self.evidence.checks), 70)
        self.assertEqual(self.cases(), [
            *(f"departure to an app that goes fullscreen after {delay} ms" for delay in (0, 100, 200, 300, 500)),
            "departure to an app that is already fullscreen, recorded",
            "departure to an app that goes fullscreen, with Stage Manager"])

    def test_a_video_that_stays_open_in_the_last_release_is_known_for_every_delay(self):
        """It depends on the moment of the return (#4039), not on the delay of the departure."""
        self.run_scenario()
        builds = json.loads((ROOT / "Tests/RealWindowTests/builds.json").read_text(encoding="utf-8"))
        known = builds["baseline"]["intermittent_failures"]
        for case in self.cases():
            if "already" not in case:
                self.assertEqual(known.get(f"{case} / returning closes it (round n)"), "#4039", case)

    def test_only_stage_manager_has_a_new_profile_for_each_round(self):
        self.run_scenario()
        self.assertEqual(self.browser.start_clean.call_count, 6 + 10)

    def test_it_goes_on_after_a_missing_video(self):
        for name in (departures.STAYS_OPEN, departures.DRAWN):
            with self.subTest(name):
                self.browser.start_clean.reset_mock()
                self.evidence.checks.clear()
                self.run_scenario(name)
                self.assertEqual(len(self.evidence.checks), 70)
                self.assertEqual(self.browser.start_clean.call_count, 6 + 10)

    def test_a_video_that_stays_open_gets_a_new_profile(self):
        self.run_scenario("returning closes it")
        self.assertEqual(self.browser.start_clean.call_count, 6 + 60 + 10)

    def record(self, log):
        """What one round records when the watcher wrote this log."""
        @contextlib.contextmanager
        def watch(_, path, everywhere):
            self.assertTrue(everywhere)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("".join(json.dumps(item) + "\n" for item in log), encoding="utf-8")
            yield

        self.desktop.watch.side_effect = watch
        self.browser.site.events.return_value = []
        departure = video_space_order.OrderedDeparture(self.browser, self.evidence, "x", departures.VIDEO, False)
        with mock.patch.object(departures.Departure, "leave_and_return",
                               lambda self, number, leave: self.record(f"round {number}", time.monotonic())):
            departure.round(1, None)
        saved = json.loads(departure.view.path("round 1-order.json").read_text(encoding="utf-8"))
        return self.evidence.checks[-1], saved

    def test_the_record_uses_the_time_of_the_departure(self):
        now = time.time()
        log = [{**item, "time": item["time"] - LEFT + now} for item in (
            spaces(-20), video(400, False, [DESKTOP], 0), spaces(600, OTHER_APP, OTHER_APP))]
        check, saved = self.record(log)
        self.assertEqual((check.name, check.status), (f"{video_space_order.RECORDED} (round 1)", evidence.PASS))
        self.assertAlmostEqual(saved["Space exists"], 600, delta=300)
        # Each of the two is rounded to a millisecond by itself.
        self.assertAlmostEqual(saved["Space exists"] - saved["video shown"], 200, delta=1)
        self.assertEqual([item["id"] for item in saved["off screen"]], [VIDEO])

    def test_a_round_without_a_space_or_video_counts_as_not_tested(self):
        for log in ([spaces(-20)], [spaces(-20), spaces(600, OTHER_APP, OTHER_APP)], [video(400, True, [DESKTOP])]):
            self.assertEqual(self.record(log)[0].status, evidence.NOT_TESTED)


if __name__ == "__main__":
    unittest.main()
