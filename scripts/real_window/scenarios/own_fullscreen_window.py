# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page in fullscreen gets a window of its own, and the browser window stays as it was (#4094).

The app does this only with a hidden setting, which is off. Every case therefore belongs to one of two groups:
"setting off" must do what the app does today, and "own window" has the setting on. Both use the checks of the
"fullscreen" scenario and measure whether sound and picture go on. `fullscreen_rounds` and `departures` cover
more of today's way.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from functools import partial
import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, same_frame, wait_until, walk
from evidence import FAIL, Evidence
from playback import goes_on, measure
from scenarios.departures import VIDEO, Departure, another_space, open_again, open_editor_behind
from scenarios.finder_drops import pane_address
from scenarios.fullscreen import FullscreenCase, Player
from scenarios.fullscreen_rounds import CROSS_ORIGIN, DIV, Place, Rounds, open_player
from space_order import VIDEO_TITLE, is_shown, read_log
from steps import Case, run_cases, with_new_profile


SETTING = "separateFullscreenWindow"
OWN_WINDOW = "the page has a window of its own"
SAME_WINDOW = "the page stays in the browser window"
GOES_ON = "sound and picture go on all the time"
NATIVE = Player("native-controls", target="video")
MUTED = Player("muted", options="muted")
ASKS_AGAIN = Player("asks-again", options="asks-again")
FLOATS_ITSELF = Player("floats-itself", options="floats-itself")
PLACEHOLDER, EXIT = "This page is in full screen", "Exit Full Screen"
MINI = "cmd+alt"
SWIPE, EXIT_BUTTON = "a swipe to the browser window", "the button in the browser window"
# On these ways out the page can be out of sight for a moment, or was before.
OUT_OF_SIGHT = (SWIPE, EXIT_BUTTON)
DEPARTURE_ROUNDS = 3
HOLD_SECONDS = 3
ACTIVATION_SECONDS = 6  # A page may ask for fullscreen for five seconds after a click or a key.


def swipe(browser: Browser, direction: str) -> None:
    """The keyboard shortcut for the next Space, which does what a swipe does."""
    browser.desktop.key(direction, "ctrl+fn")


def node_in_window(browser: Browser, frame: dict, **wanted: str) -> dict | None:
    """An element of the window with this frame. The page's window has controls with the same names."""
    windows = [node for node in browser.desktop.tree(browser.pid).get("children", [])
               if node.get("role") == "AXWindow" and "frame" in node and same_frame(node["frame"], frame, tolerance=6)]
    return next((node for window in windows for node in walk(window) if "frame" in node
                 and all(node.get(key) == value for key, value in wanted.items())), None)


def text_in_window(browser: Browser, frame: dict, text: str) -> dict | None:
    found = (node_in_window(browser, frame, **{key: text}) for key in ("value", "label", "title"))
    return next(filter(None, found), None)


class OwnWindowCase(FullscreenCase):
    """The checks of website fullscreen, in whichever window the page is, and what is around that window."""

    def __init__(self, browser: Browser, evidence: Evidence, player: Player, name: str = ""):
        super().__init__(browser, evidence, player, name)
        self.separate = SETTING in browser.hidden_settings
        self.home = self.page_window = 0
        self.since = 0.0

    def start_video(self) -> bool:
        plays = super().start_video()
        self.home = self.browser.window()["id"]
        return plays

    def enter(self, label: str) -> bool:
        self.browser.window_id = self.home
        self.since = time.monotonic()
        return super().enter(label)

    def check_presentation(self, label: str, image, state: dict | None) -> None:
        self.browser.window_id = None  # The largest one, which fills the screen.
        window = self.browser.window() or {"id": 0}
        self.page_window = self.browser.window_id = window["id"]
        self.check(f"{OWN_WINDOW if self.separate else SAME_WINDOW} ({label})",
                   (self.page_window != self.home) == self.separate,
                   {"browser window": self.home, "page's window": self.page_window})
        if self.separate:
            self.check(f"the browser window keeps its size behind it ({label})", self.home_is_unchanged(),
                       {"before": self.before, "now": self.any_window(self.home)})
        super().check_presentation(label, image, state)
        self.check(f"the page gets the keys ({label})", self.page_gets_keys())

    def any_window(self, number: int) -> dict | None:
        return next((item for item in self.browser.all_windows() if item["id"] == number), None)

    def home_is_unchanged(self) -> bool:
        window = self.any_window(self.home)
        return bool(window and same_frame(window["frame"], self.before))

    def is_on_screen(self, number: int) -> bool:
        return any(item["id"] == number for item in self.browser.ordinary_windows())

    def page_gets_keys(self) -> bool:
        started = time.monotonic()
        self.desktop.key("a")
        return bool(self.site.wait(self.player.page, "keydown", since=started, timeout=3))

    def is_fullscreen(self) -> bool:
        return bool((self.site.state(self.player.page) or {}).get("fullscreen"))

    def reports(self, *events: str) -> list[dict]:
        """What the page said about these events since it was asked to go fullscreen."""
        return [item for item in self.site.events(self.player.page, since=self.since) if item["event"] in events]

    @contextlib.contextmanager
    def no_floating_video(self, label: str) -> Iterator[None]:
        """Looks sixty times a second, because a video can float for a moment only."""
        started = time.monotonic()
        log = self.path(f"{self.shots:02}-{label}-macos.jsonl")
        with self.desktop.watch(self.browser.pid, log, everywhere=True):
            yield
        windows = [item for item in read_log(log.read_text(encoding="utf-8"))
                   if item.get("title") == VIDEO_TITLE and is_shown(item)]
        asked = self.site.events(self.player.page, "enterpictureinpicture", since=started)
        self.check(f"no video floats, not even for a moment ({label})", not windows and not asked,
                   {"windows": windows[:3], "page": len(asked)})

    def leave(self, label: str, action: Callable) -> None:
        def act() -> None:
            action()
            self.browser.window_id = self.home

        with self.no_floating_video(label):
            super().leave(label, act)
        self.check_back(label)

    def check_back(self, label: str) -> None:
        """The page is in the browser window as before, and nothing is left of its fullscreen."""
        self.check(f"the browser window has the keyboard ({label})", wait_until(self.browser.has_keyboard, 4),
                   {"frontmost": self.desktop.session()["frontmost"], "keyboard": self.browser.keyboard_window()})
        self.check(f"the page gets the keys afterwards ({label})", self.page_gets_keys())
        self.check(f"the page keeps its document ({label})", not self.reports("load", "pagehide"))
        if self.separate:
            self.check_window_gone(label)
            if label not in OUT_OF_SIGHT:
                self.check_never_hidden(label)
        self.check_playback(label)

    def check_window_gone(self, label: str) -> None:
        gone = wait_until(lambda: self.page_window == self.home or not self.any_window(self.page_window), 5)
        self.check(f"the page's window is gone ({label})", gone, self.any_window(self.page_window))

    def check_never_hidden(self, label: str) -> None:
        hidden = [item["event"] for item in self.site.events(self.player.page, since=self.since)
                  if item["state"]["hidden"]]
        self.check(f"the page is never told that it is hidden ({label})", not hidden, hidden[:5])

    def check_playback(self, label: str) -> None:
        found = measure(self.site.events(self.player.page, since=self.since))
        self.check(f"{GOES_ON} ({label})", goes_on(found), found)


def started(case: Case, player: Player, modifiers: str = "") -> OwnWindowCase:
    """A player that plays, in the first window or in a new one that these modifiers open with N."""
    place = Place(case.name, player, modifiers)
    open_player(case.browser, place)
    return playing(OwnWindowCase(case.browser, case.evidence, place.video, case.name))


def playing(view: OwnWindowCase) -> OwnWindowCase:
    if not view.start_video():
        raise BrowserError("The video does not play")
    return view


# Ways out of fullscreen


def press_green_button(view: OwnWindowCase) -> None:
    """The title bar comes down when the pointer is at the top edge."""
    view.desktop.move(view.screen["width"] / 2, 0)
    button = wait_until(lambda: node_in_window(view.browser, view.screen, subrole="AXFullScreenButton"), 4)
    if not button:
        raise BrowserError("The fullscreen window shows no green button")
    time.sleep(1)  # The title bar still moves.
    button = node_in_window(view.browser, view.screen, subrole="AXFullScreenButton") or button
    view.desktop.click(*center(button["frame"]))


ESCAPE, SITE_BUTTON = "Escape", "the site's button"
WAYS: dict[str, Callable[[OwnWindowCase], object]] = {
    ESCAPE: lambda view: view.desktop.key("escape"),
    SITE_BUTTON: lambda view: view.press_fullscreen_button(),
    "Command-W": lambda view: view.desktop.key("w", "cmd"),
    "Shift-Command-W": lambda view: view.desktop.key("w", "cmd+shift"),
    "Control-Command-F": lambda view: view.desktop.key("f", "cmd+ctrl"),
    SWIPE: lambda view: swipe(view.browser, "left"),
    # The last one, because the case ends when macOS shows no title bar.
    "the green button": press_green_button,
}


def ways_out(player: Player, ways: tuple[str, ...], modifiers: str, case: Case) -> None:
    """Enters and leaves in each way. After a failure the next way starts with a new profile."""
    view = None
    for label in ways:
        first = len(case.evidence.checks)
        view = view or started(case, player, modifiers)
        if view.enter(label):
            view.leave(label, partial(WAYS[label], view))
        if any(item.status == FAIL for item in case.evidence.checks[first:]):
            case.browser.start_clean()
            view = None


def command_w_closes_the_tab(case: Case) -> None:
    view = started(case, DIV)
    if view.enter("Command-W"):
        case.desktop.key("w", "cmd")
        case.browser.window_id = view.home
        restored = wait_until(view.restored, 6, interval=0.25)
        case.check("Command-W closes the tab", not case.site.state(view.player.page, 3))
        case.check("Command-W restores the window", restored, case.browser.window())


# Departures


def require_departure(browser: Browser) -> None:
    if not wait_until(lambda: browser.desktop.session()["frontmostPID"] != browser.pid, 5):
        raise DesktopError("macOS did not go to the other app, so nothing can be said about the video")


@contextlib.contextmanager
def command_tab(browser: Browser) -> Iterator[Callable]:
    browser.desktop.hold_command("tab")
    require_departure(browser)
    yield lambda: browser.desktop.hold_command("tab")


@contextlib.contextmanager
def swipe_to_open_app(browser: Browser) -> Iterator[Callable]:
    swipe(browser, "right")
    require_departure(browser)
    yield lambda: swipe(browser, "left")


class OwnWindowDeparture(Departure):
    view_type = OwnWindowCase

    def check_away(self, label: str, since: float, leaving: str = "leaving") -> None:
        self.browser.window_id = self.view.home
        super().check_away(label, since, leaving)
        opened = self.browser.site.events(self.player.page, "enterpictureinpicture", since=since)
        self.view.check(f"the video floats once ({label})", len(opened) == 1, self.events(since))

    def leave_and_return(self, number: int, leave: Callable) -> None:
        super().leave_and_return(number, leave)
        label = f"round {number}"
        self.view.check(f"the page is no longer fullscreen ({label})", not self.view.is_fullscreen())
        self.view.check(f"the page keeps its document ({label})", not self.view.reports("load", "pagehide"))
        if self.view.separate:
            self.view.check_window_gone(label)
        self.view.check_playback(label)


def departures(leave: Callable, modifiers: str, case: Case) -> None:
    """The page is fullscreen at the start of each round."""
    place = Place(case.name, VIDEO, modifiers)
    departure = OwnWindowDeparture(case.browser, case.evidence, case.name, place.video, True)
    if leave is command_tab:
        open_editor_behind(case.browser)
    open_player(case.browser, place)
    playing(departure.view)
    for number in range(1, DEPARTURE_ROUNDS + 1):
        departure.round(number, leave)


def departures_to_open_app(case: Case) -> None:
    with case.desktop.other_app("space"):
        swipe(case.browser, "left")
        time.sleep(2)
        open_again(case.browser)
        departures(swipe_to_open_app, "", case)


# Everything else


def page_without_floating_video(case: Case) -> None:
    """A muted video never floats, so its page stays fullscreen while the user looks at the browser window."""
    view = started(case, MUTED)
    if not view.enter("before the swipe"):
        return
    swipe(case.browser, "left")
    time.sleep(HOLD_SECONDS)
    case.check("the page stays fullscreen in its own Space", view.is_fullscreen() and view.is_on_screen(view.home))
    case.look("browser-window")
    case.check("the browser window says where the page is", text_in_window(case.browser, view.before, PLACEHOLDER))
    swipe(case.browser, "right")
    shown = wait_until(lambda: view.is_on_screen(view.page_window), 5)
    time.sleep(1)
    case.check("a swipe back shows the page, which still plays", shown and view.is_fullscreen() and view.playing(),
               view.video())
    swipe(case.browser, "left")
    time.sleep(2)
    button = text_in_window(case.browser, view.before, EXIT)
    if not button:
        raise BrowserError("The browser window has no button to end the fullscreen")
    view.since = time.monotonic()  # The page was out of sight until now.
    view.leave(EXIT_BUTTON, lambda: case.desktop.click(*center(button["frame"])))


def two_quick_swipes(case: Case) -> None:
    """Away and back before macOS has settled. The hosted Mac decides whether the second swipe is early enough."""
    view, name = started(case, DIV), "the page stays fullscreen"
    if not view.enter("before the swipes"):
        return
    with view.no_floating_video("two quick swipes"):
        swipe(case.browser, "left")
        swipe(case.browser, "right")
        time.sleep(HOLD_SECONDS)
    case.look("after-two-swipes")
    stayed = view.is_fullscreen()
    if stayed:
        case.check(name, True)
    else:
        case.not_tested(name, "the page was back in the browser window before the second swipe")
    case.check("the user sees the page", view.is_on_screen(view.page_window if stayed else view.home))
    view.check_playback("two quick swipes")


def run_command(player: Player, key: str, case: Case) -> None:
    """A command of the browser window ends the fullscreen first. It must not be lost or run twice."""
    view, name = started(case, player), f"Command-{key.upper()}"
    if not view.enter(name):
        return
    if player.options == "asks-again":
        case.browser.click_page(view.player.page, "clip")  # Now the browser lets the page ask.
    pressed = time.monotonic()
    case.desktop.key(key, "cmd")
    case.browser.window_id = view.home
    field = wait_until(lambda: case.browser.element("command-search"), 6)
    time.sleep(HOLD_SECONDS)
    case.look("command")
    case.check(f"{name} opens the address field", field and case.browser.element("command-search"))
    case.check(f"{name} ends the fullscreen", not view.is_fullscreen())
    case.check(f"{name} leaves the browser window as it was", view.restored(), case.browser.window())
    case.desktop.type("abc")
    typed = wait_until(lambda: (case.browser.element("command-search") or {}).get("value", "").startswith("abc"), 3)
    case.check(f"typing goes to the field after {name}", typed, case.browser.element("command-search"))
    if player.options == "asks-again":
        check_that_it_asked(view, pressed)


def check_that_it_asked(view: OwnWindowCase, since: float) -> bool:
    """Without a second request that reaches the app, the case says nothing about it."""
    name = "the page asked for fullscreen again in between"
    asked = view.site.events(view.player.page, "asks for fullscreen again", since=since)
    refused = view.site.events(view.player.page, "fullscreen refused", since=since)
    if asked and not refused:
        return view.check(name, True)
    view.not_tested(name, {"asked": len(asked), "refused by the browser": [item["data"] for item in refused]})
    return False


def page_that_asks_again(case: Case) -> None:
    """The site's button leaves fullscreen, and the page asks for it again at once."""
    view = started(case, ASKS_AGAIN)
    if not view.enter("first"):
        return
    pressed = view.press_fullscreen_button()
    view.site.wait(view.player.page, "asks for fullscreen again", since=pressed, timeout=8)
    wait_until(view.is_fullscreen, 8)
    time.sleep(HOLD_SECONDS)
    if not check_that_it_asked(view, pressed):
        return
    if not case.check("the page is fullscreen again", view.is_fullscreen()):
        return
    view.check_presentation("again", view.shoot("again"), view.site.state(view.player.page))
    time.sleep(ACTIVATION_SECONDS)
    view.leave(ESCAPE, partial(WAYS[ESCAPE], view))


def two_windows(ways: tuple[str, ...], case: Case) -> None:
    """The fullscreen of the second window leaves the first one alone."""
    browser, page = case.browser, "first-window"
    browser.open(f"/plain.html?name={page}", page)
    first = browser.window()
    browser.open_window("cmd")
    place = Place(case.name, DIV)
    open_player(browser, place)
    view, begun = playing(OwnWindowCase(browser, case.evidence, place.video, case.name)), time.monotonic()
    for label in ways:
        if view.enter(label):
            view.leave(label, partial(WAYS[label], view))
        now = view.any_window(first["id"])
        case.check(f"the first window keeps its place ({label})", now and same_frame(now["frame"], first["frame"]),
                   {"before": first["frame"], "after": now})
    changed = [item["event"] for item in case.site.events(page, since=begun)
               if item["event"] in ("load", "pagehide", "resize", "fullscreenchange")]
    case.check("the page in the first window notices nothing", not changed, changed)


def pane_frames(case: Case, pages: tuple[str, ...]) -> list[dict]:
    """Where the address of each page is, one for each pane. Without Split View only one page has an address."""
    found = (pane_address(case, page) for page in pages)
    return [node["frame"] for node in found if node and "frame" in node]


def split_view(ways: tuple[str, ...], case: Case) -> None:
    """The page comes back to its own pane, and the page beside it stays as it was."""
    browser, beside = case.browser, "page-beside"
    browser.open(f"/plain.html?name={beside}", beside)
    place = Place(case.name, DIV)
    open_player(browser, place)
    pages = (beside, place.video.page)
    case.desktop.key("=", "ctrl+shift")
    if not wait_until(lambda: len(pane_frames(case, pages)) == 2, 8):
        raise BrowserError("Split View does not show both pages")
    time.sleep(1)
    view = playing(OwnWindowCase(browser, case.evidence, place.video, case.name))
    panes, begun = pane_frames(case, pages), time.monotonic()

    def panes_are_back() -> bool:
        now = pane_frames(case, pages)
        return len(now) == 2 and all(map(same_frame, now, panes))

    for label in ways:
        if view.enter(label):
            view.leave(label, partial(WAYS[label], view))
        case.check(f"both panes are where they were ({label})", wait_until(panes_are_back, 5),
                   {"before": panes, "after": pane_frames(case, pages)})
    # Without the setting the other pane makes room for the fullscreen page, so its size may change.
    noticed = ("load", "pagehide", "resize") if view.separate else ("load", "pagehide")
    changed = [item["event"] for item in case.site.events(beside, since=begun) if item["event"] in noticed]
    case.check("the page in the other pane notices nothing", not changed, changed)


def page_that_floats_its_video(case: Case) -> None:
    """The page opens a floating video itself. The engine ends the fullscreen of a video that floats."""
    view, name = started(case, FLOATS_ITSELF), "the page's own floating video"
    if not view.enter(name):
        return
    case.desktop.key("p")
    opened = view.site.wait(view.player.page, "enterpictureinpicture", since=view.since, timeout=5)
    refused = view.site.events(view.player.page, "floating video refused", since=view.since)
    if refused:
        case.not_tested("the page opens a floating video", [item["data"] for item in refused])
        return
    if not case.check("the page opens a floating video", opened):
        return
    case.browser.window_id = view.home
    case.check("the page is no longer fullscreen", wait_until(lambda: not view.is_fullscreen(), 6))
    case.check("the browser window is as it was before", wait_until(view.restored, 6), case.browser.window())
    time.sleep(HOLD_SECONDS)
    case.look("floating")
    floating = [item for item in case.browser.floating_windows() if item["title"] == VIDEO_TITLE]
    case.check("one video floats and stays", len(floating) == 1 and len(view.reports("enterpictureinpicture")) == 1,
               {"windows": floating, "page": [item["event"] for item in view.reports(
                   "enterpictureinpicture", "leavepictureinpicture", "fullscreenchange")]})
    view.check_back(name)
    case.desktop.key("p")
    case.check("the page can close it again", wait_until(lambda: not case.browser.floating_windows(), 5),
               case.browser.floating_windows())


def quit_in_fullscreen(case: Case) -> None:
    view, browser = started(case, DIV), case.browser
    if not view.enter("before Command-Q"):
        return
    stopped = browser.quit()
    if not stopped:
        browser.stop()
    case.check("Command-Q quits the app", stopped)
    browser.launch()
    time.sleep(HOLD_SECONDS)
    case.look("next-start")
    frames = [item["frame"] for item in browser.large_windows()]
    case.check("the next start shows one window with its size from before",
               len(frames) == 1 and same_frame(frames[0], view.before), {"before": view.before, "after": frames})
    filling = [item for item in browser.all_windows() if same_frame(item["frame"], view.screen)]
    case.check("the next start has no fullscreen window", not filling, filling)


def fills_screen(view: OwnWindowCase) -> bool:
    window = view.browser.window()
    return bool(window and same_frame(window["frame"], view.screen))


def browser_window_in_fullscreen(case: Case) -> None:
    """macOS allows no second window there, so the page stays in the browser window as it does today."""
    place = Place(case.name, DIV)
    open_player(case.browser, place)
    view = OwnWindowCase(case.browser, case.evidence, place.video, case.name)
    view.separate = False
    case.desktop.key("f", "cmd+ctrl")
    if not wait_until(lambda: fills_screen(view), 6):
        raise BrowserError("The browser window did not go fullscreen")
    time.sleep(2)
    playing(view)
    for label in (ESCAPE, SITE_BUTTON):
        if view.enter(label):
            view.leave(label, partial(WAYS[label], view))


class OwnWindowRounds(Rounds):
    """Each round enters and leaves twice."""

    view_type = OwnWindowCase


def many_rounds(rounds: int, modifiers: str, case: Case) -> None:
    repeated = OwnWindowRounds(case.browser, case.evidence, Place(case.name, DIV, modifiers))
    repeated.rounds = rounds
    repeated.run()


OFF: dict[str, Callable[[Case], None]] = {
    "site player": partial(ways_out, DIV, (ESCAPE, SITE_BUTTON), ""),
    "Mini window": partial(ways_out, DIV, (ESCAPE, SITE_BUTTON), MINI),
    "Command-W": command_w_closes_the_tab,
    "Command-Tab to another app": partial(departures, command_tab, ""),
    "page that asks again": page_that_asks_again,
    "page that floats its video": page_that_floats_its_video,
    "Split View": partial(split_view, (ESCAPE,)),
    "two windows": partial(two_windows, (ESCAPE,)),
    "quit": quit_in_fullscreen,
}
ON: dict[str, Callable[[Case], None]] = {
    "site player": partial(ways_out, DIV, tuple(WAYS), ""),
    "native controls": partial(ways_out, NATIVE, (ESCAPE, SITE_BUTTON, "Command-W"), ""),
    "cross-origin iframe": partial(ways_out, CROSS_ORIGIN, (ESCAPE, SITE_BUTTON, "Command-W", SWIPE), ""),
    "Mini window": partial(ways_out, DIV, tuple(WAYS), MINI),
    "Command-Tab to another app": partial(departures, command_tab, ""),
    "another Space": partial(departures, another_space, ""),
    "swipe to an open app": departures_to_open_app,
    "Mini window to another Space": partial(departures, another_space, MINI),
    "page without a floating video": page_without_floating_video,
    "two quick swipes": two_quick_swipes,
    "Command-L": partial(run_command, DIV, "l"),
    "Command-T": partial(run_command, DIV, "t"),
    "Command-L while the page asks again": partial(run_command, ASKS_AGAIN, "l"),
    "page that asks again": page_that_asks_again,
    "page that floats its video": page_that_floats_its_video,
    "Split View": partial(split_view, (ESCAPE, SITE_BUTTON, SWIPE)),
    "two windows": partial(two_windows, (ESCAPE, "Command-W")),
    "browser window already fullscreen": browser_window_in_fullscreen,
    "quit": quit_in_fullscreen,
    "fifty times": partial(many_rounds, 25, ""),
    "Mini window, ten times": partial(many_rounds, 5, MINI),
}


def named(group: str, cases: dict[str, Callable[[Case], None]]) -> dict[str, Callable[[Case], None]]:
    return {f"{group}, {name}": with_new_profile(action) for name, action in cases.items()}


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, named("setting off", OFF))
    if not browser.knows_setting(SETTING):
        evidence.not_tested("own window", OWN_WINDOW, "this build does not have the setting")
        return
    browser.hidden_settings = (SETTING,)
    run_cases(browser, evidence, named("own window", ON))
