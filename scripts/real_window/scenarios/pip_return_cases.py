# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Real-window checks for automatic picture-in-picture return edge cases (#4039, #4073).

0.3.4 can leave the floating video open after the return to the desktop with Finder active.
1. Another app side by side with the Shaar page still visible (PiP must not steal keyboard).
2. Only the Finder desktop active with no Finder window in front (PiP closes without activating Shaar).
3. Two displays when the runner provides them (honest not_tested on single-display runners).
4. A Mini window playing video across macOS Space departure and return.
"""

from __future__ import annotations

from collections.abc import Callable
import subprocess
import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, wait_until
from evidence import Evidence
from scenarios.departures import (
    HOLD_SECONDS,
    VIDEO,
    Departure,
    another_space,
    another_space_that_closes,
)
from scenarios.fullscreen_rounds import Place, open_player
from space_order import app_times, read_log
from steps import Case, run_cases, with_new_profile


SIDE_ROUNDS = 3
FINDER_ROUNDS = 3
MINI_CLOSING_ROUNDS = 5
MINI_SWITCH_ROUNDS = 2


def click_uncovered_browser(browser: Browser, other_pid: int) -> None:
    """Clicks the visible left side of the browser window, clear of the sidebar and the side-by-side app."""
    window = wait_until(browser.window, 5)
    if not window:
        raise BrowserError("The browser window is not on screen")
    frame = window["frame"]
    other = next(iter(browser.desktop.windows(other_pid)), None)
    right_limit = other["frame"]["x"] - 40 if other else frame["x"] + frame["width"] / 2
    x = max(frame["x"] + 260, min(frame["x"] + frame["width"] / 2, right_limit))
    y = frame["y"] + frame["height"] - 60
    browser.desktop.click(x, y)


def finder_pid(browser: Browser) -> int:
    pids = browser.desktop.call("pid", "com.apple.finder") or []
    if not pids:
        raise DesktopError("Finder is not running")
    return pids[0]


def normal_finder_windows(browser: Browser) -> list[dict]:
    return [item for item in browser.desktop.windows() if item["owner"] == "Finder" and item["layer"] == 0]


def side_by_side_other_app(browser: Browser, evidence: Evidence) -> None:
    """Another app sits beside a still-visible Shaar page; PiP must not steal focus or typing from it.

    Contract (#4039, WindowPresence.swift): on a single display, `other_app("side")` is a normal
    `layer == 0` window ordered above Shaar in WindowServer z-order even though it sits side by
    side on the right half and leaves Shaar's left half drawn. `WindowReport.hasNormalWindowInFront`
    is therefore true (`lostKeyboard == true`), so automatic PiP opens while the other app keeps
    activation and keyboard input.
    """
    departure = Departure(browser, evidence, "side-by-side other app", VIDEO, False)
    departure.start()
    for number in range(1, SIDE_ROUNDS + 1):
        label = f"round {number}"
        started = time.monotonic()
        with browser.desktop.other_app("side") as other:
            initial_field = wait_until(
                lambda: browser.desktop.find(other.pid, identifier="other-app-field"), 5
            )
            if initial_field and "frame" in initial_field:
                browser.desktop.click(*center(initial_field["frame"]))
                time.sleep(0.3)
            on_screen = browser.desktop.windows()
            other_idx = next((i for i, item in enumerate(on_screen)
                              if item["pid"] == other.pid and item["layer"] == 0), None)
            browser_idx = next((i for i, item in enumerate(on_screen)
                                if item["pid"] == browser.pid and item["layer"] == 0), None)
            departure.view.check(
                f"the side-by-side app is a normal window in front of Shaar ({label})",
                other_idx is not None and browser_idx is not None and other_idx < browser_idx,
                {"otherIndex": other_idx, "browserIndex": browser_idx},
            )
            departure.check_away(label, started)
            expected = f"sidecheck{number}"
            session_away = browser.desktop.session()
            departure.view.check(
                f"another app stays active while picture-in-picture is open ({label})",
                session_away["frontmostPID"] == other.pid,
                {"frontmost": session_away["frontmost"], "frontmostPID": session_away["frontmostPID"],
                 "otherPID": other.pid},
            )
            browser.desktop.type(expected)
            time.sleep(0.5)
            departure.view.shoot(f"{label}-typed")
            field = browser.desktop.find(other.pid, identifier="other-app-field")
            typed = (field or {}).get("value", "")
            session_after_type = browser.desktop.session()
            departure.view.check(
                f"typing still reaches the other app while picture-in-picture is open ({label})",
                typed == expected and session_after_type["frontmostPID"] == other.pid,
                {"expected": expected, "typed": typed, "frontmost": session_after_type["frontmost"]},
            )

            returned = time.monotonic()
            click_uncovered_browser(browser, other.pid)
            closed = wait_until(lambda: not departure.floating(), 8)
            time.sleep(1)
            departure.view.shoot(f"{label}-back")
            state = browser.site.state(VIDEO.page)
            departure.view.check(
                f"returning closes it ({label})",
                bool(closed and state and not state["pictureInPicture"] and not departure.floating()
                     and not state["video"]["paused"]),
                {"events": departure.events(returned), "floating": departure.floating(),
                 "video": state and state["video"]},
            )
            departure.view.check(
                f"clicking the visible browser gives it the keyboard ({label})",
                bool(wait_until(browser.has_keyboard, 4)),
                {"frontmost": browser.desktop.session()["frontmost"], "keyboard": browser.keyboard_window()},
            )


def activate_finder(browser: Browser, finder: int) -> bool:
    """Makes Finder the active app. It has no window, so nothing else changes."""
    def active() -> bool:
        return browser.desktop.session()["frontmostPID"] == finder

    browser.desktop.activate(finder)
    if not wait_until(active, 2):
        subprocess.run(["osascript", "-e", 'tell application "Finder" to activate'], check=True)
    return bool(wait_until(active, 5))


def record_return(departure: Departure, label: str, returned: float) -> dict:
    """Which app became active at what time, and when the page was visible again, in milliseconds."""
    left = time.time() - (time.monotonic() - returned)  # The watcher and the page have the time of day.
    visible = next((item["ms"] for item in departure.page_reports(left) if item["ms"] >= 0
                    and item["event"] == "visibilitychange" and not item["state"]["hidden"]), None)
    found = {"apps": app_times(read_log(departure.log.read_text(encoding="utf-8")), left),
             "page visible": visible, "page": departure.events(returned)}
    departure.view.save(f"{label}-return.json", found)
    return found


def check_not_activated(departure: Departure, label: str, finder_was_active: bool, closed: bool,
                        found: dict) -> None:
    """The video closes once the page is visible again. If Shaar is only active before that, something else did it."""
    view, name = departure.view, f"closing picture-in-picture does not activate Shaar ({label})"
    shaar = departure.browser.info["CFBundleName"]
    activated = [item["ms"] for item in found["apps"] if (item["app"], item["event"]) == (shaar, "active")]
    visible = found["page visible"]
    if not closed:
        view.not_tested(name, "the video did not close")
    elif not finder_was_active:
        view.not_tested(name, "Finder did not become the active app before the return")
    elif activated and (visible is None or max(activated) < visible):
        view.not_tested(name, f"Shaar was active before its page was visible again: {found}")
    else:
        frontmost = departure.browser.desktop.session()["frontmost"]
        view.check(name, not activated and frontmost == "Finder", {**found, "frontmost": frontmost})


def return_to_finder(departure: Departure, label: str, other: subprocess.Popen, finder: int) -> None:
    """Finder is active before the other app ends. Otherwise macOS has to choose the next app, and chooses Shaar."""
    browser, returned = departure.browser, time.monotonic()
    finder_was_active = activate_finder(browser, finder)
    other.terminate()
    other.wait(10)
    closed = wait_until(lambda: not departure.floating(), 8)
    time.sleep(1)
    departure.view.shoot(f"{label}-back")
    state = browser.site.state(VIDEO.page)
    found = record_return(departure, label, returned)
    closed = departure.view.check(
        f"returning closes picture-in-picture ({label})",
        bool(closed and state and not state["pictureInPicture"] and not departure.floating()),
        {**found, "floating": departure.floating(), "keyboard": browser.keyboard_window()},
    )
    check_not_activated(departure, label, finder_was_active, closed, found)


def finder_desktop_only(browser: Browser, evidence: Evidence) -> None:
    """Only the Finder desktop is active (no Finder window in front); PiP closes on return without activating Shaar.

    Contract (#4039, WindowPresence.swift): unlike `other_app("side")`, activating the Finder
    desktop with zero `layer == 0` Finder windows leaves no normal window or modal panel above
    Shaar (the desktop backdrop is excluded by `.excludeDesktopElements` and sits at `layer < 0`).
    `WindowReport.hasNormalWindowInFront` is therefore false while Shaar is drawn on the active
    Space, so Shaar counts as on screen and closes PiP without taking activation from Finder.
    """
    departure = Departure(browser, evidence, "Finder desktop active", VIDEO, False)
    departure.start()
    finder = finder_pid(browser)
    for number in range(1, FINDER_ROUNDS + 1):
        label = f"round {number}"
        finder_windows = normal_finder_windows(browser)
        departure.view.check(f"Finder has no normal window in front ({label})", not finder_windows, finder_windows)
        activated = activate_finder(browser, finder)
        time.sleep(2)
        departure.view.shoot(f"{label}-finder-before")
        state = browser.site.state(VIDEO.page)
        departure.view.check(
            f"activating Finder desktop alone does not open picture-in-picture ({label})",
            bool(activated and state and not state["pictureInPicture"] and not departure.floating()),
            {"frontmost": browser.desktop.session()["frontmost"], "floating": departure.floating()},
        )

        departure.log = departure.view.path(f"{label}-macos.jsonl")
        with browser.desktop.watch(browser.pid, departure.log, everywhere=True):
            started = time.monotonic()
            with browser.desktop.other_app("space") as other:
                departure.check_away(label, started, "leaving to another Space")
                return_to_finder(departure, label, other, finder)


def two_displays(browser: Browser, evidence: Evidence) -> None:
    """Checks multi-display presence if two displays exist; otherwise records honest not_tested."""
    screens = browser.desktop.session()["screens"]
    evidence.save("two displays", "screens.json", screens)
    if len(screens) < 2:
        evidence.not_tested("two displays", "multi-display automatic picture-in-picture",
                            "runner has only 1 display")
        return

    departure = Departure(browser, evidence, "two displays", VIDEO, False)
    departure.start()
    started = time.monotonic()
    with browser.desktop.other_app("side") as other:
        time.sleep(HOLD_SECONDS)
        departure.view.shoot("two-displays-away")
        state = browser.site.state(VIDEO.page)
        session = browser.desktop.session()
        departure.view.check(
            "another app stays active without automatic picture-in-picture on two displays",
            bool(session["frontmostPID"] == other.pid and state and not state["pictureInPicture"]
                 and not departure.floating()),
            {"screens": len(screens), "frontmost": session["frontmost"], "floating": departure.floating(),
             "events": departure.events(started)},
        )


def mini_window_space_return(browser: Browser, evidence: Evidence) -> None:
    """A Mini window playing video opens PiP on Space departure and closes it cleanly on Space return."""
    place = Place("Mini window", VIDEO, "cmd+alt")
    open_player(browser, place)
    departure = Departure(browser, evidence, "Mini window Space return", place.video, False)
    if not departure.view.start_video():
        raise BrowserError("The video did not play in the Mini window")
    for number in range(1, MINI_CLOSING_ROUNDS + 1):
        departure.round(number, another_space_that_closes)
    for offset in range(1, MINI_SWITCH_ROUNDS + 1):
        departure.round(MINI_CLOSING_ROUNDS + offset, another_space)


CASES = {
    "side-by-side other app": side_by_side_other_app,
    "Finder desktop active": finder_desktop_only,
    "two displays": two_displays,
    "Mini window Space return": mini_window_space_return,
}


def as_case(action: Callable[[Browser, Evidence], None]) -> Callable[[Case], None]:
    return with_new_profile(lambda case: action(case.browser, case.evidence))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {name: as_case(action) for name, action in CASES.items()})
