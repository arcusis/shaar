# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
from pathlib import Path
import sys
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("fullscreen_probe", ROOT / "scripts/test-fullscreen.py")
PROBE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = PROBE
SPEC.loader.exec_module(PROBE)


def case(player, departure, **changes):
    return {
        "player": player, "departure": departure, "eligible": True, "granted": True,
        "transitioned": True, "appFullscreen": True, "windowFullscreen": True,
        "afterTransition": {"fullscreen": True, "events": ["enter"]},
        "departureOpensPictureInPicture": True,
        "afterDeparture": {"fullscreen": False, "events": ["enter", "exit", "pip-open"]}, **changes,
    }


def report(**changes):
    cases = [case(player, departure) for player in PROBE.PLAYERS for departure in PROBE.DEPARTURES]
    return {"cases": cases, "onScreenWindows": 0, "orderedInWindows": 0, **changes}


def failed(value):
    return {name for name, passed in PROBE.transition_checks(value).items() if not passed}


class FullscreenTransitionVerdictTests(unittest.TestCase):
    def test_every_case_that_stays_fullscreen_passes(self):
        self.assertEqual(failed(report()), set())

    def test_page_thrown_out_by_picture_in_picture_fails(self):
        value = report()
        value["cases"][0] = case(
            "div", "covered", appFullscreen=False, windowFullscreen=False,
            afterTransition={"fullscreen": False, "events": ["enter", "pip-open", "exit"]},
            departureOpensPictureInPicture=None, afterDeparture=None)
        self.assertEqual(failed(value), {
            "div/covered/pageStaysFullscreen", "div/covered/appStaysFullscreen",
            "div/covered/departureOpensPictureInPicture",
            "div/covered/departureKeepsPictureInPicture"})

    def test_picture_in_picture_that_flashes_without_ending_fullscreen_fails(self):
        value = report()
        value["cases"][0]["afterTransition"]["events"] = ["enter", "pip-open", "pip-close"]
        self.assertEqual(failed(value), {"div/covered/pageStaysFullscreen"})

    def test_video_that_cannot_open_picture_in_picture_proves_nothing_and_fails(self):
        value = report()
        value["cases"][-1]["departureOpensPictureInPicture"] = False
        self.assertEqual(failed(value), {"iframe/otherSpace/departureOpensPictureInPicture"})

    def test_native_exit_that_closes_picture_in_picture_fails(self):
        value = report()
        value["cases"][0]["afterDeparture"]["events"] = ["enter", "exit", "pip-open", "pip-close"]
        self.assertEqual(failed(value), {"div/covered/departureKeepsPictureInPicture"})

    def test_missing_case_window_on_screen_or_probe_error_fails(self):
        value = report(onScreenWindows=1, error="Timed out.")
        value["cases"].pop()
        failures = failed(value)
        self.assertLessEqual({"completed", "noWindowOnScreen"}, failures)
        self.assertEqual(len([name for name in failures if name.startswith("iframe/otherSpace/")]), 7)

    def test_window_that_a_locked_screen_would_hide_fails(self):
        self.assertEqual(failed(report(orderedInWindows=1)), {"noWindowOnScreen"})

    def test_missing_report_fails(self):
        self.assertIn("completed", failed({}))
        self.assertFalse(any(PROBE.dom_checks({}).values()))


class PrivateWindowVerdictTests(unittest.TestCase):
    def report(self):
        page = {"document": 7.5, "fullscreen": False, "visibility": "visible"}
        return {
            "privateWindow": True, "onScreenWindows": 0, "orderedInWindows": 0,
            "cases": [{
                "beforeEntry": dict(page), "afterTransition": dict(page),
                "afterReturn": dict(page), "transitioned": True, "pageIsInItsWindow": True,
                "staysWhileCovered": True, "staysAfterSwipe": True, "placeholder": True,
                "pageIsBack": True, "browserWindowChanges": []}],
            "closing": {"transitioned": True, "pageIsInItsWindow": True, "closed": True,
                        "pageWindowGone": True, "contextGone": True}}

    def failed(self, value):
        checks = PROBE.private_window_checks(value)
        return {name for name, passed in checks.items() if not passed}

    def test_page_that_moves_stays_and_returns_passes(self):
        self.assertEqual(self.failed(self.report()), set())

    def test_page_window_that_outlives_the_private_window_fails(self):
        value = self.report()
        value["closing"]["pageWindowGone"] = False
        self.assertEqual(self.failed(value), {"closing/pageWindowGone"})

    def test_page_that_loads_again_or_returns_at_once_fails(self):
        value = self.report()
        value["cases"][0]["afterReturn"]["document"] = 9
        value["cases"][0]["staysAfterSwipe"] = False
        self.assertEqual(self.failed(value), {"page/pageKeepsItsDocument", "page/staysAfterSwipe"})

    def test_missing_report_fails(self):
        self.assertFalse(PROBE.private_window_checks({})["privateWindow"])
        self.assertFalse(PROBE.private_window_checks({})["closing/closed"])


class SeparateWindowVerdictTests(unittest.TestCase):
    def report(self, **changes):
        page = {"document": 7.5, "fullscreen": False, "visibility": "visible"}
        value = report(separateWindow=True, miniWindow=False)
        for item in value["cases"]:
            item["afterTransition"].update(document=7.5, visibility="visible")
            item.update(beforeEntry=dict(page), afterReturn=dict(page), pageIsBack=True,
                        browserWindowChanges=[])
        before = {"fullscreen": True, "document": 7.5, "events": ["enter"]}
        after = {"fullscreen": False, "document": 7.5,
                 "visibility": "visible"}
        value["returns"] = [
            {"player": player, "eligible": True, "transitioned": True, "returned": True,
             "pageIsBack": True, "appFullscreen": False, "beforeSwipe": dict(before),
             "afterSwipe": dict(after, events=["enter", "exit"])} for player in PROBE.PLAYERS]
        value["cases"][0].update(changes)
        return value

    def failed(self, value):
        return {name for name, ok in PROBE.separate_window_checks(value).items() if not ok}

    def test_page_that_goes_and_returns_unchanged_passes(self):
        self.assertEqual(self.failed(self.report()), set())

    def test_reloaded_page_fails(self):
        value = self.report(afterReturn={"document": 8.5, "fullscreen": False})
        self.assertEqual(self.failed(value), {"div/covered/pageKeepsItsDocument"})

    def test_hidden_page_lost_page_and_changed_browser_window_fail(self):
        value = self.report(pageIsBack=False, browserWindowChanges=["fullscreen"])
        value["cases"][0]["afterTransition"]["visibility"] = "hidden"
        self.assertEqual(self.failed(value), {
            "div/covered/pageIsVisibleInItsWindow", "div/covered/pageReturns",
            "div/covered/browserWindowUntouched"})

    def test_browser_window_that_nobody_looked_at_fails(self):
        value = self.report()
        del value["cases"][0]["browserWindowChanges"]
        self.assertEqual(self.failed(value), {"div/covered/browserWindowUntouched"})

    def test_floating_video_after_turning_to_the_browser_window_fails(self):
        value = self.report()
        value["returns"][0]["afterSwipe"]["events"].append("pip-open")
        self.assertEqual(self.failed(value), {"div/browserWindow/nothingFloats"})

    def test_page_that_stays_in_its_window_fails(self):
        value = self.report()
        value["returns"][0].update(returned=False, pageIsBack=False)
        self.assertEqual(self.failed(value), {"div/browserWindow/pageIsBack"})

    def test_missing_return_fails(self):
        value = self.report()
        value["returns"].pop()
        self.assertEqual({name.split("/")[0] for name in self.failed(value)}, {"iframe"})

    def test_run_with_the_other_kind_of_window_fails(self):
        value = self.report()
        checks = PROBE.separate_window_checks(value, mini=True)
        self.assertEqual({name for name, ok in checks.items() if not ok}, {"expectedKindOfWindow"})
        value["miniWindow"] = True
        self.assertEqual(self.failed(value), {"expectedKindOfWindow"})

    def test_run_without_the_separate_window_fails(self):
        value = self.report()
        value["separateWindow"] = False
        self.assertEqual(self.failed(value), {"separateWindow"})


class FullscreenPageTests(unittest.TestCase):
    def test_iframe_player_is_cross_site_and_receives_the_click_by_delegation(self):
        page = PROBE.transition_page("iframe", "iframe-covered", 4242)
        self.assertIn('src="http://localhost:4242/embedded-player"', page)
        self.assertIn("delegate: 'fullscreen'", page)
        self.assertNotIn('id="video"', page)
        self.assertIn('id="video"', PROBE.EMBED_PAGE)

    def test_top_level_players_are_in_the_page(self):
        for player in ("div", "video"):
            page = PROBE.transition_page(player, f"{player}-covered", 4242)
            self.assertIn(f"actions[action]('{player}')", page)
            self.assertNotIn("<iframe", page)


if __name__ == "__main__":
    unittest.main()
