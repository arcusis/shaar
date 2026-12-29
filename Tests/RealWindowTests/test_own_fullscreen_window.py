# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The fullscreen window of a page, driven against a faked screen (#4094). The app itself runs only in CI."""

import contextlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

SCRIPTS = Path(__file__).resolve().parents[2] / "scripts/real_window"
sys.path.insert(0, str(SCRIPTS))
import browser
import evidence
import playback
from scenarios import own_fullscreen_window as own
from scenarios import own_window_departures, own_window_rounds
from scenarios.fullscreen import CLIP_COLOUR


PID, HOME, PAGE_WINDOW, VIDEO_WINDOW, TITLE_BAR = 7, 10, 20, 30, 40
SCREEN = {"x": 0, "y": 0, "width": 1024, "height": 768}
FRAME = {"x": 0, "y": 31, "width": 1024, "height": 677}
VIDEO_FRAME = {"x": 728, "y": 536, "width": 284, "height": 160}
TITLE_BAR_FRAME = {"x": 0, "y": 30, "width": 1024, "height": 32}
GREEN_BUTTON = (62, 46)
DESKTOP_SPACE, PAGE_SPACE, APP_SPACE = 1, 2, 3
CLOSING_SECONDS = 1  # The page's window goes this long after the page has left fullscreen.
UNDER_CONTROLS = [30, 13, 2]


def reports(*videos):
    """One report every quarter of a second: position, frames, bytes of sound."""
    return [{"at": 100 + index / 4, "state": {"video": {
        "time": position, "frames": frames, "audioBytes": sound, "paused": False}}}
        for index, (position, frames, sound) in enumerate(videos)]


def steady(count, start=0.0):
    return [(start + index / 4, index * 7, index * 400) for index in range(count)]


class PlaybackTests(unittest.TestCase):
    def found(self, videos):
        return playback.measure(reports(*videos))

    def test_a_video_that_goes_on(self):
        found = self.found(steady(40))
        self.assertEqual((found["time lost"], found["longest without sound"], found["samples"]), (0, 0.25, 40))
        self.assertTrue(playback.goes_on(found))

    def test_a_clip_that_starts_again_loses_no_time(self):
        videos = [(position % 5, frames, sound) for position, frames, sound in steady(40)]
        self.assertTrue(playback.goes_on(self.found(videos)))

    def test_a_video_that_stands_still_and_goes_on(self):
        videos = [(max(0, position - 0.75) if index > 10 else min(position, 1.75), frames, sound)
                  for index, (position, frames, sound) in enumerate(steady(40))]
        found = self.found(videos)
        self.assertGreater(found["time lost"], 0.5)
        self.assertFalse(playback.goes_on(found))

    def test_time_that_goes_on_without_sound_or_picture(self):
        for column, name in ((1, "longest without picture"), (2, "longest without sound")):
            videos = [list(item) for item in steady(40)]
            for item in videos[10:18]:
                item[column] = videos[10][column]
            found = self.found(videos)
            self.assertEqual(found[name], 2.0)
            self.assertFalse(playback.goes_on(found), name)

    def test_a_page_that_reports_no_counters_or_nothing_is_no_success(self):
        self.assertFalse(playback.goes_on(self.found([(position, None, None) for position, _, _ in steady(40)])))
        self.assertFalse(playback.goes_on(self.found([])))

    def test_a_pause_is_noticed(self):
        items = reports(*steady(40))
        items[5]["state"]["video"]["paused"] = True
        self.assertFalse(playback.goes_on(playback.measure(items)))


def inside(frame, point):
    return (0 <= point[0] - frame["x"] <= frame["width"]) and (0 <= point[1] - frame["y"] <= frame["height"])


class FakeMac:
    """A desktop and a test site in one, with a page that plays. `separate` is what the app really does."""

    origin = other_origin = "http://127.0.0.1:9999"

    def __init__(self, separate):
        self.separate, self.faults, self.options = separate, set(), ""
        self.now, self.position, self.frames = 100.0, 0.0, 0
        self.fullscreen = self.floats = self.hidden = self.page_exists = self.at_home = self.closed = False
        self.home_frame, self.front, self.field = dict(FRAME), PID, None
        self.log, self.page, self.reports = [], "", []
        self.pointer, self.closes = browser.center(VIDEO_FRAME), None
        self.moves_at_the_edge = 0
        self.active_until, self.controls_have_focus = 0.0, False
        self.has_own_controls = False

    # Time

    def monotonic(self):
        return self.now

    def sleep(self, seconds):
        end = self.now + max(seconds, 0.01)
        while self.now < end:
            step = min(0.25, end - self.now)
            self.now += step
            if not ("video stops" in self.faults and self.fullscreen):
                self.position += step
                self.frames += 1
            if self.closes and self.now >= self.closes:
                self.page_window_closes()
            self.report("state")

    def page_window_closes(self):
        self.closes, self.page_exists = None, "window stays" in self.faults
        if "video floats at the end" in self.faults:
            self.report("enterpictureinpicture")
            self.report("leavepictureinpicture")

    # The site

    def report(self, event):
        state = {"fullscreen": "player" if self.fullscreen else None, "hidden": self.hidden or self.at_home,
                 "pictureInPicture": self.floats, "userActive": self.now < self.active_until,
                 "innerWidth": 1024, "innerHeight": 768 if self.fullscreen else 600,
                 "video": {"time": self.position, "paused": self.at_home, "muted": self.options == "muted",
                           "frames": self.frames, "audioBytes": self.frames * 100}}
        if not self.closed:
            self.reports.append({"page": self.page, "event": event, "at": self.now, "received": self.now, "data": {},
                               "state": state})

    def events(self, page, event=None, since=0):
        return [item for item in self.reports if item["page"] == page and item["received"] >= since
                and event in (None, item["event"])]

    def wait(self, page, event, since=0, timeout=10):
        for _ in range(8):
            if found := self.events(page, event, since):
                return found[0]
            self.sleep(0.25)
        return None

    def state(self, page, timeout=5):
        self.sleep(0.25)
        return None if self.closed else self.reports[-1]["state"]

    # The desktop

    def screen(self):
        return SCREEN

    def visible_area(self):
        return FRAME

    def session(self):
        return {"frontmostPID": self.front, "frontmost": ""}

    def assert_no_modifiers(self, when):
        pass

    def window(self, number, frame, title="Player", layer=0):
        return {"id": number, "pid": PID, "owner": "Shaar", "layer": layer, "alpha": 1, "title": title,
                "frame": dict(frame)}

    def windows(self, pid=None):
        filling = self.window(PAGE_WINDOW if self.separate else HOME, SCREEN)
        shown = filling if self.fullscreen and not self.at_home else self.window(HOME, self.home_frame)
        return ([shown] + [self.window(TITLE_BAR, TITLE_BAR_FRAME, "")] * self.title_bar_is_shown()
                + [self.window(VIDEO_WINDOW, VIDEO_FRAME, own.VIDEO_TITLE, 3)] * self.floats)

    def title_bar_is_shown(self):
        """On macOS 27 only once the pointer has moved along the edge."""
        return self.fullscreen and self.moves_at_the_edge > 1 and "no title bar" not in self.faults

    def spaces(self):
        front = DESKTOP_SPACE
        if self.front != PID and "no other Space" not in self.faults:
            front = APP_SPACE
        elif self.fullscreen and not self.at_home:
            front = PAGE_SPACE
        return [{"id": number, "fullscreen": number != DESKTOP_SPACE, "inFront": number == front}
                for number in (DESKTOP_SPACE, PAGE_SPACE, APP_SPACE)]

    def call(self, name, *arguments):
        if name == "windows":
            page = [self.window(PAGE_WINDOW, SCREEN)] * self.page_exists
            old = [self.window(VIDEO_WINDOW, VIDEO_FRAME, own.VIDEO_TITLE, 3)] * ("old video fades" in self.faults)
            return [self.window(HOME, self.home_frame if self.separate else self.windows()[0]["frame"]), *page, *old]
        if name == "spaces":
            return self.spaces()
        if name == "keyboard-window":
            if "video takes the keyboard" in self.faults and self.floats:
                return self.window(VIDEO_WINDOW, VIDEO_FRAME, own.VIDEO_TITLE, 3)
            return {} if "no keyboard" in self.faults and not self.fullscreen else self.windows()[0]
        raise AssertionError(name)

    def tree(self, pid, depth=40, include_menu_bar=False):
        def controls(frame):
            return [{"value": own.PLACEHOLDER, "frame": frame}, {"title": own.EXIT, "frame": frame}]
        return {"children": [{"role": "AXWindow", "frame": frame, "children": controls(frame)}
                             for frame in (SCREEN, FRAME)]}

    def pixels(self, image, points):
        shaded = self.floats and inside(VIDEO_FRAME, self.pointer)
        return [UNDER_CONTROLS if shaded and inside(VIDEO_FRAME, point) else list(CLIP_COLOUR) for point in points]

    def screenshot(self, path):
        pass

    @contextlib.contextmanager
    def watch(self, pid, path, everywhere):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("", encoding="utf-8")
        self.log = []
        yield
        path.write_text("".join(json.dumps(item) + "\n" for item in self.log), encoding="utf-8")

    @contextlib.contextmanager
    def other_app(self, mode):
        self.go_to_other_app()
        yield mock.Mock()

    def go(self, fullscreen):
        if not fullscreen and "short floating video" in self.faults:
            self.log.append({**self.window(VIDEO_WINDOW, FRAME, own.VIDEO_TITLE, 3), "onScreen": True})
        if "old video fades" in self.faults:
            self.log.append({**self.window(VIDEO_WINDOW, FRAME, own.VIDEO_TITLE, 3), "alpha": 0.01, "onScreen": False})
        if self.at_home:
            self.sleep(0.5)  # macOS needs a moment until the page is in sight again.
        self.hidden = "hidden for a moment" in self.faults
        self.fullscreen, self.at_home = fullscreen, False
        self.page_exists = self.separate
        self.closes = None if fullscreen else self.now + CLOSING_SECONDS
        if not fullscreen and "smaller afterwards" in self.faults:
            self.home_frame["width"] -= 50
        if fullscreen and "browser window moves" in self.faults:
            self.home_frame["x"] += 40
        if not fullscreen and "page loads again" in self.faults:
            self.report("load")
        self.report("fullscreenchange")
        self.hidden = False
        self.sleep(0.25)

    def go_to_other_app(self):
        self.front = PID + 1
        if self.fullscreen:
            self.go(False)
            self.floats = True
            self.report("enterpictureinpicture")

    def come_back(self):
        self.front, self.floats = PID, False

    def float_or_close(self):
        """What a page's own request does: the video floats, and the fullscreen ends."""
        if "floating video refused" in self.faults:
            return self.report("floating video refused")
        if self.floats:
            self.floats = "floating video stays" in self.faults
            return self.report("leavepictureinpicture")
        if "no floating video" in self.faults:
            return None
        if "fullscreen stays" not in self.faults:
            self.go(False)
        self.floats = "floating video closes" not in self.faults
        return self.report("enterpictureinpicture")

    def pane(self, _, page):
        """The address of a page in Split View. Both panes are shown while no page fills the window."""
        lost = "pane is lost" in self.faults and page != self.page and any(
            item["event"] == "fullscreenchange" for item in self.reports)
        return None if lost else {"frame": FRAME}

    def swipe(self, direction):
        """The other app is on the right of everything, and a muted video never floats."""
        if direction == "right" and self.at_home:
            self.at_home = False
        elif direction == "right":
            self.go_to_other_app()
        elif self.front != PID:
            self.come_back()
        elif self.options == "muted":
            self.at_home = True
        elif self.fullscreen:
            self.go(False)

    def command(self, name, modifiers):
        if name == "w" and not self.separate:
            self.go(False)
            self.closed = True
        elif self.fullscreen:
            self.go(False)
            self.field = "" if name in "lt" else None
            if self.options == "asks-again":
                self.report("asks for fullscreen again")
        elif name == "f":
            self.home_frame, self.separate = dict(SCREEN), False

    def key(self, name, modifiers=""):
        if "cmd" in modifiers:
            self.command(name, modifiers)
        elif modifiers == "ctrl+fn":
            self.swipe(name)
        elif name == "escape" and self.fullscreen:
            self.go(False)
        elif name == "p" and self.options == "floats-itself":
            self.float_or_close()
        elif name == "a" and "no keys" not in self.faults and not self.window_menu_is_open():
            self.active_until = self.now + 5
            if not self.controls_have_focus:
                self.report("keydown")

    def window_menu_is_open(self):
        """macOS opens it while the pointer rests on the green button of the browser window."""
        return self.pointer == GREEN_BUTTON and not self.fullscreen

    def keys(self, names, modifiers, pause):
        """The first swipe shows the browser window. The second one often comes to nothing."""
        if "swipes do nothing" in self.faults:
            return
        self.log += [{**self.window(HOME, FRAME), "event": "window changed", "onScreen": True},
                     {"event": "Spaces", "time": self.now, "spaces": self.spaces()}]
        if "swipe back in time" not in self.faults:
            self.go(False)

    def type(self, text):
        self.field += text

    def hold_command(self, name):
        self.come_back() if self.front != PID else self.go_to_other_app()

    def move(self, x, y):
        self.moves_at_the_edge = self.moves_at_the_edge + 1 if y == 0 and (x, y) != self.pointer else 0
        self.pointer = x, y

    def click(self, x, y):
        """On the button of the video's own controls, or on one that ends the fullscreen."""
        if not self.title_bar_is_shown() or (x, y) == GREEN_BUTTON:
            self.active_until = self.now + 5
            self.go(not self.fullscreen)
            # The controls fade while the page is fullscreen, and take the focus with them.
            self.controls_have_focus = self.has_own_controls and not self.fullscreen
        self.pointer = x, y

    def click_page(self, page, name, host=None):
        clicked = self.now
        if name != "toggle":
            return clicked
        self.go(not self.fullscreen)
        if self.options == "asks-again" and not self.fullscreen:
            self.report("asks for fullscreen again")
            self.go(True)
        return clicked


@contextlib.contextmanager
def faked_browser(mac, setting):
    app = browser.Browser.__new__(browser.Browser)
    app.app, app.desktop, app.site, app.pid, app.window_id = "Shaar.app", mac, mac, PID, None
    app.hidden_settings = (own.SETTING,) if setting else ()
    with (mock.patch("time.sleep", mac.sleep), mock.patch("time.monotonic", mac.monotonic),
          contextlib.redirect_stdout(io.StringIO()), mock.patch.object(app, "click_page", mac.click_page)):
        yield app


class OwnWindowTests(unittest.TestCase):
    """One way in and out. Each fault has to fail exactly the check that is made for it."""

    def results(self, *faults, setting=True, separate=True):
        mac = FakeMac(separate)
        with tempfile.TemporaryDirectory() as directory, faked_browser(mac, setting) as app:
            found = evidence.Evidence(Path(directory))
            view = own.OwnWindowCase(app, found, own.DIV, "own window")
            mac.page = view.player.page
            own.playing(view)
            mac.faults = set(faults)
            if view.enter("Escape"):
                view.leave("Escape", lambda: own.WAYS["Escape"](view))
        return {item.name.removesuffix(" (Escape)"): item.status for item in found.checks}

    def failures(self, *faults, **options):
        return {name for name, status in self.results(*faults, **options).items() if status != evidence.PASS}

    def test_both_ways_pass_when_the_app_does_them(self):
        self.assertEqual(self.failures(), set())
        self.assertEqual(self.failures(setting=False, separate=False), set())

    def test_the_wrong_window_fails_with_and_without_the_setting(self):
        self.assertIn(own.OWN_WINDOW, self.failures(separate=False))
        self.assertIn(own.SAME_WINDOW, self.failures(setting=False))

    def test_each_fault_is_noticed(self):
        for fault, expected in (
                ("video stops", {own.GOES_ON, "the video keeps playing"}),
                ("window stays", {"the page's window is gone"}),
                ("hidden for a moment", {"the page is never told that it is hidden"}),
                ("short floating video", {"no video floats, not even for a moment"}),
                ("video floats at the end", {"no video floats, not even for a moment"}),
                ("old video fades", set()),
                ("page loads again", {"the page keeps its document"}),
                ("no keyboard", {"the browser window has the keyboard"}),
                ("no keys", {"the page gets the keys", "the page gets the keys afterwards"}),
                ("smaller afterwards", {"Escape restores the window"}),
                ("browser window moves",
                 {"the browser window keeps its size behind it", "Escape restores the window"})):
            with self.subTest(fault):
                self.assertEqual(self.failures(fault), expected)


class EveryCaseTests(unittest.TestCase):
    """Every case passes on a faked Mac whose app does what is expected of it."""

    def run_case(self, action, setting, *faults):
        mac = FakeMac(setting)
        mac.faults = set(faults)

        def open_player(app, place):
            mac.page, mac.options = place.video.page, place.player.options
            mac.has_own_controls = place.player.target == "video"

        with (tempfile.TemporaryDirectory() as directory, faked_browser(mac, setting) as app,
              mock.patch("subprocess.run"),
              mock.patch.multiple(own, open_player=open_player, open_editor_behind=mock.DEFAULT,
                                  pane_address=mac.pane),
              mock.patch("scenarios.fullscreen_rounds.open_player", open_player),
              mock.patch.multiple(app, open=mock.DEFAULT, open_window=mock.DEFAULT, start_clean=mock.DEFAULT,
                                  bring_to_front=mock.DEFAULT, box=lambda *_: FRAME, running=lambda: PID,
                                  origin=lambda page, point: None if "no mouse" in mac.faults else point,
                                  address_field_opens=lambda: True,
                                  launch=lambda: setattr(app, "window_id", None), quit=lambda: not mac.go(False),
                                  element=lambda _: None if mac.field is None else {"value": mac.field})):
            found = evidence.Evidence(Path(directory))
            own.run_cases(app, found, {"case": own.with_new_profile(action)})
        return {item.name: item.detail for item in found.checks if item.status != evidence.PASS}, len(found.checks)

    def test_every_case(self):
        for setting, cases in ((False, own.OFF), (True, own.ON)):
            for name, action in cases.items():
                with self.subTest(name, setting=setting):
                    failures, checks = self.run_case(action, setting)
                    # The faked Mac ignores the second swipe.
                    late = {"the page stays fullscreen"} if name == "two quick swipes" else set()
                    self.assertEqual(set(failures), late, failures)
                    self.assertGreater(checks, 3)

    def test_each_fault_of_a_page_that_floats_its_video(self):
        opens = "the page opens a floating video"
        for fault, expected in (("floating video refused", {opens}), ("no floating video", {opens}),
                                ("fullscreen stays", {"the page is no longer fullscreen"}),
                                ("floating video closes", {"one video floats and stays"}),
                                ("floating video stays", {"the page can close it again"})):
            for setting in (False, True):
                with self.subTest(fault, setting=setting):
                    failures, _ = self.run_case(own.page_that_floats_its_video, setting, fault)
                    self.assertLessEqual(expected, set(failures))

    def test_split_view_that_does_not_come_back(self):
        for setting, cases in ((False, own.OFF), (True, own.ON)):
            with self.subTest(setting=setting):
                failures, _ = self.run_case(cases["Split View"], setting, "pane is lost")
                self.assertIn("both panes are where they were (Escape)", failures)


    def test_the_playback_is_measured_for_at_least_one_span(self):
        mac, found = FakeMac(True), mock.Mock()
        with faked_browser(mac, True) as app:
            view = own.OwnWindowCase(app, found, own.DIV, "own window")
            mac.page, view.plays_since = view.player.page, mac.now
            view.check_playback("the button")
        measured = found.check.call_args.args[-1]
        self.assertGreaterEqual(measured["seconds"], playback.SPAN - 0.5)

    def test_a_page_in_split_view_that_gets_no_mouse(self):
        failures, _ = self.run_case(own.ON["Split View"], True, "no mouse")
        self.assertEqual(set(failures), {f"the page notices the mouse over its pane ({name})"
                                         for name in ("player", "page beside it")})
        found = json.loads(failures["the page notices the mouse over its pane (player)"])
        self.assertEqual(found["player"], {
            "focused": None, "focus": None, "hidden": False, "fullscreen": None, "userActive": False,
            "mouse moves": 0})

    def test_a_key_that_does_not_reach_the_controls_of_the_video(self):
        for setting, cases in ((False, own.OFF), (True, own.ON)):
            with self.subTest(setting=setting):
                failures, _ = self.run_case(cases["native controls"], setting, "no keys")
                self.assertIn("the page gets the keys afterwards (the site's button)", failures)

    def test_a_floating_video_that_takes_the_keyboard(self):
        failures, _ = self.run_case(own.ON["swipe to an open app"], True, "video takes the keyboard")
        self.assertEqual(set(failures), {f"the floating video does not take the keyboard (round {number})"
                                         for number in range(1, own.DEPARTURE_ROUNDS + 1)})

    def test_two_swipes_count_only_when_the_page_was_left(self):
        for fault, fullscreen in (("swipe back in time", None), ("swipes do nothing", True), ("", False)):
            with self.subTest(fault):
                failures, _ = self.run_case(own.two_quick_swipes, True, fault)
                tried = json.loads(failures.get("the page stays fullscreen", "{}"))
                self.assertEqual([item["page is fullscreen"] for item in tried.values()],
                                 [] if fullscreen is None else [fullscreen] * len(own.SWIPE_PAUSES))

    def test_a_swipe_to_an_app_that_has_no_space_says_nothing(self):
        with self.assertRaisesRegex(own.DesktopError, "no Space of its own"):
            self.run_action("another Space", "no other Space")

    def test_a_missing_title_bar_is_named(self):
        with self.assertRaisesRegex(browser.BrowserError, "shows no title bar"):
            self.run_action("site player", "no title bar")

    def run_action(self, name, *faults):
        """The error itself, which `run_cases` would turn into a line of the report."""
        def raising(app, found, cases):
            for name, action in cases.items():
                action(own.Case(app, found, name))

        with mock.patch.object(own, "run_cases", raising):
            self.run_case(own.ON[name], True, *faults)


class ScenarioTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.evidence = evidence.Evidence(Path(directory.name))

    def run_scenario(self, knows_setting):
        """The names of the cases of all three files, with the hidden settings that each of them had."""
        seen = []

        def run_cases(app, evidence, cases):
            seen.extend((name, app.hidden_settings) for name in cases)

        with mock.patch.object(own, "run_cases", run_cases), contextlib.redirect_stdout(io.StringIO()):
            for scenario in (own, own_window_departures, own_window_rounds):
                app = mock.MagicMock(hidden_settings=())  # Each job starts its own app.
                app.knows_setting.return_value = knows_setting
                scenario.run(app, self.evidence)
        self.assertEqual(len(seen), len(dict(seen)), "a case runs in two files")
        return dict(seen)

    def test_only_the_second_group_has_the_setting(self):
        seen = self.run_scenario(True)
        self.assertEqual({name for name, settings in seen.items() if not settings},
                         {f"setting off, {name}" for name in own.OFF})
        self.assertEqual({name for name, settings in seen.items() if settings == (own.SETTING,)},
                         {f"own window, {name}" for name in own.ON})

    def test_a_build_without_the_setting_is_not_tested(self):
        seen = self.run_scenario(False)
        self.assertEqual(set(seen), {f"setting off, {name}" for name in own.OFF})
        self.assertEqual([(item.case, item.name, item.status) for item in self.evidence.checks],
                         [(label, own.OWN_WINDOW, evidence.NOT_TESTED)
                          for label in ("own window", "own window departures", "own window rounds")])

    def test_after_a_failure_the_next_way_starts_again(self):
        case, views = mock.MagicMock(evidence=self.evidence), []

        def started(*_):
            view = mock.MagicMock()
            view.leave.side_effect = lambda label, _: self.evidence.check("x", label, label != "Command-W")
            views.append(view)
            return view

        with mock.patch.object(own, "started", started), contextlib.redirect_stdout(io.StringIO()):
            own.ways_out(own.DIV, ("Escape", "Command-W", "the green button"), "", case)
        self.assertEqual([[call.args[0] for call in view.enter.call_args_list] for view in views],
                         [["Escape", "Command-W"], ["the green button"]])
        case.browser.start_clean.assert_called_once_with()

    def asked(self, *events):
        view = mock.MagicMock()
        view.site.events.side_effect = lambda _, event, since: [{"data": {}}] * events.count(event)
        return own.check_that_it_asked(view, 0), view.not_tested.called

    def test_a_request_that_the_browser_refused_says_nothing(self):
        asks, refused = "asks for fullscreen again", "fullscreen refused"
        self.assertEqual([self.asked(asks)[1], self.asked(asks, refused)[1], self.asked()[1]], [False, True, True])

    def test_a_request_that_the_app_turned_down_counts(self):
        """The app ends the fullscreen, the page asks once more, and only that is refused by the browser."""
        asks, refused = "asks for fullscreen again", "fullscreen refused"
        self.assertFalse(self.asked(asks, asks, refused)[1])

    def test_a_control_is_looked_for_in_one_window_only(self):
        button = {"role": "AXButton", "title": own.EXIT}
        windows = [{"role": "AXWindow", "frame": frame, "children": [{**button, "frame": frame}]}
                   for frame in (SCREEN, FRAME)]
        app = mock.MagicMock()
        app.desktop.tree.return_value = {"children": windows}
        self.assertEqual(own.text_in_window(app, FRAME, own.EXIT)["frame"], FRAME)
        self.assertIsNone(own.text_in_window(app, FRAME, own.PLACEHOLDER))

    def test_a_departure_that_macos_refuses_is_an_error(self):
        app = mock.MagicMock(pid=PID)
        app.desktop.session.return_value = {"frontmostPID": PID}
        with mock.patch("desktop.time.sleep"), mock.patch.object(own, "wait_until", lambda ask, _: ask()):
            for leave in (own.command_tab, own.swipe_to_open_app):
                with self.assertRaises(own.DesktopError), leave(app):
                    self.fail("the round went on")


class SettingTests(unittest.TestCase):
    def test_a_new_profile_switches_the_hidden_settings_on(self):
        app = browser.Browser.__new__(browser.Browser)
        app.info, app.hidden_settings = {"CFBundleIdentifier": "org.example.app"}, (own.SETTING,)
        with (mock.patch.dict("os.environ", GITHUB_ACTIONS="true"), mock.patch.object(app, "running", return_value=0),
              mock.patch.object(app, "data_directories", return_value=[]), mock.patch("subprocess.run") as command):
            app.reset_profile()
        self.assertEqual([call.args[0] for call in command.call_args_list], [
            ["defaults", "delete", "org.example.app"],
            ["defaults", "write", "org.example.app", own.SETTING, "-bool", "YES"],
            ["defaults", "write", "org.example.app", "SUEnableAutomaticChecks", "-bool", "NO"]])

    def test_a_build_is_asked_for_the_setting(self):
        with tempfile.TemporaryDirectory() as directory:
            app = browser.Browser.__new__(browser.Browser)
            app.app, app.info = Path(directory), {"CFBundleExecutable": "App"}
            program = app.app / "Contents/MacOS/App"
            program.parent.mkdir(parents=True)
            for content, expected in ((b"\0separateFullscreenWindow\0", True), (b"\0other\0", False)):
                program.write_bytes(content)
                self.assertEqual(app.knows_setting(own.SETTING), expected)



class RunCommandRetryTests(unittest.TestCase):
    def _run(self, player, outcomes, *, field_opens=True):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        ev = evidence.Evidence(Path(directory.name))
        app = mock.Mock()
        app.window.return_value = {"frame": FRAME}
        field_state = {"open": False, "value": ""}

        def element(name):
            if name == "command-search" and field_state["open"]:
                return {"value": field_state["value"]}
            return None

        def key(name, modifiers=""):
            if modifiers == "cmd" and name in ("l", "t"):
                field_state["open"] = field_opens
                field_state["value"] = ""
            elif name == "escape":
                field_state["open"] = False
                field_state["value"] = ""

        def type_text(text):
            if field_state["open"]:
                field_state["value"] += text

        app.element.side_effect = element
        app.desktop.key.side_effect = key
        app.desktop.type.side_effect = type_text

        case = mock.MagicMock(browser=app, desktop=app.desktop, evidence=ev, name="cmd-case")
        case.check.side_effect = lambda name, passed, detail="": ev.check("cmd-case", name, passed, detail)
        case.save.side_effect = lambda name, value: ev.save("cmd-case", name, value)
        case.path.side_effect = lambda name: ev.path("cmd-case", name)

        view = mock.MagicMock(home=HOME, player=player)
        view.enter.return_value = True
        view.is_fullscreen.return_value = False
        view.restored.return_value = True
        view.check.side_effect = lambda name, passed, detail="": ev.check("cmd-case", name, passed, detail)
        view.not_tested.side_effect = lambda name, detail="": ev.not_tested("cmd-case", name, detail)

        attempt_index = {"value": -1}

        def enter_side_effect(label):
            attempt_index["value"] += 1
            return True

        view.enter.side_effect = enter_side_effect

        def events(_, event, since=0):
            asked_n, refused_n = outcomes[attempt_index["value"]]
            if event == "asks for fullscreen again":
                return [{"data": {}}] * asked_n
            if event == "fullscreen refused":
                return [{"data": {"message": "no activation"}}] * refused_n
            return []

        view.site.events.side_effect = events

        with (mock.patch.object(own, "started", return_value=view),
              mock.patch.object(own, "HOLD_SECONDS", 0),
              mock.patch("time.sleep"),
              contextlib.redirect_stdout(io.StringIO())):
            own.run_command(player, "l", case)
        return ev, view, app, ev.path("cmd-case", "command-retries.json")

    def test_asks_again_retries_on_missed_activation_and_stops_on_success(self):
        ev, view, app, retries_file = self._run(own.ASKS_AGAIN, [(1, 1), (1, 0), (1, 0)])
        self.assertEqual([call.args[0] for call in view.enter.call_args_list], ["Command-L", "Command-L (try 2)"])
        escapes = [call for call in app.desktop.key.call_args_list if call.args == ("escape",)]
        self.assertEqual(len(escapes), 1)
        names = [item.name for item in ev.checks]
        self.assertEqual(len(names), len(set(names)), f"duplicate checks emitted: {names}")
        self.assertEqual(names, [
            "Command-L opens the address field",
            "Command-L ends the fullscreen",
            "Command-L leaves the browser window as it was",
            "typing goes to the field after Command-L",
            "the page asked for fullscreen again in between",
        ])
        self.assertTrue(all(item.status == evidence.PASS for item in ev.checks))
        self.assertTrue(retries_file.is_file())
        saved = json.loads(retries_file.read_text(encoding="utf-8"))
        self.assertEqual(len(saved), 1)
        self.assertEqual(saved[0]["attempt"], 1)
        self.assertEqual(saved[0]["asked"], 1)

    def test_asks_again_falls_back_to_not_tested_after_three_misses(self):
        ev, view, app, retries_file = self._run(own.ASKS_AGAIN, [(1, 1), (0, 0), (1, 1)])
        self.assertEqual([call.args[0] for call in view.enter.call_args_list],
                         ["Command-L", "Command-L (try 2)", "Command-L (try 3)"])
        escapes = [call for call in app.desktop.key.call_args_list if call.args == ("escape",)]
        self.assertEqual(len(escapes), 2)
        names = [item.name for item in ev.checks]
        self.assertEqual(len(names), len(set(names)), f"duplicate checks emitted: {names}")
        statuses = {item.name: item.status for item in ev.checks}
        self.assertEqual(statuses["the page asked for fullscreen again in between"], evidence.NOT_TESTED)
        self.assertEqual(statuses["Command-L opens the address field"], evidence.PASS)
        self.assertTrue(retries_file.is_file())
        saved = json.loads(retries_file.read_text(encoding="utf-8"))
        self.assertEqual([entry["attempt"] for entry in saved], [1, 2])

    def test_asks_again_without_miss_writes_no_retries_file(self):
        ev, view, app, retries_file = self._run(own.ASKS_AGAIN, [(1, 0)])
        self.assertEqual([call.args[0] for call in view.enter.call_args_list], ["Command-L"])
        self.assertFalse(retries_file.exists())
        self.assertTrue(all(item.status == evidence.PASS for item in ev.checks))

    def test_plain_command_does_not_retry(self):
        ev, view, app, retries_file = self._run(own.DIV, [(0, 0)])
        self.assertEqual([call.args[0] for call in view.enter.call_args_list], ["Command-L"])
        self.assertFalse(retries_file.exists())
        self.assertEqual(len(ev.checks), 4)
        self.assertTrue(all(item.status == evidence.PASS for item in ev.checks))

    def test_asks_again_does_not_retry_when_an_app_check_fails(self):
        with mock.patch.object(own, "wait_until", lambda ask, *_: ask()):
            ev, view, app, retries_file = self._run(own.ASKS_AGAIN, [(1, 1), (1, 0)], field_opens=False)
        self.assertEqual([call.args[0] for call in view.enter.call_args_list], ["Command-L"])
        self.assertFalse(retries_file.exists())
        statuses = {item.name: item.status for item in ev.checks}
        self.assertEqual(statuses["Command-L opens the address field"], evidence.FAIL)
        self.assertEqual(statuses["the page asked for fullscreen again in between"], evidence.NOT_TESTED)

if __name__ == "__main__":
    unittest.main()
