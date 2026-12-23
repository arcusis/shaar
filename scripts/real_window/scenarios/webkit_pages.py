# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What a page in the macOS web engine does with the rest of the browser (#4096).

0.3.4 has no such pages, so every case but the first two stops in Settings there. Where both engines must
do the same, the case runs the steps in Chromium first, as the control.
"""

from __future__ import annotations

from collections.abc import Callable
from pathlib import Path
import time

from browser import Browser, BrowserError
from desktop import center, same_frame, wait_until
from evidence import Evidence
from page_engine import (CHROMIUM, WEBKIT, check_engine, check_text, coloured, is_drawn, open_ordinary, open_player,
                         open_url, page_url, reload, shows_sentence, takes_player_sites, with_player_site)
from saved_data import read_json
from scenarios.dialogs import PromptCase
from scenarios.downloads import PAGE as DOWNLOADS, same_name_twice
from scenarios.fullscreen import FullscreenCase, Player, is_clip
from scenarios.muted_tabs import OPPOSITE, press_in_player
from scenarios.session import (close_settings, find, nodes, open_settings, press, press_in_settings, press_key,
                               tabs, text_of)
from steps import Case, run_cases, with_new_profile
from tabs import close_row, quit_app, row_with
import webkit_control


ENGINES = {CHROMIUM: open_ordinary, WEBKIT: open_player}
QUESTION = "The confirm question"
PLAYER_CARD, PLAY_PAUSE = "sidebar-media-select", "sidebar-media-play-pause"
CLOSED_AFTER = (0.05, 0.3, 0.8, 3)  # WebKit needs about a second to go fullscreen.
PAUSE_SECONDS = 5  # Longer than the time between two questions to a page in the macOS web engine.


# Clearing

DONE = {"Clear Cache": "Cache cleared.", "Clear Site Data": "Site data cleared.", "Clear History": "History cleared."}
ANSWER_LIMIT = 210  # Seconds. Chromium holds work of low priority for up to 3 minutes until a first page has loaded.


def clear(case: Case, button: str) -> None:
    """Presses one of the clear buttons in the open Settings, and confirms it."""
    press_in_settings(case.browser, f"{button}…", "AXButton")
    press(case.browser, button, "AXButton")
    time.sleep(5)
    case.shoot(button.replace(" ", "-").lower())  # The app may be gone, and then it has no element tree.


def outcome(case: Case, button: str) -> list[str]:
    """Settings says that it cleared the data, or that it could not."""
    return [text for text in map(text_of, nodes(case.browser)) if text == DONE[button] or text.startswith("Could not")]


def check_done(case: Case, button: str, check: str) -> None:
    said = outcome(case, button)
    case.check(check, said == [DONE[button]], said)


def clear_after_start(case: Case) -> None:
    """Nothing has used the macOS web engine since the app started. Asking for its data must not end the app."""
    for button in ("Clear Cache", "Clear Site Data"):
        open_settings(case.browser, "privacy")
        clear(case, button)
        alive = case.browser.running() == case.browser.pid
        if not case.check(f"{button} first after a start keeps the app running", alive):
            case.browser.start_clean()
            continue
        check_done(case, button, f"{button} reports success while no page is open")
        close_settings(case.browser)
        quit_app(case)
        case.browser.launch()
    open_ordinary(case, "open-page")
    for button in ("Clear Cache", "Clear Site Data"):
        open_settings(case.browser, "privacy")
        clear(case, button)
        check_done(case, button, f"{button} reports success while a page is open")
        close_settings(case.browser)


def seconds_until_answered(case: Case, button: str) -> int | None:
    """Presses the button until Settings reports success, and returns when that press was made.

    The app waits 3 seconds for the engine, and without a page it can only fail after that. The engine works off its
    requests in order, so a later press succeeds once the engine has answered the earlier ones.
    """
    started = time.monotonic()
    while True:
        pressed = time.monotonic() - started
        clear(case, button)
        if outcome(case, button) == [DONE[button]]:
            return round(pressed)
        if pressed >= ANSWER_LIMIT:
            return None
        time.sleep(12)


def measure_answers(case: Case) -> None:
    """Whether and when the engine clears data while no page is open. A new start each time, because it may only
    answer once its start is complete."""
    for button in ("Clear Cache", "Clear Site Data"):
        quit_app(case)
        launched = time.monotonic()
        case.browser.launch()
        open_settings(case.browser, "privacy")
        before_press = round(time.monotonic() - launched)
        seconds = seconds_until_answered(case, button)
        case.check(f"the engine answers {button} without a page within {ANSWER_LIMIT} seconds", seconds is not None,
                   {"first press after the start": before_press, "answered press after the first": seconds})
        close_settings(case.browser)
        case.check(f"control: no page was open during {button}", not tabs(case.browser), len(tabs(case.browser)))


def visits(case: Case, engine: str, page: str) -> int | None:
    """Opens the page that counts its visits in a cookie."""
    started = time.monotonic()
    ENGINES[engine](case, page)
    counted = case.site.wait(page, "visits", since=started, timeout=5)
    return counted and counted["data"]["count"]


def clear_site_data(case: Case) -> None:
    before = {engine: [visits(case, engine, f"{engine}-{number}") for number in (1, 2)] for engine in ENGINES}
    case.check("control: each engine keeps its own cookies", before == {CHROMIUM: [1, 2], WEBKIT: [1, 2]}, before)
    open_settings(case.browser, "privacy")
    clear(case, "Clear Site Data")
    check_done(case, "Clear Site Data", "Settings says that the site data is cleared")
    close_settings(case.browser)
    after = {engine: visits(case, engine, f"{engine}-cleared") for engine in ENGINES}
    case.check("Clear Site Data removes the cookies of both engines", after == {CHROMIUM: 1, WEBKIT: 1}, after)


REMOVE_SPACES = "Remove Spaces and close their tabs"  # Moved ones would open the page again, in the other profile.
STORE_LIMIT = 45  # Seconds. After a start the app waits 20 before it deletes what macOS held on to.


def profiles(case: Case) -> set[str]:
    workspace = read_json(case.browser.data_directories()[0] / "workspace.json")
    return {profile["id"].lower() for profile in workspace["catalog"]["profiles"]}


def stores_of(case: Case, owners: set[str]) -> set[str]:
    """Which of these profiles have a folder of the macOS web engine. It is named after the profile."""
    folder = Path.home() / "Library/WebKit" / case.browser.info["CFBundleIdentifier"] / "WebsiteDataStore"
    return {path.name.lower() for path in folder.glob("*")} & owners


def delete_profile(case: Case) -> None:
    """Settings opens with the profile of the first Space, which is the one that has the player's site."""
    page = "deleted"
    open_player(case, page, "player.html")
    check_plays(case, "control: the video plays", page)
    check_engine(case, "control: the page is in the macOS web engine", page, WEBKIT)
    heard = wait_until(lambda: webkit_sound(case), 5)
    before = profiles(case)
    deleted = stores_of(case, before)
    if not case.check("control: one profile has data of the macOS web engine", len(deleted) == 1, sorted(deleted)):
        return
    open_settings(case.browser, "profiles")
    press_in_settings(case.browser, "settings.deleteProfile")
    press(case.browser, "Move Spaces", "AXPopUpButton")
    press(case.browser, REMOVE_SPACES, "AXMenuItem")
    case.look("question")
    press(case.browser, "Delete", "AXButton")
    answered = wait_until(lambda: not find(case.browser, "Delete", "AXButton", timeout=0), 30)
    case.look("deleted")
    if not case.check("Settings deletes the profile", answered and profiles(case) == before - deleted,
                      {"before": sorted(before), "now": sorted(profiles(case))}):
        return
    case.check("the page ends", not case.site.state(page, timeout=3))
    if heard:
        case.check("no sound goes on", wait_until(lambda: not webkit_sound(case), 3))
    else:
        case.not_tested("no sound goes on", "macOS did not report the sound of the video before")
    case.check("the app keeps running", case.browser.running() == case.browser.pid)
    at_once = not stores_of(case, deleted)
    close_settings(case.browser)
    quit_app(case)
    case.browser.launch()
    gone = wait_until(lambda: not stores_of(case, deleted), STORE_LIMIT, 1)
    case.look("after-restart")
    case.check("the data of the macOS web engine is gone after a restart", gone, {"gone before it": at_once})
    case.check("the page does not come back", not case.site.state(page, timeout=3))


# History

def history_rows(case: Case) -> list[str]:
    """The titles and addresses in the open history, read from each row's own Remove button."""
    labels = [node.get("label", "") for node in nodes(case.browser) if node.get("role") == "AXButton"]
    return sorted(label.removeprefix("Remove ").removesuffix(" from history") for label in labels
                  if label.startswith("Remove ") and label.endswith(" from history"))


def open_history(case: Case) -> list[str]:
    press_key(case.browser, "y", "cmd")
    if not find(case.browser, "Search History"):
        raise BrowserError("Command-Y did not open the history")
    time.sleep(1.5)
    return history_rows(case)


def history(case: Case) -> None:
    open_ordinary(case, "harbour", shortcut="l")
    for page in ("lock", "weir"):
        open_player(case, page, shortcut="l")
    check_engine(case, "the pages are in the macOS web engine", "weir", WEBKIT)
    reload(case, "weir")
    time.sleep(3)
    pages = {"harbour": case.site.other_origin, "lock": case.site.origin, "weir": case.site.origin}
    expected = {page: f"Page {page} at {page_url(origin, page)}" for page, origin in pages.items()}
    shown = open_history(case)
    case.look("history")
    case.check("history lists each page once, with its title and address", shown == sorted(expected.values()), shown)

    press(case.browser, f"Remove {expected['lock']} from history", "AXButton")
    time.sleep(1)
    shown = history_rows(case)
    case.check("one entry can be removed", shown == sorted(expected[page] for page in ("harbour", "weir")), shown)
    case.desktop.key("escape")

    open_settings(case.browser, "privacy")
    clear(case, "Clear History")
    check_done(case, "Clear History", "Settings says that the history is cleared")
    close_settings(case.browser)
    shown = open_history(case)
    case.look("cleared")
    case.check("Clear History removes the pages of both engines", not shown, shown)
    case.desktop.key("escape")


# Commands for the page

def width(case: Case, page: str) -> int:
    time.sleep(1)
    return (case.site.state(page) or {}).get("innerWidth", 0)


def text_of_pages(case: Case) -> None:
    for engine, open_page in ENGINES.items():
        open_page(case, f"text-{engine}")
        shown = shows_sentence(case, engine, case.browser.pid)
        check_text(case, f"the text of a page is drawn in {engine}", shown, engine)


def zoom(case: Case) -> None:
    for engine, open_page in ENGINES.items():
        open_page(case, f"zoom-{engine}")
        check_engine(case, f"control: this page is in {engine}", f"zoom-{engine}", engine)
        normal = width(case, f"zoom-{engine}")
        widths = []
        for key in ("=", "-", "-", "0"):
            case.desktop.key(key, "cmd")
            widths.append(width(case, f"zoom-{engine}"))
        zoomed_in, back, zoomed_out, reset = widths
        case.look(f"zoom-{engine}")
        case.check(f"zoom in, out and actual size work in {engine}",
                   0 < zoomed_in < normal < zoomed_out and back == reset == normal,
                   {"normal": normal, "in, out, out, actual size": widths})


def search(case: Case, text: str) -> bool:
    """Types into the open find bar. Whether the page has the text."""
    case.desktop.key("a", "cmd")
    case.desktop.type(text)
    time.sleep(2)
    return not case.browser.element("No matches")


def find_in_page(case: Case) -> None:
    for engine, open_page in ENGINES.items():
        page = f"find-{engine}"
        open_page(case, page)
        check_engine(case, f"control: this page is in {engine}", page, engine)
        case.desktop.key("f", "cmd")
        if not wait_until(lambda: case.browser.element("page-find-query"), 6):
            raise BrowserError("Command-F did not open the find bar")
        found = {text: search(case, text) for text in ("heron", "walrus", "gate")}
        case.look(f"find-{engine}")
        case.check(f"find tells the words of the page from others in {engine}",
                   found == {"heron": True, "walrus": False, "gate": True}, found)
        case.desktop.key("escape")
        closed = wait_until(lambda: not case.browser.element("page-find-query"), 5)
        started = case.browser.click_page(page, "field")
        case.desktop.type("k")
        case.check(f"the page has the keyboard after Escape and a click in {engine}",
                   bool(closed and case.site.wait(page, "typed", since=started, timeout=3)))


def downloads(case: Case) -> None:
    same_name_twice(case)
    check_engine(case, "the downloads came from the macOS web engine", DOWNLOADS, WEBKIT)


def popup(case: Case) -> None:
    open_player(case, "windows", "windows.html", "l")
    before = tabs(case.browser)
    started = case.browser.click_page("windows", "placed")
    case.check("the popup loads", bool(case.site.wait("placed-popup", "load", since=started, timeout=10)))
    asked = case.site.wait("windows", "popup", since=started, timeout=3)
    case.check("the page is told that its popup opened", bool(asked and asked["data"]["opened"]))
    check_engine(case, "the popup is in the macOS web engine too", "placed-popup", WEBKIT)
    case.look("popup")
    case.browser.click_page("placed-popup", "close")
    check_engine(case, "the popup can close itself, and the page that opened it is back", "windows", WEBKIT)
    case.check("no tab is left behind", tabs(case.browser) == before, {"before": before, "after": tabs(case.browser)})


LINK_CLICKS = {"command-click": ("cmd", "left", False), "shift-command-click": ("cmd+shift", "left", True),
               "middle-click": ("", "middle", False)}


def links_in_new_tabs(case: Case) -> None:
    for engine, open_page in ENGINES.items():
        origin = case.site.origin if engine == WEBKIT else case.site.other_origin
        for name, (modifiers, button, in_front) in LINK_CLICKS.items():
            page, target = f"{name}-from-{engine}", f"{name}-to-{engine}"
            open_url(case, page_url(origin, page, to=page_url(origin, target)), page, "l")
            before = len(tabs(case.browser))
            position, started = center(case.browser.box(page, "link")), time.monotonic()
            case.desktop.click_with(*position, modifiers, button)
            case.check(f"{name} in {engine} loads the link in a tab of its own",
                       bool(case.site.wait(target, "load", since=started, timeout=10))
                       and len(tabs(case.browser)) == before + 1)
            check_engine(case, f"{name} in {engine} leaves the right tab in front",
                         target if in_front else page, engine)
            close_row(case, row_with(case, f"Page {target}"))


# Video

def draws_video(case: Case | FullscreenCase, page: str, name: str) -> bool:
    """Whether a picture of the screen shows the clip in its place. It has one colour, and a small white square that
    crosses it, so one of the three points may be white."""
    clip = case.browser.box(page, "clip")
    points = [(clip["x"] + clip["width"] * part, center(clip)[1]) for part in (0.25, 0.5, 0.75)]
    return sum(map(is_clip, case.desktop.pixels(case.shoot(name), points))) >= 2


class WebKitFullscreen(FullscreenCase):
    """The macOS web engine shows fullscreen in a window of its own, so the number of windows says nothing."""

    def check_presentation(self, label: str, image: Path, state: dict | None) -> None:
        self.save(f"windows-{label}.json", self.browser.windows())
        self.check(f"the page is in the macOS web engine ({label})", bool(state and state["engine"] == WEBKIT),
                   state and state["engine"])
        window = self.browser.window()
        self.check(f"a window fills the screen ({label})", bool(window and same_frame(window["frame"], self.screen)),
                   window and window["frame"])
        size = [self.screen["width"], self.screen["height"]]
        got = state and [state["innerWidth"], state["innerHeight"]]
        self.check(f"the page has the whole screen ({label})", got == size, got)
        edges = self.desktop.pixels(image, [(3, size[1] / 2), (size[0] - 4, size[1] / 2)])
        self.check(f"the video reaches both screen edges ({label})", all(map(is_clip, edges)), edges)
        self.check(f"the video keeps playing ({label})", self.playing(), self.video())

    def leave(self, label: str, action: Callable[[], object]) -> None:
        super().leave(label, action)
        self.check(f"{label} brings the video back into the page",
                   draws_video(self, self.player.page, f"5-back-after-{label}"))


def fullscreen(case: Case) -> None:
    WebKitFullscreen(case.browser, case.evidence, Player("webkit-player")).run()


def close_in_fullscreen(seconds: float) -> Callable[[Case], None]:
    """WebKit has the page in a window of its own, and it can end the app when the page goes away too early."""
    def action(case: Case) -> None:
        page = "fullscreen"
        open_player(case, page, "player.html")
        check_plays(case, "control: the video plays", page)
        heard = wait_until(lambda: webkit_sound(case), 5)
        case.browser.click_page(page, "toggle")
        time.sleep(seconds)
        case.desktop.key("w", "cmd")
        stopped = wait_until(lambda: not case.site.state(page, timeout=2), 12)
        time.sleep(2)
        case.look(page)
        if not case.check("the app keeps running", case.browser.running() == case.browser.pid):
            return
        case.check("the page ends", stopped)
        case.check("no window fills the screen", not fills_screen(case), fills_screen(case))
        if heard:
            # macOS reports the end of the sound a little after the end of the page.
            asked = time.monotonic()
            silent = wait_until(lambda: not webkit_sound(case), 3)
            case.check("no sound goes on", silent, {"seconds until silent": round(time.monotonic() - asked, 1)})
        else:
            case.not_tested("no sound goes on", "macOS did not report the sound of the video before")
        case.desktop.key("l", "cmd")
        case.check("Command-L opens the address field at once", address_field_opens(case))
        case.browser.close_address_field()
        open_player(case, "after-fullscreen")
        check_engine(case, "a new page opens afterwards", "after-fullscreen", WEBKIT)
    return action


def close_behind_new_tab(case: Case) -> None:
    """The new tab is the selected one, but WebKit's window still has the keyboard, and the user sees that page."""
    page, other = "fullscreen", "opened-in-front"
    link = page_url(case.site.origin, other)
    open_url(case, page_url(case.site.origin, page, "player.html", to=link), page)
    case.browser.click_page(page, "toggle")
    entered = wait_until(lambda: fills_screen(case), 8)
    time.sleep(2)
    if not case.check("control: the page is in fullscreen", entered):
        return
    started = time.monotonic()
    # The page has the whole screen, so its own places are places on the screen.
    case.desktop.click_with(*center(case.site.state(page)["boxes"]["link"]), "cmd+shift")
    case.check("the link opens in a tab of its own", bool(case.site.wait(other, "load", since=started, timeout=10)))
    time.sleep(2)
    case.look("opened-in-front")
    if not fills_screen(case):
        case.not_tested("Command-W closes the page in fullscreen", "fullscreen ended when the new tab opened")
        return
    case.desktop.key("w", "cmd")
    case.check("Command-W closes the page in fullscreen",
               wait_until(lambda: not case.site.state(page, timeout=2), 12))
    case.check("no window fills the screen", wait_until(lambda: not fills_screen(case), 5), fills_screen(case))
    check_engine(case, "the other tab stays and is in front", other, WEBKIT)
    typed = time.monotonic()
    case.desktop.type("k")
    state = case.site.state(other) or {}
    case.check("the other tab has the keyboard", bool(case.site.wait(other, "typed", since=typed, timeout=3)),
               {"focus": state.get("focus"), "focused": state.get("focused")})
    case.check("Command-L opens the address field", case.browser.address_field_opens())


def webkit_sound(case: Case) -> list[dict]:
    """The programs of WebKit that send sound now. They belong to macOS and not to Shaar's bundle."""
    return [item for item in case.desktop.sounding() if "com.apple.WebKit" in item["path"]]


def fills_screen(case: Case) -> list[dict]:
    return [item for item in case.browser.windows() if same_frame(item["frame"], case.desktop.screen())]


def key_in_fullscreen(key: str, modifiers: str = "") -> Callable[[Case], None]:
    """WebKit's own window has the keyboard then, and the address field is in the browser window behind it."""
    def action(case: Case) -> None:
        page = "fullscreen"
        open_player(case, page, "player.html")
        case.browser.click_page(page, "toggle")
        entered = wait_until(lambda: fills_screen(case), 8)
        time.sleep(2)
        case.desktop.key(key, modifiers)
        ended = wait_until(lambda: not fills_screen(case), 10)
        case.check("control: the page was in fullscreen", entered)
        case.check("fullscreen ends", ended, fills_screen(case))
        if modifiers:
            case.check("the address field opens", address_field_opens(case))
        case.look("afterwards")
        case.browser.close_address_field()
        check_engine(case, "the page is still there", page, WEBKIT, lambda: plain_page_comes_back(case))
    return action


def plain_page_comes_back(case: Case) -> bool:
    """Whether a plain WebKit window shows this page again after fullscreen. True when that cannot be said."""
    page = "plain-fullscreen"
    address = page_url(case.site.origin, page, "player.html")
    with webkit_control.shown(case.desktop.helper.parent, address, goes_fullscreen=True) as pid:
        entered = wait_until(lambda: (case.site.state(page) or {}).get("fullscreen"), 20)
        left = entered and wait_until(lambda: (case.site.state(page) or {"fullscreen": True})["fullscreen"] is None, 10)
        time.sleep(3)
        window = next((item for item in case.desktop.windows(pid) if item["title"] == "Plain WebKit"), None)
        comes_back = not (left and window) or is_drawn(coloured(case, "plain-window", window["frame"], page)[page])
    case.browser.bring_to_front()
    return comes_back


def address_field_opens(case: Case) -> bool:
    return bool(wait_until(lambda: case.browser.element("command-search"), 10))


def check_plays(case: Case, check: str, page: str) -> None:
    started = case.browser.click_page(page, "clip")
    playing = bool(case.site.wait(page, "playing", since=started, timeout=8))
    drawn = draws_video(case, page, "playing")
    case.check(check, playing and drawn, {"the page reports it": playing, "the picture shows it": drawn})


def floating(case: Case) -> list[dict]:
    return [item["frame"] for item in case.browser.floating_windows()]


def leave_playing_tab(case: Case) -> None:
    """Shaar floats no video of the macOS web engine by itself. It must not show an empty window instead."""
    for engine, open_page in ENGINES.items():
        page = f"video-{engine}"
        open_page(case, page, "player.html")
        check_plays(case, f"the video plays in {engine}", page)
        open_ordinary(case, f"beside-{engine}", "plain.html")
        time.sleep(4)
        case.look(f"left-{engine}")
        if engine == CHROMIUM:
            case.check("control: leaving the tab floats the video in chromium", bool(floating(case)), floating(case))
        else:
            case.check("leaving the tab opens no floating window for webkit", not floating(case), floating(case))
        case.browser.close_tab()
        check_engine(case, f"the tab with the video is back in {engine}", page, engine)
        case.check(f"its video is on screen again in {engine}", draws_video(case, page, f"back-{engine}"))
        case.browser.close_tab()  # Or the first video floats again when the second one takes its place.
        case.check(f"closing the tab ends its video in {engine}", not case.site.state(page, timeout=3))


def press_card(case: Case, event: str, page: str) -> dict | None:
    """Presses Pause or Play in the sidebar player. Returns the clip as the page reports it with this event."""
    pressed = time.monotonic()
    case.browser.click_control(PLAY_PAUSE)
    said = case.site.wait(page, event, since=pressed, timeout=8)
    return said and said["state"]["video"]


def pause_and_go_on(case: Case, engine: str, page: str) -> None:
    """The events carry the time of the clip. A hidden page may report its state too seldom to compare that."""
    paused = press_card(case, "pause", page)
    case.check(f"Pause stops the clip in {engine}", bool(paused and paused["paused"]), paused)
    waited = time.monotonic()
    time.sleep(PAUSE_SECONDS)
    case.check(f"the player stays and offers Play in {engine}", bool(case.browser.element("Play")))
    case.check(f"the clip does not go on by itself in {engine}", not case.site.events(page, "play", since=waited))
    resumed = press_card(case, "play", page)
    case.check(f"Play goes on where the clip stopped in {engine}",
               bool(paused and resumed) and abs(resumed["time"] - paused["time"]) < 1,
               {"stopped at": paused and paused["time"], "went on at": resumed and resumed["time"]})
    time.sleep(2)
    later = case.site.state(page, timeout=15)
    case.check(f"the clip runs after Play in {engine}",
               bool(resumed and later) and not later["video"]["paused"] and later["video"]["time"] != resumed["time"],
               later and later["video"])


def leave_for(case: Case, page: str) -> None:
    open_ordinary(case, page, "plain.html")
    case.check(f"the sidebar player is there on {page}", bool(wait_until(lambda: case.browser.element(PLAYER_CARD), 8)))
    case.look(page)


def check_no_player(case: Case, check: str) -> None:
    case.check(check, wait_until(lambda: not case.browser.element(PLAYER_CARD), 5) is True)


def sidebar_player(case: Case) -> None:
    """The player in the sidebar for a tab that plays and is not on screen. It has mute in both engines."""
    for engine, origin in ((CHROMIUM, case.site.other_origin), (WEBKIT, case.site.origin)):
        page = f"card-{engine}"
        # Without the option the video floats in Chromium when its tab is left.
        open_url(case, page_url(origin, page, "player.html", options="no-picture-in-picture"), page)
        check_plays(case, f"the video plays in {engine}", page)
        check_engine(case, f"the page is in {engine}", page, engine)
        check_no_player(case, f"no player while the tab is on screen in {engine}")

        left = time.monotonic()
        leave_for(case, f"away-from-{engine}")
        case.check(f"leaving the tab does not pause the clip in {engine}",
                   not case.site.events(page, "pause", since=left))
        for action in OPPOSITE:
            press_in_player(case, action, f" in {engine}")
        pause_and_go_on(case, engine, page)

        press_card(case, "pause", page)
        case.browser.click_control(PLAYER_CARD)
        check_engine(case, f"a click on the player shows the tab in {engine}", page, engine)
        check_no_player(case, f"the player goes away on return in {engine}")
        clip = (case.site.state(page) or {}).get("video")
        case.check(f"the clip stays paused on return in {engine}", bool(clip and clip["paused"]), clip)
        check_plays(case, f"the page's own button works after Pause in the sidebar in {engine}", page)

        leave_for(case, f"again-from-{engine}")
        close_row(case, row_with(case, "Player"))
        check_no_player(case, f"the player goes away with its tab in {engine}")
        case.check(f"closing the tab ends its video in {engine}", not case.site.state(page, timeout=3))


def no_player_before_playback(case: Case) -> None:
    """WebKit itself says that a clip plays which was only loaded, so the player must not believe it."""
    for engine, open_page in ENGINES.items():
        page = f"unplayed-{engine}"
        open_page(case, page, "player.html")
        check_engine(case, f"the page is in {engine}", page, engine)
        clip = (case.site.state(page) or {}).get("video")
        case.check(f"the clip has not played in {engine}", bool(clip) and clip["paused"] and clip["time"] == 0, clip)
        open_ordinary(case, f"beside-{engine}", "plain.html")
        time.sleep(PAUSE_SECONDS)
        case.look(f"unplayed-{engine}")
        row_with(case, "Player")  # Or a sidebar that cannot be read would pass.
        case.check(f"a clip that never played gets no player in {engine}", not case.browser.element(PLAYER_CARD))


def player_after_gap(case: Case) -> None:
    """As between two episodes. The title stays the same, so nothing but the clip tells that it goes on."""
    page = "two-clips"
    open_url(case, page_url(case.site.origin, page, "player.html", options="next-clip-later"), page)
    check_plays(case, "the first clip plays", page)
    check_engine(case, "the page is in the macOS web engine", page, WEBKIT)
    left = time.monotonic()
    leave_for(case, "away-from-two-clips")
    stopped = case.site.wait(page, "pause", since=left, timeout=30)
    if not case.check("the first clip stops", bool(stopped)):
        return
    gone = wait_until(lambda: not case.browser.element(PLAYER_CARD), 8)
    case.look("gap")
    case.check("the player goes away in the gap",
               gone is True and not case.site.events(page, "play", since=stopped["received"]))
    started = case.site.wait(page, "play", since=stopped["received"], timeout=45)
    back = wait_until(lambda: case.browser.element("Pause"), 10)
    case.look("next-clip")
    case.check("the player comes back by itself with the next clip", bool(started and back),
               {"gap in seconds": started and round(started["received"] - stopped["received"], 1)})


def video_windows(case: Case, before: set[int]) -> list[dict]:
    """New windows above the ordinary ones. macOS shows the floating video of its web engine in a process of its own."""
    return [item for item in case.desktop.windows() if item["id"] not in before and item["layer"] > 0
            and item["frame"]["width"] > 100 and item["frame"]["height"] > 60]


def floating_video_on_request(case: Case) -> None:
    """The page's own button."""
    open_player(case, "asks", "windows.html", "l")
    check_engine(case, "the page is in the macOS web engine", "asks", WEBKIT)
    check_plays(case, "the video plays", "asks")
    before = {item["id"] for item in case.desktop.windows()}
    started = case.browser.click_page("asks", "video-pip")
    entered = bool(case.site.wait("asks", "enterpictureinpicture", since=started, timeout=6))
    shown = wait_until(lambda: video_windows(case, before), 6)
    case.look("asked")
    case.check("the video floats", entered and shown,
               {"entered": entered, "floating": shown or [],
                "refusal": [item["data"] for item in case.site.events("asks", "error", since=started)]})
    case.browser.close_tab()
    gone = wait_until(lambda: not video_windows(case, before), 6)
    case.look("closed")
    case.check("closing the tab closes the floating video", gone, video_windows(case, before))
    case.check("the app keeps running", case.browser.running() == case.browser.pid)


# Leaving

def ask(case: Case, engine: str, name: str) -> tuple[str, int, PromptCase]:
    """A page that waits for the answer to its question, and the number of tabs."""
    page = f"{name}-{engine}"
    ENGINES[engine](case, page, "dialogs.html")
    count = len(tabs(case.browser))
    prompt = PromptCase(case.browser, case.evidence, case.name)
    prompt.click_page(page, "confirm")
    prompt.expect_sheet(f"{name} in {engine}", QUESTION)
    return page, count, prompt


def answer_if_open(prompt: PromptCase) -> bool:
    """Whether the question was still open. It gets its answer, so that the next step can go on."""
    if not prompt.sheet():
        return False
    prompt.press("Cancel")
    return prompt.gone()


def close_with_question(case: Case) -> None:
    """Both engines have to treat Command-W in the same way, and neither may keep a tab that cannot close."""
    outcomes = {}
    for engine in ENGINES:
        page, count, prompt = ask(case, engine, "close")
        case.desktop.key("w", "cmd")
        time.sleep(2)
        case.shoot(f"command-w-{engine}")
        still_open = answer_if_open(prompt)
        outcomes[engine] = {"tab closed": len(tabs(case.browser)) < count, "question open": still_open}
        if not outcomes[engine]["tab closed"]:
            case.browser.close_tab()
        case.check(f"the tab is gone afterwards in {engine}", not case.site.state(page, timeout=3))
        case.check(f"the app keeps running in {engine}", case.browser.running() == case.browser.pid)
        case.check(f"the browser has the keyboard afterwards in {engine}", case.browser.address_field_opens())
    case.check("both engines do the same", outcomes[CHROMIUM] == outcomes[WEBKIT], outcomes)


def quit_with_question(case: Case) -> None:
    outcomes = {}
    for engine in ENGINES:
        _, _, prompt = ask(case, engine, "quit")
        stopped = case.browser.quit()
        outcomes[engine] = {"quit": stopped}
        case.shoot(f"command-q-{engine}")
        if not stopped:
            answer_if_open(prompt)
            case.check(f"the app quits after the answer in {engine}", case.browser.quit())
        case.browser.launch()
        time.sleep(2)
    case.check("both engines do the same", outcomes[CHROMIUM] == outcomes[WEBKIT], outcomes)


def quit_while_playing(case: Case) -> None:
    open_player(case, "playing", "player.html", "l")
    check_plays(case, "the video plays", "playing")
    check_engine(case, "the page is in the macOS web engine", "playing", WEBKIT)
    case.check("Command-Q quits", case.browser.quit())
    case.check("the page stops", not case.site.state("playing", timeout=3))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "clearing before a page used WebKit": with_new_profile(clear_after_start),
        "how long clearing takes without a page": with_new_profile(measure_answers),
    })
    if not takes_player_sites(browser, evidence):
        return
    run_cases(browser, evidence, {name: with_player_site(action) for name, action in {
        "site data of both engines": clear_site_data,
        "history of both engines": history,
        "text in both engines": text_of_pages,
        "zoom in both engines": zoom,
        "find in both engines": find_in_page,
        "downloads from WebKit": downloads,
        "popup from WebKit": popup,
        "links in new tabs": links_in_new_tabs,
        "fullscreen from WebKit": fullscreen,
        **{f"closing a tab {seconds} seconds after its click on fullscreen": close_in_fullscreen(seconds)
           for seconds in CLOSED_AFTER},
        "Command-W in fullscreen with a new tab in front": close_behind_new_tab,
        "Command-T in fullscreen from WebKit": key_in_fullscreen("t", "cmd"),
        "Command-L in fullscreen from WebKit": key_in_fullscreen("l", "cmd"),
        "Escape in fullscreen from WebKit": key_in_fullscreen("escape"),
        "leaving a tab that plays video": leave_playing_tab,
        "player in the sidebar": sidebar_player,
        "no player before playback": no_player_before_playback,
        "player after a gap between clips": player_after_gap,
        "floating video that the page asks for": floating_video_on_request,
        "closing with a question open": close_with_question,
        "quitting with a question open": quit_with_question,
        "quitting while WebKit plays": quit_while_playing,
        "deleting a profile with an open page": delete_profile,
    }.items()})
