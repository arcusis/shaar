# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page brings the tab that it opened forward, some seconds after the last click.

The engine follows such a call for about five seconds after a click. A tab may then come forward inside its own window.
The app in front, the window in front and the windows on the screen must stay as they are, because the person has moved
on. Each case watches them for some seconds, because a window can come and go.

Two controls: the page only says that the time is up, and nothing changes. In its own window in front the tab does come
forward, so the call reaches the browser. Long after the click the engine ignores the call, and nothing may change.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from dataclasses import dataclass
import time

from browser import Browser, BrowserError
from desktop import center, overlap, wait_until
from evidence import Evidence
from steps import Case, run_cases, with_new_profile
from tabs import click_tabs, comes_on_screen, on_screen


OPENER, OPENED = "opener", "opened"
WATCH_SECONDS = 6
LATER_SECONDS = 25  # The page waits 4 or 15 seconds. A page behind others may be late.
BESIDE_OTHER_APP = {"x": 0, "y": 40, "width": 760, "height": 520}  # The other app has the right corner.
SECOND_WINDOW = {"x": 260, "y": 140, "width": 760, "height": 520}


@dataclass(frozen=True)
class Action:
    """What the page does, whether the click still counts then, and which tab its window must show afterwards."""

    button: str
    counts: bool
    front: str | None = None


class TwoWindows(Case):
    second_window = 0  # Only one case opens it.


def open_other_tab(case: Case) -> None:
    """The opener is on screen again afterwards, and the tab that it opened is behind it."""
    case.browser.open(f"/tab-opener.html?name={OPENER}", OPENER, "l")
    case.browser.click_page(OPENER, "open")
    if not comes_on_screen(case, OPENED, 15):
        raise BrowserError("The page opened no tab")
    click_tabs(case, OPENER)


def seen_now(case: Case) -> dict:
    """What a person can see: the app in front, and Shaar's windows from front to back."""
    session = case.desktop.session()
    return {"app": session["frontmost"], "pid": session["frontmostPID"],
            "windows": [{key: item[key] for key in ("id", "title", "frame")}
                        for item in case.browser.ordinary_windows()]}


def watch(case: Case) -> list[dict]:
    """Every different thing that could be seen during these seconds, in order."""
    seen: list[dict] = []
    end = time.monotonic() + WATCH_SECONDS
    while time.monotonic() < end:
        now = seen_now(case)
        if not seen or now != seen[-1]:
            seen.append(now)
        time.sleep(0.1)
    return seen


def judge(case: Case, before: dict, seen: list[dict]) -> None:
    known = {item["id"] for item in before["windows"]}
    added = [item for now in seen for item in now["windows"] if item["id"] not in known]
    front = before["windows"][0]["id"]
    case.check("the app in front stays in front", all(now["pid"] == before["pid"] for now in seen),
               [now["app"] for now in seen])
    case.check("no other window appears", not added, added)
    case.check("the front Shaar window stays the front one",
               all(now["windows"] and now["windows"][0]["id"] == front for now in seen),
               [[item["id"] for item in now["windows"]] for now in seen])


def wait_and_judge(case: Case, clicked_at: float, action: Action) -> None:
    """Looks before the page acts, and from the moment on that it does."""
    before = seen_now(case)
    if case.site.events(OPENER, "later", since=clicked_at):
        raise BrowserError("The page acted before the case was ready")
    later = case.site.wait(OPENER, "later", since=clicked_at, timeout=LATER_SECONDS)
    if not later:
        raise BrowserError("The page did not say that the time was up")
    seen = watch(case)
    case.look("after")
    shown = on_screen(case, [OPENED, OPENER])
    case.save("seen.json", {"before": before, "seen": seen, "tab on screen": shown})
    print(f"MEASURED {case.name}: tab on screen: {shown}, seen: {seen}", flush=True)
    case.check(f"control: the page acts while the click {'still' if action.counts else 'no longer'} counts",
               later["data"] == {"clicked": action.counts, "opened": True}, later["data"])
    if action.front:
        case.check(f"control: the {action.front} tab is on the screen", shown == action.front, shown)
    judge(case, before, seen)


# Each of these makes everything ready before the page is clicked, because the click counts for a few seconds only. It
# gives the step that moves the person on.

@contextlib.contextmanager
def nothing_else(_: Case) -> Iterator[Callable[[], None]]:
    """Shaar's only window stays in front."""
    yield lambda: None


@contextlib.contextmanager
def other_app(case: Case) -> Iterator[Callable[[], None]]:
    """A small window of another app beside Shaar's. The click on the page would bring a larger one over it."""
    case.desktop.place_window(case.browser.pid, case.browser.window()["frame"], BESIDE_OTHER_APP)
    with case.desktop.other_app("corner") as other:
        window = next(iter(case.desktop.windows(other.pid)), None)
        if not window:
            raise BrowserError("The other app shows no window")
        if overlap(window["frame"], case.browser.window()["frame"]):
            raise BrowserError("Shaar's window would cover the other app")

        def click() -> None:
            case.desktop.click(*center(window["frame"]))
            if not wait_until(lambda: case.desktop.session()["frontmostPID"] == other.pid, 3):
                raise BrowserError("The other app did not become active")

        yield click


@contextlib.contextmanager
def other_window(case: TwoWindows) -> Iterator[Callable[[], None]]:
    """The second window is smaller, so that the first one stays in view."""
    open_second_window(case)

    def bring_forward() -> None:
        if not case.browser.bring_window_forward(case.second_window):
            raise BrowserError("The second window did not come forward")

    yield bring_forward


def open_second_window(case: TwoWindows) -> None:
    first = case.browser.window()["id"]
    case.browser.open_window("cmd")
    case.second_window = case.browser.window_id
    case.desktop.place_window(case.browser.pid, case.browser.window()["frame"], SECOND_WINDOW)
    time.sleep(1)
    case.browser.window_id = first
    if not case.browser.bring_window_forward(first):
        raise BrowserError("The first window did not come forward")


def page_acts_later(action: Action,
                    in_front: Callable[[Case], contextlib.AbstractContextManager]) -> Callable[[Case], None]:
    def steps(case: Case) -> None:
        open_other_tab(case)
        with in_front(case) as move_on:
            clicked_at = time.monotonic()
            case.browser.click_page(OPENER, action.button)
            move_on()
            wait_and_judge(case, clicked_at, action)
    return with_new_profile(steps)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "the page does nothing": page_acts_later(Action("leave", True, OPENER), nothing_else),
        "its own window is in front": page_acts_later(Action("soon", True, OPENED), nothing_else),
        "another app is in front": page_acts_later(Action("soon", True), other_app),
        "another Shaar window is in front": page_acts_later(Action("soon", True), other_window),
        "long after the click": page_acts_later(Action("late", False, OPENER), other_app),
    }, TwoWindows)
