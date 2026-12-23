# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A call between two pages in which one shares a tab, a window or the screen.

The page that receives the call reports the colour, the frames and the sound that really arrive. The pages reach
each other through servers on this machine, so no part of a call leaves it. The page that shares changes its
address before it asks and once more while the question is open, as meeting pages do. The app never asks macOS
for access to the screen here: the picker of macOS has to be enough.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
import time

from browser import Browser, BrowserError
from call_servers import CallServers
from desktop import center, near_colour, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases, texts
from scenarios.permissions import allow_system_prompt
from scenarios.screen_sharing import COLOURS, PICKER, colour_name, keyboard_while_sharing, stop_from_the_bar
from screen_requests import screen_requests
from steps import with_new_profile
from tabs import ROW, click_tabs, close_with_mouse


CALLER, OTHER = "caller", "other-side"
MOVING = "Tab: Moving"
OWN_TAB = "This Tab"
WINDOW, SCREEN = "Window…", "Entire Screen…"
SOUND = "desktop-capture-sound"
WATCH_SECONDS = 8  # The colour changes every second, and one frame can get lost.
ENOUGH_ENERGY = 0.0001
PICKER_OF_MACOS = ("SharedContentPicker", "WindowHighlightOverlay")  # The titles of its windows start so.
# The coloured sign in the menu bar while something is shared. The pictures that this scenario takes show it too,
# but not for longer than this.
SIGN_OF_MACOS, SIGN_OF_A_PICTURE = "StatusIndicator", 12
# "Share Entire Screen" is not in the accessibility tree. This is its place from the top right, and its colour.
SCREEN_BUTTON_RIGHT, SCREEN_BUTTON_TOP, SCREEN_BUTTON_EDGE = 77, 30, 24
SCREEN_BUTTON_COLOUR = (117, 130, 250)
Action = Callable[[PromptCase], None]


# The call

def open_side(case: PromptCase, side: str, port: int, relay: str) -> None:
    route = f"&relay={relay}" if relay else ""
    case.open(f"{case.site.origin}/call.html?name={side}&side={side}&room={port}&port={port}{route}", side)
    case.click_page(side, "join")


def connected(case: PromptCase, since: float, timeout: float = 20) -> dict | None:
    """What the other side says about the route once the call stands."""
    def state() -> dict | None:
        found = case.site.events(OTHER, "call-state", since=since)
        return next((item["data"] for item in found if item["data"]["state"] == "connected"), None)
    return wait_until(state, timeout, 0.3)


@contextlib.contextmanager
def call(case: PromptCase, relay: str = "") -> Iterator[None]:
    """Both sides are in the call, and the caller is in front."""
    with CallServers() as servers:
        started, began = time.monotonic(), time.time()
        open_side(case, CALLER, servers.port, relay)
        open_side(case, OTHER, servers.port, relay)
        route = connected(case, started)
        case.check("the call connects", route, route or [
            item["data"] for item in case.site.reports if item["event"] in ("call-state", "call-error", "error")])
        if not route:
            raise BrowserError("The call did not connect")
        click_tabs(case, CALLER)
        yield
        case.save("route.json", {"route": route, "relayed packets": servers.relayed})
        used = route["route"] or {}
        if relay:
            case.check("the call goes through the server",
                       used.get("type") == "relay" and used.get("protocol") == relay and servers.relayed, used)
        else:
            case.check("the call goes the direct way", used.get("type") in ("host", "srflx", "prflx"), used)
        asked = screen_requests(began, case.browser.info["CFBundleIdentifier"])
        case.check("the app never asks macOS for access to the screen", not asked, asked)


def pictures(case: PromptCase, since: float) -> dict[str, dict]:
    """What each picture of the call showed the other side: its colours, sizes and number of frames."""
    seen: dict[str, dict] = {}
    for item in case.site.events(OTHER, "frame", since=since):
        data = item["data"]
        track = seen.setdefault(data["track"], {"colours": set(), "sizes": set(), "first": data["frames"]})
        track["colours"].add(colour_name(data["colour"]))
        track["sizes"].add((data["width"], data["height"]))
        track["frames"] = data["frames"] - track["first"]
    return seen


def newest_track(case: PromptCase, kind: str, since: float) -> str | None:
    found = [item["data"]["track"] for item in case.site.events(OTHER, "track", since=since)
             if item["data"]["kind"] == kind]
    return found[-1] if found else None


def check_picture_arrives(case: PromptCase, label: str, since: float) -> str | None:
    """The other side sees the shared picture move, not only a first frame. Returns the picture's track."""
    track = wait_until(lambda: newest_track(case, "video", since), 10, 0.3)
    watched = time.monotonic()
    time.sleep(WATCH_SECONDS)
    seen = pictures(case, watched).get(track or "", {})
    colours = seen.get("colours", set()) - {None}
    case.check(f"{label}: the other side sees the shared picture move", colours == set(COLOURS),
               {"track": track, "colours": sorted(colours), "frames": seen.get("frames", 0),
                "sizes": sorted(seen.get("sizes", ()))})
    return track


def check_sound_arrives(case: PromptCase, label: str, since: float) -> None:
    track = newest_track(case, "audio", since)
    heard = [item["data"]["energy"] for item in case.site.events(OTHER, "sound", since=since)
             if item["data"]["track"] == track]
    case.check(f"{label}: the other side hears the shared sound",
               heard and heard[-1] - heard[0] > ENOUGH_ENERGY, heard[::4])


def check_other_side_ends(case: PromptCase, label: str, since: float, track: str | None) -> None:
    """The other side is told that the picture ended, and gets no frame of it any more."""
    muted = wait_until(lambda: any(item["data"]["track"] == track
                                   for item in case.site.events(OTHER, "track-mute", since=since)), 8, 0.3)
    case.check(f"{label}: the other side is told that the picture ended", muted, track)
    quiet = time.monotonic()
    time.sleep(3)
    late = pictures(case, quiet).get(track or "")
    case.check(f"{label}: no picture arrives any more", not late, late and late["frames"])


# Sharing

def ask(case: PromptCase, button: str, label: str) -> list[str]:
    """Asks to share and returns what the sheet offers."""
    started = case.click_page(CALLER, button)
    case.expect_sheet(f"{label}, sheet", PICKER)
    offered = [item for item in texts(case.sheet() or {})
               if item.startswith("Tab: ") or item in (OWN_TAB, WINDOW, SCREEN)]
    case.save(f"{label}-offered.json", {"after": time.monotonic() - started, "offered": offered})
    return offered


def check_shared(case: PromptCase, label: str, since: float, surface: str, timeout: float = 10) -> None:
    """The page got what the person chose."""
    shared = case.site.wait(CALLER, "shared", since=since, timeout=timeout)
    refused = [item["data"] for item in case.site.events(CALLER, "share-refused", since=since)]
    case.shoot(f"{label}, shared")
    case.check(f"{label}: the page may share it", shared and shared["data"]["surface"] == surface,
               shared["data"] if shared else refused)
    if not shared:
        raise BrowserError("Nothing is shared")


def choose_tab(case: PromptCase, label: str, title: str = MOVING) -> float:
    started = case.press(title)
    case.check(f"{label}: the sheet closes", case.gone())
    check_shared(case, label, started, "browser")
    return started


def windows_titled(case: PromptCase, start: str | tuple[str, ...]) -> set[int]:
    """The windows in view whose title starts so. Those of macOS have no other mark."""
    return {item["id"] for item in case.desktop.windows() if item["alpha"] > 0 and item["title"].startswith(start)}


def click_window(case: PromptCase, label: str, point: tuple[float, float]) -> None:
    """macOS marks the window under the pointer, and a click chooses it."""
    case.desktop.move(*point)
    time.sleep(1.5)
    case.look(f"{label}, picker of macOS")
    case.desktop.click(*point)


def click_screen_button(case: PromptCase, label: str) -> None:
    area = case.desktop.visible_area()
    x = area["x"] + area["width"] - SCREEN_BUTTON_RIGHT
    picture = case.look(f"{label}, picker of macOS")
    colour = case.desktop.pixels(picture, [(x, SCREEN_BUTTON_EDGE)])[0]
    if not near_colour(colour, SCREEN_BUTTON_COLOUR, 25):
        raise BrowserError(f"No button of the picker at {x}, {SCREEN_BUTTON_EDGE}, but the colour {colour}")
    case.desktop.click(x, SCREEN_BUTTON_TOP)


def rest_pointer(case: PromptCase) -> None:
    """The shared picture contains the pointer, so it must not stand where the colour is read."""
    area = case.desktop.visible_area()
    case.desktop.move(area["x"] + area["width"] - 20, area["y"] + area["height"] - 20)


def open_picker_of_macos(case: PromptCase, label: str, entry: str) -> float:
    started = case.press(entry)
    case.check(f"{label}: the sheet closes", case.gone())
    opened = wait_until(lambda: windows_titled(case, PICKER_OF_MACOS), 8, 0.3)
    case.check(f"{label}: macOS shows its picker", opened)
    if not opened:
        raise BrowserError("The picker of macOS did not open")
    time.sleep(1.5)
    return started


def check_keyboard_is_back(case: PromptCase, label: str) -> None:
    """The picker of macOS takes the keyboard. Without it the next click in the page only wakes the app."""
    back = wait_until(case.browser.has_keyboard, 3, 0.2)
    case.check(f"{label}: the window has the keyboard again", back, case.browser.keyboard_state())


def choose_in_macos(case: PromptCase, label: str, entry: str, surface: str, choose: Callable[[], None]) -> float:
    """Opens the picker of macOS and chooses in it as a person does."""
    started = open_picker_of_macos(case, label, entry)
    choose()
    rest_pointer(case)
    check_keyboard_is_back(case, label)
    check_shared(case, label, started, surface)
    time.sleep(SIGN_OF_A_PICTURE)
    case.check(f"{label}: macOS shows its sign", windows_titled(case, SIGN_OF_MACOS))
    return started


def share_entire_screen(case: PromptCase, label: str) -> float:
    ask(case, "share", label)
    return choose_in_macos(case, label, SCREEN, "monitor", lambda: click_screen_button(case, label))


def no_sign_of_macos(case: PromptCase) -> bool:
    return bool(wait_until(lambda: not windows_titled(case, SIGN_OF_MACOS), SIGN_OF_A_PICTURE, 0.5))


@contextlib.contextmanager
def sign_of_macos_goes_away(case: PromptCase, label: str) -> Iterator[None]:
    if not no_sign_of_macos(case):
        raise BrowserError("Another program shares the screen, so the sign of macOS says nothing")
    yield
    case.check(f"{label}: the sign of macOS goes away", no_sign_of_macos(case))


def middle_of_window(case: PromptCase) -> tuple[float, float]:
    window = case.browser.window()
    if not window:
        raise BrowserError("The app shows no window")
    return center(window["frame"])


def check_ended(case: PromptCase, label: str, since: float, track: str | None) -> None:
    case.check(f"{label}: the page is told that sharing ended",
               case.site.wait(CALLER, "share-ended", since=since, timeout=8))
    check_other_side_ends(case, label, since, track)


def is_in_front(case: PromptCase, window: dict) -> bool:
    """Whether this window is the one that a person sees at its middle."""
    x, y = center(window["frame"])
    ordinary = (item for item in case.desktop.windows() if item["layer"] == 0 and item["alpha"] > 0)
    front = next((item for item in ordinary if 0 <= x - item["frame"]["x"] <= item["frame"]["width"]
                  and 0 <= y - item["frame"]["y"] <= item["frame"]["height"]), None)
    return bool(front) and front["id"] == window["id"]


def leave_room_at_the_right(case: PromptCase, width: float) -> None:
    """Makes the app's window smaller, so that a window at the right edge of the screen stays in view."""
    window = case.browser.window()
    if not window:
        raise BrowserError("The app shows no window")
    area = case.desktop.visible_area()
    case.desktop.place_window(case.browser.pid, window["frame"], {**area, "width": area["width"] - width})
    time.sleep(1)


# Cases

def camera_only(relay: str) -> Action:
    def action(case: PromptCase) -> None:
        with call(case, relay):
            watched = time.monotonic()
            time.sleep(WATCH_SECONDS)
            seen = [track["colours"] - {None} for track in pictures(case, watched).values()]
            case.check("the other side sees the caller", set(COLOURS) in seen, [sorted(item) for item in seen])
    return action


def moving_page(case: PromptCase) -> None:
    """A page with moving colours and a tone, which starts with the first click."""
    case.open(f"{case.site.origin}/moving.html?name=moving&tone=yes", "moving")
    case.desktop.click(*middle_of_window(case))


def close_tab_named(case: PromptCase, title: str) -> None:
    """Closes a tab with Command-W and comes back to the caller."""
    found = next((node for node in case.browser.elements(ROW) if title in node.get("label", "")), None)
    if not found:
        raise BrowserError(f"The sidebar has no tab {title!r}")
    case.desktop.click(*center(found["frame"]))
    time.sleep(1)
    case.browser.close_tab()
    click_tabs(case, CALLER)


def share_tab_with_sound(case: PromptCase) -> None:
    moving_page(case)
    with call(case):
        offered = ask(case, "share-sound", "tab")
        case.check("the sheet offers tabs, windows and the screen", {MOVING, WINDOW, SCREEN} <= set(offered), offered)
        case.check("the sheet offers the sound of the tab",
                   any(node.get("identifier") == SOUND for node in walk(case.sheet() or {})))
        started = choose_tab(case, "tab")
        track = check_picture_arrives(case, "tab", started)
        check_sound_arrives(case, "tab", started)

        ended = time.monotonic()
        close_tab_named(case, "Moving")
        check_ended(case, "closing the shared tab", ended, track)


def share_without_sound(case: PromptCase) -> None:
    """The person takes the sound out of what they share."""
    moving_page(case)
    with call(case):
        ask(case, "share-sound", "silent tab")
        case.press(SOUND)
        started = choose_tab(case, "silent tab")
        shared = case.site.wait(CALLER, "shared", since=started, timeout=1)
        case.check("the page gets no sound", shared and not shared["data"]["sound"], shared and shared["data"])


def share_window(case: PromptCase) -> None:
    with call(case):
        with sign_of_macos_goes_away(case, "window"):
            with case.desktop.other_app("colours") as other:
                window = wait_until(lambda: next(iter(case.desktop.windows(other.pid)), None), 5)
                if not window:
                    raise BrowserError("The other app shows no window")
                leave_room_at_the_right(case, window["frame"]["width"] + 20)
                ask(case, "share", "window")
                case.check("window: nothing covers the window of the other app", is_in_front(case, window))
                started = choose_in_macos(case, "window", WINDOW, "window",
                                          lambda: click_window(case, "window", center(window["frame"])))
                track = check_picture_arrives(case, "window", started)
                ended = time.monotonic()
            check_ended(case, "closing the shared window", ended, track)


def share_screen(case: PromptCase) -> None:
    with call(case):
        with sign_of_macos_goes_away(case, "screen"):
            started = share_entire_screen(case, "screen")
            track = check_picture_arrives(case, "screen", started)
            keyboard_while_sharing(case, "screen", CALLER)
            ended = time.monotonic()
            stop_from_the_bar(case, "screen", CALLER)
            check_other_side_ends(case, "stopped from the bar", ended, track)

        with sign_of_macos_goes_away(case, "again"):
            started = share_entire_screen(case, "again")
            track = check_picture_arrives(case, "again", started)
            known = len(case.desktop.lost_clicks)
            ended = case.click_page(CALLER, "stop")
            stopped = case.site.wait(CALLER, "share-stopped", since=ended, timeout=5)
            lost = case.desktop.lost_clicks[known:]
            case.check("again: the first click in the page stops sharing", stopped and not lost, lost)
            check_other_side_ends(case, "stopped by the page", ended, track)


def share_late(case: PromptCase) -> None:
    """Meeting pages often ask macOS or their server first and only then for the picture."""
    moving_page(case)
    with call(case):
        ask(case, "share-late", "3 seconds after the click")
        started = choose_tab(case, "3 seconds after the click")
        check_picture_arrives(case, "3 seconds after the click", started)


def share_own_tab(case: PromptCase) -> None:
    with call(case):
        offered = ask(case, "share-own", "own tab")
        case.check("the asking tab stands first", offered[:1] == [OWN_TAB], offered)
        choose_tab(case, "own tab", OWN_TAB)
        case.click_page(CALLER, "stop")


def cancel_then_ask_again(case: PromptCase) -> None:
    moving_page(case)
    with call(case):
        ask(case, "share", "cancelled")
        started = case.press("Cancel")
        refused = case.site.wait(CALLER, "share-refused", since=started, timeout=5)
        case.check("Cancel refuses the request", refused and refused["data"]["error"] == "NotAllowedError",
                   refused and refused["data"])
        ask(case, "share", "after a new click")
        choose_tab(case, "after a new click")


def leave_the_picker_of_macos(case: PromptCase) -> None:
    with call(case):
        ask(case, "share", "left")
        started = open_picker_of_macos(case, "left", SCREEN)
        case.desktop.key("escape")
        refused = case.site.wait(CALLER, "share-refused", since=started, timeout=8)
        case.check("left: the page hears a no", refused and refused["data"]["error"] == "NotAllowedError",
                   refused and refused["data"])
        check_keyboard_is_back(case, "left")


def answer_question(case: PromptCase, number: int) -> None:
    sheet = wait_until(case.sheet, 10, 0.3)
    case.shoot(f"question {number}")
    if not sheet:
        raise BrowserError(f"Question {number} did not come")
    time.sleep(1)  # The sheet takes no yes in its first half second.
    if case.names(case.sheet() or {}, PICKER):
        case.press(MOVING)
    else:
        case.press("Allow")
        allow_system_prompt(case, f"question {number}")
    time.sleep(1)


def microphone_and_sharing(case: PromptCase) -> None:
    """Two questions of one page. Neither may push the other away."""
    moving_page(case)
    with call(case):
        started = case.click_page(CALLER, "microphone-and-share")
        microphone = case.site.wait(CALLER, "microphone", since=started, timeout=2)
        has_microphone = not microphone or microphone["data"].get("error") != "NotFoundError"
        for number in range(1, 3 if has_microphone else 2):
            answer_question(case, number)
        shared = case.site.wait(CALLER, "shared", since=started, timeout=10)
        case.check("the page may share the tab", shared, shared and shared["data"])
        answered = "the page gets an answer for the microphone"
        if has_microphone:
            microphone = case.site.wait(CALLER, "microphone", since=started, timeout=10)
            case.check(answered, microphone, microphone and microphone["data"])
        else:
            case.not_tested(answered, "this Mac has no microphone")


def close_the_caller(case: PromptCase) -> None:
    """Closing the page that shares ends it, also for macOS."""
    with call(case), sign_of_macos_goes_away(case, "closing the page"):
        share_entire_screen(case, "screen")
        case.check("the bar shows that the screen is shared", case.browser.element("Stop sharing"))
        close_with_mouse(case, CALLER)
        case.check("the bar goes away with the page",
                   wait_until(lambda: not case.browser.element("Stop sharing"), 8, 0.3))
        quiet = time.monotonic()
        time.sleep(3)
        late = case.site.events(OTHER, "frame", since=quiet)
        case.check("closing the page: no picture arrives any more", not late, len(late))


def run(browser: Browser, evidence: Evidence) -> None:
    cases: dict[str, Action] = {
        "call on the direct way": camera_only(""),
        "call through a server": camera_only("udp"),
        "call through a server without UDP": camera_only("tcp"),
        "sharing a tab with its sound": share_tab_with_sound,
        "sharing a tab without its sound": share_without_sound,
        "sharing a window": share_window,
        "sharing the screen": share_screen,
        "leaving the picker of macOS": leave_the_picker_of_macos,
        "sharing some seconds after the click": share_late,
        "sharing the tab of the call": share_own_tab,
        "sharing after a no": cancel_then_ask_again,
        "microphone and sharing at once": microphone_and_sharing,
        "closing the page that shares": close_the_caller,
    }
    run_prompt_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases.items()})
