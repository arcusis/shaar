# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Control-Tab goes to the last used tab, after every launch and in every window (#4086).

0.3.4 goes to the last used tab after some launches and to the next tab of the sidebar after others,
so the ten launches fail there unless all of them happen to agree. The tabs are clicked in an order
in which both rules never lead to the same tab.
"""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import center, same_frame, wait_until
from evidence import Evidence
from steps import Case, run_cases
from tabs import (check_on_screen, check_stays, click_tabs, close_with_mouse, comes_on_screen, on_screen, open_tabs,
                  quit_app)


PAGES = ("harbour", "kestrel", "lantern", "meadow")
OTHER_WINDOW = ("orchard", "pebble", "quarry")
VIDEO, DOCUMENT = "floating-video", "floating-document"
LAUNCHES = 10


def last_used_twice(case: Case) -> list[str | None]:
    """The tabs that two presses show after a click on meadow and then on kestrel."""
    click_tabs(case, "meadow", "kestrel")
    shown = []
    for expected in ("meadow", "kestrel"):
        case.desktop.key("tab", "ctrl")
        shown.append(expected if comes_on_screen(case, expected, 4) else on_screen(case, PAGES))
    return shown


def every_launch(case: Case) -> None:
    rounds = [last_used_twice(case)]
    for number in range(1, LAUNCHES + 1):
        quit_app(case)
        case.browser.launch()
        rounds.append(last_used_twice(case))
        case.shoot(f"launch-{number}")
    case.check(f"Control-Tab goes to the last used tab and back, also after {LAUNCHES} new launches",
               all(shown == ["meadow", "kestrel"] for shown in rounds), rounds)


def held_control(case: Case) -> None:
    order = ("harbour", "meadow", "kestrel")
    click_tabs(case, *order)
    case.desktop.hold_control("tab", "tab")
    check_on_screen(case, "two Tabs while Control is held go one tab further back", "harbour", PAGES)
    click_tabs(case, *order)
    case.desktop.hold_control("tab", "escape")
    check_stays(case, "Escape keeps the tab", "kestrel", PAGES)
    case.desktop.key("tab", "ctrl+shift")
    check_on_screen(case, "Control-Shift-Tab starts at the tab used longest ago", "lantern", PAGES)


def open_panel(case: Case) -> None:
    click_tabs(case, "meadow", "kestrel")
    case.desktop.key("l", "cmd")
    if not wait_until(lambda: case.browser.element("command-search"), 5):
        raise BrowserError("Command-L did not open the panel")
    case.desktop.key("tab", "ctrl")
    check_stays(case, "Control-Tab does not change the page behind the open panel", "kestrel", PAGES)
    case.look("panel")
    case.desktop.key("escape")


def two_windows(case: Case) -> None:
    click_tabs(case, "meadow", "kestrel")
    first = case.browser.window()["id"]
    case.desktop.key("n", "cmd")
    second = wait_until(lambda: next((item["id"] for item in case.browser.ordinary_windows()
                                      if item["id"] != first), None), 10)
    if not second:
        raise BrowserError("Command-N opened no window")
    case.browser.window_id = second
    try:
        open_tabs(case, OTHER_WINDOW)
        click_tabs(case, "orchard", "pebble")
        case.desktop.key("tab", "ctrl")
        check_on_screen(case, "the second window goes to its own last used tab", "orchard", OTHER_WINDOW)
        if not case.browser.bring_window_forward(first):
            raise BrowserError("The first window did not come forward")
        case.desktop.key("tab", "ctrl")
        check_on_screen(case, "the first window goes to its own last used tab", "meadow", PAGES)
        case.look("two-windows")
        case.browser.bring_window_forward(second)
        check_stays(case, "the second window keeps its tab meanwhile", "orchard", OTHER_WINDOW)
    finally:
        if case.browser.bring_window_forward(second):
            case.desktop.key("w", "cmd+shift")
        case.browser.window_id = None
        case.browser.bring_window_forward(first)


def back_to(case: Case, page: str) -> None:
    """Shows the page again after Control-Tab left it, and closes its tab."""
    if not on_screen(case, [page], 1):
        case.desktop.key("tab", "ctrl")
    if comes_on_screen(case, page):
        case.browser.close_tab()


def floating_video(case: Case) -> None:
    """A click on the video is a click on Shaar's own controls, which leave the keyboard with the browser window."""
    click_tabs(case, "harbour", "kestrel")
    case.browser.open(f"/windows.html?name={VIDEO}", VIDEO)
    playing = case.browser.click_page(VIDEO, "clip")
    if not case.site.wait(VIDEO, "playing", since=playing, timeout=8):
        raise BrowserError("The video does not play")
    case.browser.click_page(VIDEO, "video-pip")
    floating = wait_until(case.browser.floating_windows, 8)
    if not floating:
        raise BrowserError("The video did not float")
    video = floating[0]["frame"]
    case.desktop.click(video["x"] + video["width"] / 4, video["y"] + video["height"] * 0.85)  # Beside its buttons.
    time.sleep(0.5)
    case.look("floating")
    case.save("keyboard.json", case.browser.keyboard_window())
    case.desktop.key("tab", "ctrl")
    check_on_screen(case, "with the floating video in use, the tab of its window changes", "kestrel", (*PAGES, VIDEO))
    back_to(case, VIDEO)


def floating_document(case: Case) -> None:
    """Unlike a video, a floating document takes the keyboard from the browser window. 0.3.4 shows none (#3947)."""
    click_tabs(case, "harbour", "kestrel")
    case.browser.open(f"/windows.html?name={DOCUMENT}", DOCUMENT)
    case.browser.click_page(DOCUMENT, "document-pip")
    floating = wait_until(case.browser.floating_windows, 8)
    if floating:
        time.sleep(1)
        case.desktop.click(*center(floating[0]["frame"]))
        time.sleep(0.5)
    case.look("floating")
    focused = case.browser.keyboard_window() or {}
    has_keyboard = bool(floating) and "frame" in focused and same_frame(focused["frame"], floating[0]["frame"])
    case.check("a click gives the floating document the keyboard", has_keyboard, focused)
    case.desktop.key("tab", "ctrl")
    changed = comes_on_screen(case, "kestrel")
    case.check("with the floating document in use, the tab of its window changes", has_keyboard and changed,
               {"document has the keyboard": has_keyboard, "on screen": on_screen(case, (*PAGES, DOCUMENT))})
    back_to(case, DOCUMENT)


def closed_tab(case: Case) -> None:
    click_tabs(case, "harbour", "meadow", "kestrel")
    close_with_mouse(case, "meadow")
    case.desktop.key("tab", "ctrl")
    check_on_screen(case, "after the last used tab is closed, the one before it is next", "harbour", PAGES)


def run(browser: Browser, evidence: Evidence) -> None:
    open_tabs(Case(browser, evidence, "tab order"), PAGES)
    run_cases(browser, evidence, {
        "Control-Tab after every launch": every_launch,
        "Control-Tab with Control held": held_control,
        "Control-Tab while the panel is open": open_panel,
        "Control-Tab in two windows": two_windows,
        "Control-Tab with a floating video": floating_video,
        "Control-Tab after closing a tab": closed_tab,
        "Control-Tab with a floating document": floating_document})
