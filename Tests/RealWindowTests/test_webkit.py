# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Tests for the scenarios of the macOS web engine (#4096), and that nothing is deleted outside a runner."""

from http.client import HTTPConnection
import itertools
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
from urllib.parse import urlencode
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts/real_window"
sys.path.insert(0, str(SCRIPTS))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from desktop import DesktopError, remove
import evidence
from fake_desktop import fake_desktop
import page_engine
import site_server
from scenarios import (downloads, session, update, update_window, webkit_engine_change, webkit_failed_pages,
                       webkit_pages, webkit_protected_video, webkit_public_music, webkit_public_sites)
import steps


class PageEngineTests(unittest.TestCase):
    """Which engine a page counts for."""

    @mock.patch.object(page_engine.time, "sleep")
    def test_sentence_samples_settled_visible_text(self, sleep):
        case = mock.Mock()
        case.desktop.screen.return_value = dict(x=0, y=0, width=1024, height=768)
        stale = {"frame": dict(x=20, y=987, width=90, height=60)}
        settled = {"frame": dict(x=20, y=740, width=90, height=60)}
        case.desktop.find.side_effect = lambda *args, **kwargs: settled if sleep.called else stale
        case.desktop.pixels.return_value = [[0, 0, 0], [255, 255, 255]]
        self.assertTrue(page_engine.shows_sentence(case, "plain", 42))
        sample = dict(x=20, y=740, width=90, height=28)
        case.desktop.pixels.assert_called_once_with(case.look.return_value, page_engine.grid(sample, *page_engine.GRID))
        case.desktop.find.side_effect = [stale, stale]
        self.assertFalse(page_engine.shows_sentence(case, "outside", 42))
        case.desktop.pixels.assert_called_once()

    def test_click_checks_the_exact_split_button_including_webkit_and_pane_labels(self):
        case = mock.Mock()
        case.browser.elements.return_value = [
            {"role": "AXButton", "label": "Page player-copy, pane 1", "selected": True},
            {"role": "AXButton", "label": "Page player, macOS web engine, pane 2", "selected": False}]
        for selected in (False, True):
            case.browser.elements.return_value[1]["selected"] = selected
            with mock.patch("time.sleep"):
                webkit_engine_change.select_half(case, "player", [(100, 200)])
            case.browser.elements.assert_called_with("sidebar-split-pane-")
            self.assertIs(case.check.call_args.args[1], selected)

    def test_profile_controls_scroll_the_form_below_the_horizontal_profile_strip(self):
        strip = {"role": "AXScrollArea", "frame": dict(x=330, y=91, width=465, height=45)}
        form = {"role": "AXScrollArea", "frame": dict(x=310, y=146, width=632, height=535)}
        window = {"frame": dict(x=82, y=41, width=860, height=640), "children": [strip, form]}
        for name, width, y in (("deleteProfile", 116, 897), ("connect.apple", 572, 715),
                               ("connect.google", 572, 90)):
            with self.subTest(name=name):
                browser = mock.Mock()
                button = {"identifier": f"settings.{name}", "frame": dict(x=340, y=y, width=width, height=24)}
                shown = dict(button, frame=dict(button["frame"], y=598))
                form["children"] = [{"children": [button]}]
                with mock.patch.object(session, "find", side_effect=[button, window, shown, window]), \
                        mock.patch("time.sleep"):
                    self.assertEqual(session.reveal(browser, button["identifier"]), shown)
                browser.desktop.scroll.assert_called_once_with(*session.center(form["frame"]), 80 if y < 146 else -80)

    def test_secure_switch_scrolls_both_ways_before_sampling_pixels(self):
        browser = mock.Mock()
        area = {"role": "AXScrollArea", "frame": dict(x=310, y=87, width=632, height=594)}
        window = {"frame": dict(x=82, y=41, width=860, height=640), "children": [area]}
        target = {"frame": dict(x=860, y=250, width=30, height=22)}
        for y, direction in ((-61, 80), (46, 80), (660, -80)):
            outside = {"frame": dict(target["frame"], y=y)}
            with mock.patch.object(session, "find", side_effect=[outside, window, target, window]), \
                    mock.patch("time.sleep"):
                self.assertEqual(session.reveal(browser, page_engine.SECURE_ONLY), target)
            self.assertEqual(browser.desktop.scroll.call_args.args[-1], direction)

    def shown(self, *states):
        site = mock.Mock(**{"events.return_value": [{"state": state} for state in states]})
        with mock.patch("page_engine.time.sleep"):
            return page_engine.shown_engine(mock.Mock(site=site), "player")

    def test_only_the_page_on_screen_names_the_engine(self):
        chromium, webkit = ({"engine": name, "hidden": False} for name in ("chromium", "webkit"))
        self.assertEqual(self.shown(webkit, webkit), "webkit")
        self.assertEqual(self.shown({**chromium, "hidden": True}, webkit), "webkit")
        self.assertIsNone(self.shown({**webkit, "hidden": True}))
        self.assertIsNone(self.shown(chromium, webkit))
        self.assertIsNone(self.shown())

    def test_a_page_that_moves_away_again_fails_the_check(self):
        case = self.case_with_picture({"player": 1})
        with mock.patch("page_engine.time.sleep"), \
                mock.patch("page_engine.shown_engine", side_effect=["chromium", "webkit"]):
            self.assertFalse(page_engine.check_engine(case, "stays", "player", "chromium"))

    def test_a_page_counts_as_not_tested_only_where_a_plain_window_is_empty_too(self):
        for plain_is_drawn, reports in ((True, "check"), (False, "not_tested")):
            case = self.case_with_picture({"player": 0})
            with mock.patch("page_engine.time.sleep"), mock.patch("page_engine.shown_engine", return_value="webkit"):
                self.assertFalse(page_engine.check_engine(case, "is back", "player", "webkit", lambda: plain_is_drawn))
            self.assertEqual([call[0] for call in case.method_calls if call[0] in ("check", "not_tested")], [reports])

    def case_with_picture(self, columns):
        """Every page reports that it is visible. The picture shows it in this many of the four columns."""
        colours = {page: (10 * number, 200, 100) for number, page in enumerate(columns, 1)}
        strips = [colours[page] for page, count in columns.items() for _ in range(count)]
        strips += [(255, 255, 255)] * (4 - len(strips))
        case = mock.Mock(**{"check.side_effect": lambda name, passed, detail: passed})
        case.browser.window.return_value = {"frame": {"x": 0, "y": 0, "width": 400, "height": 300}}
        case.site.state.side_effect = lambda page: {"background": "rgb({}, {}, {})".format(*colours[page])}
        case.desktop.pixels.side_effect = lambda image, points: [list(strips[int(x // 100)]) for x, _ in points]
        return case

    def test_a_page_that_is_not_in_the_picture_is_not_on_screen(self):
        for columns, passed in ((4, True), (1, True), (0, False)):
            case = self.case_with_picture({"player": columns})
            with mock.patch("page_engine.time.sleep"), mock.patch("page_engine.shown_engine", return_value="webkit"):
                self.assertEqual(page_engine.check_engine(case, "shown", "player", "webkit"), passed, columns)

    def test_missing_letters_count_only_where_plain_webkit_draws_them(self):
        for engine, shown, plain, outcome in (("webkit", True, None, ("check", True)),
                                              ("webkit", False, True, ("check", False)),
                                              ("webkit", False, False, ("not_tested", None)),
                                              ("chromium", False, None, ("check", False))):
            case = mock.Mock()
            with self.subTest(engine=engine, plain=plain), \
                    mock.patch.object(page_engine.webkit_control, "shown") as window, \
                    mock.patch.object(page_engine, "shows_sentence", return_value=plain):
                window.return_value = mock.MagicMock()
                page_engine.check_text(case, "text", shown, engine)
                kind, passed = outcome
                self.assertEqual(getattr(case, kind).call_count, 1)
                self.assertEqual(case.check.call_count + case.not_tested.call_count, 1)
                if passed is not None:
                    self.assertEqual(case.check.call_args.args[1], passed)

    def test_a_tab_keeps_its_name_when_its_page_is_not_open_yet(self):
        self.assertEqual(webkit_engine_change.without_sign(["Page player, macOS web engine", "Page start"]),
                         ["Page player", "Page start"])

    def test_a_page_stays_only_where_the_picture_showed_it(self):
        before = page_engine.pictured(self.case_with_picture({"left": 2, "right": 2}), "before", "left", "right")
        self.assertTrue(webkit_engine_change.is_beside(before["left"], before["right"], axis=0))
        self.assertFalse(webkit_engine_change.is_beside(before["right"], before["left"], axis=0))
        self.assertFalse(webkit_engine_change.is_beside(before["left"], set(), axis=0))
        for columns, expected in (({"left": 2, "right": 2}, [True, True]), ({"left": 2, "right": 0}, [True, False]),
                                  ({"left": 0, "right": 2}, [False, False]), ({"left": 1, "right": 2}, [False, False])):
            case = self.case_with_picture(columns)
            page_engine.check_same_place(case, {page: (page, before[page]) for page in ("left", "right")})
            self.assertEqual([call.args[1] for call in case.check.call_args_list], expected, columns)

    def test_the_colours_of_the_pages_differ_from_each_other_and_from_the_window(self):
        colours = [tuple(bytes.fromhex(colour)) for colour in page_engine.COLOURS]
        window = [(255, 255, 255), (245, 243, 250), (234, 234, 234), (218, 218, 218), (0, 0, 0)]
        for first, second in [*itertools.combinations(colours, 2), *itertools.product(colours, window)]:
            self.assertGreater(max(abs(a - b) for a, b in zip(first, second)), 2 * page_engine.COLOUR_TOLERANCE)

    def test_a_video_is_drawn_when_most_of_its_points_have_its_colour(self):
        clip, white = [224, 110, 8], [255, 255, 255]
        for pixels, drawn in (([clip] * 3, True), ([clip, white, clip], True), ([clip, white, white], False)):
            case = mock.Mock()
            case.browser.box.return_value = {"x": 0, "y": 0, "width": 320, "height": 180}
            case.desktop.pixels.return_value = pixels
            self.assertEqual(webkit_pages.draws_video(case, "player", "video"), drawn)

    def test_a_public_page_that_is_one_colour_is_not_drawn(self):
        page = {"frame": {"x": 0, "y": -500, "width": 400, "height": 5000}}
        for colours, drawn in ((1, False), (40, True)):
            case = self.case_with_picture({})
            case.desktop.pixels.side_effect = lambda image, points: [
                [index % colours] * 3 for index in range(len(points))]
            self.assertEqual(webkit_public_sites.is_drawn(case, "image", page), drawn)
            points = case.desktop.pixels.call_args.args[1]
            self.assertTrue(all(0 < x < 400 and 0 < y < 300 for x, y in points), "a point lies outside the window")

    def test_the_two_sites_are_the_same_page_under_two_names(self):
        with mock.patch.dict(page_engine.given_colours, clear=True):
            address = page_engine.page_url("http://localhost:1", "start", to="http://127.0.0.1:1/?a=b")
        self.assertEqual(address, "http://localhost:1/engine.html?name=start&colour=f2c14e"
                                  "&to=http%3A%2F%2F127.0.0.1%3A1%2F%3Fa%3Db")

    def test_the_data_of_a_profile_is_found_by_its_name(self):
        profile, other, earlier = "8119D0BF-5AAD", "BB537AAA-CBAC", "c474f0f2-e11f"
        with tempfile.TemporaryDirectory() as directory, \
                mock.patch.object(webkit_pages.Path, "home", return_value=Path(directory)):
            case = mock.Mock(**{"browser.data_directories.return_value": [Path(directory)]})
            case.browser.info = {"CFBundleIdentifier": "com.example.app"}
            saved = {"catalog": {"profiles": [{"id": profile}, {"id": other}]}}
            Path(directory, "workspace.json").write_text(json.dumps(saved))
            owners = webkit_pages.profiles(case)
            self.assertEqual(webkit_pages.stores_of(case, owners), set())
            stores = Path(directory, "Library/WebKit/com.example.app/WebsiteDataStore")
            for name in (profile.lower(), earlier):
                (stores / name).mkdir(parents=True)
            self.assertEqual(webkit_pages.stores_of(case, owners), {profile.lower()})

    def test_a_site_is_chosen_with_the_menu_beside_its_name(self):
        def node(role, y, **values):
            return {"role": role, "frame": {"x": 1, "y": y, "width": 50, "height": 20}, **values}
        shown = [node("AXPopUpButton", 100, value="Personal"), node("AXStaticText", 300, value="127.0.0.1"),
                 node("AXPopUpButton", 297, value="Chromium")]
        with mock.patch.object(webkit_engine_change, "reveal", return_value=shown[1]), \
                mock.patch.object(webkit_engine_change, "nodes", return_value=shown):
            self.assertEqual(webkit_engine_change.picker_value(mock.Mock()), "Chromium")

    def test_clear_buttons_are_clicked_inside_the_form_after_visiting_your_sites(self):
        def frame(y, height):
            return {"x": 310, "y": y, "width": 632, "height": height}

        # At y=131 the top three points are still behind the pinned heading.
        for title, start, end in (("Clear Site Data…", 51, 211), ("Clear History…", -159, 161),
                                  ("Clear Cache…", 92, 172), ("Clear Cache…", 692, 612)):
            with self.subTest(button=title, start=start):
                button = {"role": "AXButton", "label": title, "frame": frame(start, 24)}
                window = {"role": "AXWindow", "title": "Settings",
                          "frame": {"x": 82, "y": 41, "width": 860, "height": 640}, "children": [
                              {"role": "AXHeading", "frame": frame(95, 16)},
                              {"role": "AXStaticText", "frame": frame(112, 14)},
                              {"role": "AXScrollArea", "frame": frame(87, 594), "children": [button]}]}
                desktop = fake_desktop(**{"tree.return_value": window})

                def scroll(x, y, pixels):
                    button["frame"]["y"] += pixels

                desktop.scroll.side_effect = scroll
                with mock.patch("time.sleep"):
                    webkit_pages.press_in_settings(mock.Mock(desktop=desktop), title, "AXButton")
                desktop.click.assert_called_once_with(626, end + 12)

    def test_a_failed_clearing_is_no_success(self):
        for texts, passed in ((["Cache cleared."], True), (["Could not clear this profile's data."], False), ([], False)):
            case = mock.Mock()
            with mock.patch.object(webkit_pages, "nodes", return_value=[{"value": text} for text in texts]):
                webkit_pages.check_done(case, "Clear Cache", "done")
            case.check.assert_called_once_with("done", passed, texts)

    def test_the_engine_answers_a_later_press_or_never(self):
        failed, done = ["Could not clear this profile's data. Try again."], ["Cache cleared."]
        for said, seconds, presses in (([done], 0, 1), ([failed, failed, done], 34, 3), ([failed] * 14, None, 14)):
            clock = [100.0]
            wait = lambda duration: clock.__setitem__(0, clock[0] + duration)
            with mock.patch.object(webkit_pages, "outcome", side_effect=said), \
                    mock.patch.object(webkit_pages, "clear", side_effect=lambda *_: wait(5)) as clear, \
                    mock.patch.object(webkit_pages.time, "monotonic", lambda: clock[0]), \
                    mock.patch.object(webkit_pages.time, "sleep", wait):
                self.assertEqual(webkit_pages.seconds_until_answered(mock.Mock(), "Clear Cache"), seconds)
            self.assertEqual(clear.call_count, presses)

    def test_a_redirect_sends_the_page_on(self):
        site = site_server.Site()
        try:
            site.RequestHandlerClass = webkit_engine_change.RedirectHandler
            page = page_engine.page_url(site.origin, "player")
            with urlopen(f"{site.origin}/redirect?{urlencode({'to': page})}", timeout=5) as answer:
                self.assertEqual(answer.url, page)
                self.assertIn(b"/report.js", answer.read())
            connection = HTTPConnection("127.0.0.1", site.server_port, timeout=5)
            self.addCleanup(connection.close)
            connection.request("GET", "/redirect?" + urlencode({"to": f"{page}\r\nX-Added: yes"}))
            answer = connection.getresponse()
            self.assertEqual(answer.status, 302)
            self.assertIsNone(answer.getheader("X-Added"), "a line break in the address adds no header")
        finally:
            site.shutdown()
            site.server_close()


class WithoutPlayerSitesTests(unittest.TestCase):
    """0.3.4 has no field for a site that opens in the macOS web engine."""

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.enterContext(mock.patch("time.sleep"))
        for name in ("open_settings", "close_settings"):
            self.enterContext(mock.patch.object(page_engine, name))
        self.evidence = evidence.Evidence(Path(directory.name))
        self.browser = mock.Mock(desktop=fake_desktop(), pid=7)
        self.enterContext(mock.patch.object(page_engine, "run_cases", side_effect=lambda browser, evidence, cases: [
            action(steps.Case(browser, evidence, name)) for name, action in cases.items()]))

    def test_one_failure_says_that_the_field_is_missing(self):
        for field, expected in ((None, evidence.FAIL), ({"role": "AXTextField"}, evidence.PASS)):
            with self.subTest(field=field), mock.patch.object(page_engine, "find", return_value=field):
                self.evidence.checks.clear()
                self.assertEqual(page_engine.takes_player_sites(self.browser, self.evidence), bool(field))
                said = [item for item in self.evidence.checks if "Settings has a field" in item.name]
                self.assertEqual([item.status for item in said], [expected])

    def test_no_case_that_needs_such_a_site_starts_without_the_field(self):
        for scenario, before in ((webkit_engine_change, 0), (webkit_failed_pages, 0), (webkit_pages, 1)):
            for has_field in (False, True):
                with (self.subTest(scenario=scenario.__name__, has_field=has_field),
                      mock.patch.object(scenario, "takes_player_sites", return_value=has_field),
                      mock.patch.object(scenario, "run_cases") as run_cases):
                    scenario.run(self.browser, self.evidence)
                    self.assertEqual(run_cases.call_count, before + has_field)


class FailedPageTests(unittest.TestCase):
    """The message for an address that cannot be loaded, and the pages around it."""

    WHITE, INK = [255, 255, 255], [60, 60, 67]

    def checks(self, message, before, after):
        """What check_message says when the place of the message had, and then has, these points."""
        case = mock.Mock(**{"check.side_effect": lambda name, passed, detail="": passed})
        case.shoot.return_value, case.look.return_value = "before", "after"
        case.browser.element.return_value = message and {"frame": {"x": 0, "y": 0, "width": 300, "height": 30}}
        case.desktop.pixels.side_effect = lambda image, points: {"before": before, "after": after}[image]
        with mock.patch.object(webkit_failed_pages.time, "sleep"), \
                mock.patch.object(webkit_failed_pages, "wait_until", side_effect=lambda condition, *_: condition()):
            webkit_failed_pages.check_message(case, "a name", "https://nowhere.invalid/")
        return [bool(call.args[1]) for call in case.check.call_args_list]

    def test_the_message_has_to_be_in_the_picture(self):
        text, empty = [self.WHITE, self.INK, self.WHITE], [self.WHITE] * 3
        self.assertEqual(self.checks(True, empty, text), [True, True, True])
        self.assertEqual(self.checks(True, text, empty), [True, False, True])
        self.assertEqual(self.checks(True, text, text), [True, False, True], "the page before is still there")

    def test_a_page_without_a_message_fails(self):
        self.assertEqual(self.checks(None, [self.WHITE], [self.WHITE]), [False])

    def test_faint_differences_are_no_text(self):
        self.assertFalse(page_engine.has_text([[250, 250, 250], [235, 235, 240]]))
        self.assertTrue(page_engine.has_text([self.WHITE, self.INK]))

    def test_every_bad_address_leads_back_and_a_good_one_follows(self):
        steps = []
        step = lambda name: lambda case, *details: steps.append((name, *details[:1]))
        case = mock.Mock()
        case.site.server_port = 1
        with mock.patch.object(webkit_failed_pages, "check_message", step("message")), \
                mock.patch.object(webkit_failed_pages, "check_message_gone", step("gone")), \
                mock.patch.object(webkit_failed_pages, "can_go_back"), \
                mock.patch.object(webkit_failed_pages, "go_back", step("back")):
            webkit_failed_pages.failed_pages(step("open"), step("before"), step("after"))(case)
        self.assertEqual([name for name, *_ in steps],
                         ["open", *["message", "back", "gone", "before"] * 2, "message", "after", "gone"])

    def test_any_text_of_the_page_counts_that_is_inside_the_window(self):
        def text(value, y):
            return {"role": "AXStaticText", "value": value, "frame": {"x": 400, "y": y, "width": 400, "height": 40}}
        above, below = text("Above", -300), text("Below", 900)
        empty, seen = text(" ", 200), text("Whatever it says", 300)
        case = mock.Mock()
        case.desktop.screen.return_value = {"x": 0, "y": 0, "width": 1024, "height": 768}
        case.browser.window.return_value = {"frame": {"x": 0, "y": 31, "width": 1024, "height": 677}}
        area = {"role": "AXWebArea", "label": "Title", "frame": {"x": 208, "y": -400, "width": 791, "height": 1500}}
        tab = {"role": "AXButton", "label": "Title"}
        for children, found in (([above, empty, seen, below], seen), ([above, below], None), ([empty], None)):
            tree = {"role": "AXWindow", "children": [tab, {**area, "children": children}]}
            case.desktop.tree.return_value = tree
            self.assertEqual(webkit_failed_pages.public_text(case), found)
        case.desktop.tree.return_value = {"role": "AXWindow", "children": [tab]}
        self.assertIsNone(webkit_failed_pages.public_text(case), "a page is missing")

    def test_a_case_starts_with_its_sites_and_its_setting(self):
        for secure_only, more in ((True, ("example.com",)), (False, ())):
            with mock.patch.multiple(page_engine, open_settings=mock.DEFAULT, close_settings=mock.DEFAULT,
                                     require_secure_connections=mock.DEFAULT, add_site=mock.DEFAULT) as steps:
                case, action = mock.Mock(), mock.Mock()
                page_engine.with_player_site(action, *more, secure_only=secure_only)(case)
            steps["require_secure_connections"].assert_called_once_with(case, secure_only)
            self.assertEqual([call.args[1] for call in steps["add_site"].call_args_list], [page_engine.SITE, *more])
            action.assert_called_once_with(case)


def clip(time):
    return {"time": time, "paused": False, "readyState": 4, "width": 1920, "height": 1080, "frames": 1, "error": None}


class ProtectedVideoTests(unittest.TestCase):
    """What counts as playing, and that the control without a licence can fail."""

    def keeps_playing(self, *times):
        """The clip had these times, ten seconds apart."""
        clock, left = [100.0], list(times)
        case = mock.Mock(**{"check.side_effect": lambda name, passed, detail: passed})
        case.site.state.side_effect = lambda page, timeout: {"video": clip(left.pop(0) if left else times[-1])}
        with mock.patch.object(webkit_protected_video.time, "monotonic", lambda: clock[0]), \
                mock.patch.object(webkit_protected_video.time, "sleep",
                                  lambda duration: clock.__setitem__(0, clock[0] + duration)):
            webkit_protected_video.check_keeps_playing(case, "plays", "film", 10 * len(times))
        return case.check.call_args.args[1]

    def test_a_film_has_to_keep_up_with_the_clock(self):
        self.assertTrue(self.keeps_playing(5, 15, 25, 35))
        self.assertTrue(self.keeps_playing(5, 14.5, 24, 33))
        self.assertFalse(self.keeps_playing(5, 15, 25, 25), "it stopped after a while")
        self.assertFalse(self.keeps_playing(0, 0, 0, 0))

    def test_an_engine_may_leave_out_the_number_of_frames(self):
        without = {key: value for key, value in clip(5).items() if key != "frames"}
        with mock.patch(f"{__name__}.clip", lambda time: {**without, "time": time}):
            self.assertTrue(self.keeps_playing(5, 15, 25))

    def results(self, action, stages, time):
        case = mock.Mock(**{"check.side_effect": lambda name, passed, detail=None: checks.append((name, bool(passed)))})
        checks = []
        case.browser.element.return_value = None
        case.site.events.return_value = [{"data": {"stage": stage}} for stage in stages]
        case.site.state.return_value = {"video": clip(time)}
        with mock.patch.object(webkit_protected_video, "start"), \
                mock.patch.object(webkit_protected_video, "plays_without_shaar", return_value=True), \
                mock.patch.object(webkit_protected_video.time, "sleep"), \
                mock.patch.object(webkit_protected_video, "wait_until", lambda condition, *_: condition()):
            action(case)
        return [passed for _, passed in checks]

    def test_a_clip_that_stays_at_its_start_does_not_play(self):
        accepted = ["licence is requested", "licence is accepted"]
        with_licence = webkit_protected_video.with_licence
        self.assertEqual(self.results(with_licence, accepted, 3.2), [True, True, True])
        self.assertEqual(self.results(with_licence, accepted, 0), [False, True, True])
        self.assertEqual(self.results(with_licence, ["failed"], 0), [False, True, False])

    def test_a_stream_that_plays_without_a_licence_is_no_proof(self):
        without_licence = webkit_protected_video.without_licence
        self.assertEqual(self.results(without_licence, ["licence is requested"], 0), [True, True])
        self.assertEqual(self.results(without_licence, ["licence is requested"], 9), [True, False])
        self.assertEqual(self.results(without_licence, [], 0), [False, True])

    def test_the_first_title_never_counts_as_the_next_one(self):
        first, both = ["stream", "licence is accepted"], ["stream", "ended", "stream"]
        for names, video, expected in ((first, clip(5.7), False), ([*first, "ended"], clip(5.7), False),
                                       (both, {**clip(5.7), "paused": True}, False), (both, clip(0), False),
                                       (both, clip(5.7), True), (["stream", "stream", "ended"], clip(5.7), True)):
            case = mock.Mock()
            case.site.events.return_value = [{"data": {"stage": name}} for name in names]
            case.site.state.return_value = {"video": video}
            with self.subTest(names=names, video=video):
                self.assertEqual(bool(webkit_protected_video.next_title_plays(case, "playlist")), expected)

    def test_a_limit_of_webkit_in_the_background_is_not_blamed_on_shaar(self):
        for works, way, tried in (({("new", True)}, "new", 1), ({("kept", True)}, "kept", 2),
                                  ({("new", False)}, None, 4), (set(), None, 4)):
            case, calls = mock.Mock(), []
            with self.subTest(works=works), mock.patch.object(
                    webkit_protected_video, "control_goes_on",
                    lambda case, keys, hidden: calls.append(keys) or (keys, hidden) in works):
                self.assertEqual(webkit_protected_video.way_without_shaar(case), way)
                self.assertEqual((len(calls), case.not_tested.called), (tried, way is None))

    def test_a_mac_that_plays_the_stream_nowhere_says_nothing_about_shaar(self):
        for time, plays in ((0, False), (3.2, True)):
            case = mock.Mock()
            case.site.events.return_value = []
            case.site.state.return_value = {"video": clip(time)}
            with self.subTest(time=time), mock.patch.object(webkit_protected_video.webkit_control, "shown"), \
                    mock.patch.object(webkit_protected_video, "wait_until", lambda condition, *_: condition()):
                self.assertEqual(webkit_protected_video.plays_without_shaar(case, "short"), plays)
                self.assertEqual(case.not_tested.called, not plays)

    def test_a_live_stream_plays_only_while_its_time_goes_on(self):
        now = 1797996600.0
        looks = {(now, now + 3): 1, (now, now): 1, (0, now): 1, (now + 3, now + 6): 0}
        for ((before, after), frames), plays in zip(looks.items(), (True, False, False, False)):
            case = mock.Mock()
            case.site.state.side_effect = [{"video": {**clip(time), "frames": frames}} for time in (before, after)]
            with self.subTest(before=before, after=after, frames=frames), \
                    mock.patch.object(webkit_protected_video.time, "sleep"):
                self.assertEqual(bool(webkit_protected_video.live_plays(case, "live")), plays)


    def test_one_stuck_live_start_is_no_fault_when_the_page_offers_safari(self):
        for plays, offered, passed in (([None, 1, 1], True, [True, True, True]),
                                       ([None, 1, 1], False, [False, True, True]),
                                       ([None] * 3, True, [True, True, True, False]), ([1, 1, 1], False, [True, True])):
            case, checks, waits = mock.Mock(), [], iter(plays)
            case.check.side_effect = lambda name, passed, detail=None: checks.append(bool(passed))
            case.browser.element.return_value = offered
            case.site.events.return_value = []
            with self.subTest(plays=plays, offered=offered), \
                    mock.patch.object(webkit_protected_video, "start"), \
                    mock.patch.object(webkit_protected_video, "plays_without_shaar", return_value=True), \
                    mock.patch.object(webkit_protected_video, "wait_until", lambda *_: next(waits)), \
                    mock.patch.object(webkit_protected_video, "check_keeps_playing",
                                      lambda case, *_: case.check("a minute", True)):
                webkit_protected_video.live_stream(case)
            self.assertEqual(checks, passed)


class PublicMusicTests(unittest.TestCase):
    def test_the_track_and_its_time_come_from_the_words_of_the_page(self):
        said = [{"value": "Current track: Lake"}, {"label": "Current time: 1 minute 5 seconds"}, {"title": None}]
        for texts, expected in ((said, {"track": "Lake", "time": 65}), (said[:1], None), ([], None)):
            with mock.patch.object(webkit_public_music, "page_nodes", return_value=texts):
                self.assertEqual(webkit_public_music.now_playing(mock.Mock()), expected)

    def test_only_a_button_of_the_page_is_pressed(self):
        def play(label):
            return {"role": "AXButton", "label": label, "frame": {"x": 1}}
        page = {"role": "AXWebArea", "children": [play("Share"), play("Play")]}
        with mock.patch.object(webkit_public_music, "loaded_page", side_effect=[page, None]):
            self.assertEqual(webkit_public_music.button(mock.Mock(), "Play"), play("Play"))
            self.assertIsNone(webkit_public_music.button(mock.Mock(), "Play"))


class DeletingTests(unittest.TestCase):
    def test_nothing_is_deleted_outside_a_runner(self):
        """`remove` asks first, and the test below finds every place that does not use it."""
        with tempfile.TemporaryDirectory() as directory:
            file, folder = Path(directory, "notes.txt"), Path(directory, "saved")
            file.write_text("mine")
            folder.mkdir()
            (folder / "page.html").write_text("mine")
            with mock.patch.dict(os.environ, GITHUB_ACTIONS=""):
                for path in (file, folder):
                    with self.subTest(path=path.name), self.assertRaises(DesktopError):
                        remove(path)
                with mock.patch.object(downloads, "FOLDER", Path(directory)), \
                        mock.patch.object(downloads, "CONTENT", {file.name: ""}), self.assertRaises(DesktopError):
                    downloads.same_name_twice(mock.Mock())
            self.assertEqual(file.read_text(), "mine")
            self.assertTrue((folder / "page.html").exists())
            with mock.patch.dict(os.environ, GITHUB_ACTIONS="true"):
                for path in (file, folder, Path(directory, "was never there")):
                    remove(path)
            self.assertEqual(os.listdir(directory), [])

    def test_only_the_guarded_helper_deletes(self):
        # Each of these is inside a run's own folder, or behind require_hosted_runner().
        known = {"desktop.py": 2, "appkit_trace.py": 2, "notifications.py": 1, "location_answers.py": 1,
                 "long_sidebar.py": 1, "large_upgrade.py": 3}
        direct = re.compile(r"\brmtree\(|\.unlink\(|\.rmdir\(|\bos\.(remove|unlink)\(|[\"']rm[\"']")
        found = {path.name: len(direct.findall(path.read_text())) for path in SCRIPTS.rglob("*.py")}
        self.assertEqual({name: count for name, count in found.items() if count}, known)

    def test_settings_and_keychain_items_stay_outside_a_runner(self):
        app = mock.Mock(info={"CFBundleIdentifier": "com.example.app"})
        with mock.patch.dict(os.environ, GITHUB_ACTIONS=""), mock.patch.object(subprocess, "run") as command:
            for action in (update.forget_keychain_item, lambda: update.clear_feed(app),
                           lambda: update_window.launch(mock.Mock(browser=app), mock.Mock(), False)):
                with self.assertRaises(DesktopError):
                    action()
        command.assert_not_called()


if __name__ == "__main__":
    unittest.main()
