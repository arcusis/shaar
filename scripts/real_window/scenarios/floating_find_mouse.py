# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Real mouse clicks on the floating Find capsule buttons above a live page (#4609).

Verifies on macOS 26 and Xcode 27 that mouse clicks arrive at the floating Find buttons
(Next match, Previous match, Done) without clicking through to the page underneath across:
- Chromium single-page view
- macOS web engine (WebKit) single-page view
- Split View on both left and right panes
"""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from page_engine import WEBKIT, check_engine, open_player, with_player_site
from scenarios.command_panel_clicks import PANES, open_split_view, pane_address
from scenarios.pane_sizes import panes_on_screen
from steps import Case, app_nodes, run_cases, use_language, with_new_profile
from tabs import open_page, quit_app


PAGE = "find-mouse"
FILE = "find-mouse.html"
PATH = f"/{FILE}?name={PAGE}"
TERM = "albatross"
TOTAL_MATCHES = 3
QUERY_FIELD = "page-find-query"
NEXT_BUTTON = "Next match"
PREVIOUS_BUTTON = "Previous match"
CLOSE_BUTTON = "Done"
CLICK_EVENTS = ("underneath", "mousedown", "mouseup", "click")


def visible_button(case: Case, label: str) -> dict | None:
    """Finds a visible AXButton with the given accessibility label outside the menu bar."""
    for node in app_nodes(case):
        frame = node.get("frame")
        if (node.get("role") == "AXButton"
                and node.get("label") == label
                and frame and frame.get("width", 0) > 0 and frame.get("height", 0) > 0):
            return node
    return None


def require_button(case: Case, label: str, timeout: float = 6) -> dict:
    button = wait_until(lambda: visible_button(case, label), timeout, 0.3)
    if not button:
        raise BrowserError(f"No visible button named {label!r} in the Find bar")
    return button


def match_status(case: Case, active: int, total: int) -> dict | None:
    """Matches either the accessibility label ('1 of 3') or compact text ('1 / 3')."""
    return case.browser.element(f"{active} of {total}") or case.browser.element(f"{active} / {total}")


def page_clicks(case: Case, since: float, pages: tuple[str, ...] = (PAGE,)) -> list[dict]:
    """Any pointer or trap-button event that leaked through to the page(s) since the click began."""
    return [
        {"page": page, **item}
        for page in pages
        for item in case.site.events(page, since=since)
        if item["event"] in CLICK_EVENTS
    ]


def latest_selected_paragraph(case: Case, page: str, since: float = 0) -> str:
    """The most recent paragraph id reported by selectionchange on this page."""
    events = [item for item in case.site.events(page, "selection", since=since)
              if item.get("data", {}).get("paragraph")]
    return events[-1]["data"]["paragraph"] if events else ""


def exercise_counted_find_clicks(
    case: Case, label: str, watch_pages: tuple[str, ...] = (PAGE,), pane_frame: dict | None = None
) -> None:
    """Opens Find, types TERM, and drives Next / Previous / Close with real mouse clicks."""
    case.desktop.key("f", "cmd")
    if not wait_until(lambda: case.browser.element(QUERY_FIELD), 6, 0.3):
        raise BrowserError(f"Command-F did not open the Find bar ({label})")

    case.desktop.type(TERM)
    initial = wait_until(lambda: match_status(case, 1, TOTAL_MATCHES), 6, 0.3)
    case.look(f"{label}-opened")
    case.check(f"{label}: Command-F shows the first match of three", bool(initial), initial)

    next_btn = require_button(case, NEXT_BUTTON)
    if pane_frame:
        btn_x, _ = center(next_btn["frame"])
        in_pane = pane_frame["x"] <= btn_x <= pane_frame["x"] + pane_frame["width"]
        case.check(f"{label}: Find capsule is positioned inside its own split pane",
                   in_pane, {"button": next_btn["frame"], "pane": pane_frame})

    before_next = time.monotonic()
    case.desktop.click(*center(next_btn["frame"]))
    second = wait_until(lambda: match_status(case, 2, TOTAL_MATCHES), 6, 0.3)
    time.sleep(0.5)
    leaked_next = page_clicks(case, before_next, watch_pages)
    case.look(f"{label}-after-next")
    case.check(f"{label}: mouse click on Next match advances to 2 of 3", bool(second),
               {"button": next_btn["frame"], "status": second, "leaked": leaked_next})
    case.check(f"{label}: mouse click on Next match does not reach the page underneath",
               not leaked_next, leaked_next)

    prev_btn = require_button(case, PREVIOUS_BUTTON)
    before_prev = time.monotonic()
    case.desktop.click(*center(prev_btn["frame"]))
    first_again = wait_until(lambda: match_status(case, 1, TOTAL_MATCHES), 6, 0.3)
    time.sleep(0.5)
    leaked_prev = page_clicks(case, before_prev, watch_pages)
    case.look(f"{label}-after-previous")
    case.check(f"{label}: mouse click on Previous match returns to 1 of 3", bool(first_again),
               {"button": prev_btn["frame"], "status": first_again, "leaked": leaked_prev})
    case.check(f"{label}: mouse click on Previous match does not reach the page underneath",
               not leaked_prev, leaked_prev)

    close_btn = require_button(case, CLOSE_BUTTON)
    if label == "chromium":
        case.desktop.click(*center(case.browser.control(QUERY_FIELD)["frame"]))
        case.desktop.key("a", "cmd")
        case.desktop.type("walrus")
        no_matches = wait_until(lambda: case.browser.element("No matches"), 6, 0.3)
        case.look("chromium-no-matches")
        case.check("chromium: missing term shows No matches", bool(no_matches), no_matches)
        close_btn = require_button(case, CLOSE_BUTTON)

    before_close = time.monotonic()
    case.desktop.click(*center(close_btn["frame"]))
    closed = wait_until(lambda: not case.browser.element(QUERY_FIELD), 6, 0.3)
    time.sleep(0.5)
    leaked_close = page_clicks(case, before_close, watch_pages)
    case.look(f"{label}-after-close")
    case.check(f"{label}: mouse click on Close dismisses the Find capsule", bool(closed),
               {"button": close_btn["frame"], "leaked": leaked_close})
    case.check(f"{label}: mouse click on Close does not reach the page underneath",
               not leaked_close, leaked_close)


def floating_find_chromium(case: Case) -> None:
    open_page(case, PATH, PAGE, "l")
    exercise_counted_find_clicks(case, "chromium")


def floating_find_webkit(case: Case) -> None:
    open_player(case, PAGE, FILE, "l")
    check_engine(case, "control: page runs in macOS web engine", PAGE, WEBKIT)

    started = time.monotonic()
    case.desktop.key("f", "cmd")
    if not wait_until(lambda: case.browser.element(QUERY_FIELD), 6, 0.3):
        raise BrowserError("Command-F did not open the Find bar in macOS web engine")

    case.desktop.type(TERM)
    found = wait_until(lambda: case.browser.element("Found"), 6, 0.3)
    first_para = wait_until(lambda: latest_selected_paragraph(case, PAGE, started), 6, 0.3) or ""
    case.look("webkit-opened")
    case.check("webkit: Command-F finds the term and shows Found", bool(found),
               {"status": found, "paragraph": first_para})

    next_btn = require_button(case, NEXT_BUTTON)
    before_next = time.monotonic()
    case.desktop.click(*center(next_btn["frame"]))
    second_para = wait_until(
        lambda: (p := latest_selected_paragraph(case, PAGE, before_next)) and p != first_para and p,
        6, 0.3,
    ) or ""
    time.sleep(0.5)
    leaked_next = page_clicks(case, before_next)
    case.look("webkit-after-next")
    case.check("webkit: mouse click on Next match moves selection to another match", bool(second_para),
               {"button": next_btn["frame"], "before": first_para, "after": second_para, "leaked": leaked_next})
    case.check("webkit: mouse click on Next match does not reach the page underneath",
               not leaked_next, leaked_next)

    prev_btn = require_button(case, PREVIOUS_BUTTON)
    before_prev = time.monotonic()
    case.desktop.click(*center(prev_btn["frame"]))
    back_para = wait_until(
        lambda: (p := latest_selected_paragraph(case, PAGE, before_prev)) and p == first_para and p,
        6, 0.3,
    ) or ""
    time.sleep(0.5)
    leaked_prev = page_clicks(case, before_prev)
    case.look("webkit-after-previous")
    case.check("webkit: mouse click on Previous match returns selection to the first match", bool(back_para),
               {"button": prev_btn["frame"], "expected": first_para, "after": back_para, "leaked": leaked_prev})
    case.check("webkit: mouse click on Previous match does not reach the page underneath",
               not leaked_prev, leaked_prev)

    close_btn = require_button(case, CLOSE_BUTTON)
    if label == "chromium":
        case.desktop.click(*center(case.browser.control(QUERY_FIELD)["frame"]))
        case.desktop.key("a", "cmd")
        case.desktop.type("walrus")
        no_matches = wait_until(lambda: case.browser.element("No matches"), 6, 0.3)
        case.look("chromium-no-matches")
        case.check("chromium: missing term shows No matches", bool(no_matches), no_matches)
        close_btn = require_button(case, CLOSE_BUTTON)

    before_close = time.monotonic()
    case.desktop.click(*center(close_btn["frame"]))
    closed = wait_until(lambda: not case.browser.element(QUERY_FIELD), 6, 0.3)
    time.sleep(0.5)
    leaked_close = page_clicks(case, before_close)
    case.look("webkit-after-close")
    case.check("webkit: mouse click on Close dismisses the Find capsule", bool(closed),
               {"button": close_btn["frame"], "leaked": leaked_close})
    case.check("webkit: mouse click on Close does not reach the page underneath",
               not leaked_close, leaked_close)


def focus_split_pane(case: Case, pane: str) -> dict:
    """Clicks safely below the top trap button inside one split pane and waits for focus."""
    panes = panes_on_screen(case.desktop.tree(case.browser.pid))
    frame = panes.get(pane)
    if not frame:
        address = pane_address(case, pane)
        if not address:
            raise BrowserError(f"Split pane {pane!r} not found")
        frame = address["frame"]
    click_x = frame["x"] + frame["width"] * 0.5
    click_y = frame["y"] + min(260, frame["height"] * 0.6)
    case.desktop.click(click_x, click_y)
    if not wait_until(lambda: (state := case.site.state(pane)) and state.get("focused"), 6, 0.3):
        raise BrowserError(f"Split pane {pane!r} did not take focus")
    time.sleep(0.3)
    return panes.get(pane) or frame


def floating_find_split_both_sides(case: Case) -> None:
    open_split_view(case, file=FILE)
    for side, pane in (("split-left", PANES[0]), ("split-right", PANES[1])):
        pane_frame = focus_split_pane(case, pane)
        exercise_counted_find_clicks(case, side, watch_pages=PANES, pane_frame=pane_frame)

    # Narrow split pane (~300pt) screenshot and bounds verification.
    window = case.browser.window()
    if window:
        target = {**window["frame"], "width": 780, "height": 540}
        case.desktop.place_window(case.browser.pid, window["frame"], target)
        time.sleep(0.8)
    narrow_frame = focus_split_pane(case, PANES[1])
    case.desktop.key("f", "cmd")
    if wait_until(lambda: case.browser.element(QUERY_FIELD), 6, 0.3):
        case.desktop.type(TERM)
        wait_until(lambda: match_status(case, 1, TOTAL_MATCHES), 6, 0.3)
        close_btn = require_button(case, CLOSE_BUTTON)
        fits_pane = (close_btn["frame"]["x"] + close_btn["frame"]["width"]
                     <= narrow_frame["x"] + narrow_frame["width"] + 2)
        case.look("narrow-300pt-split")
        case.check("narrow split pane keeps floating Find capsule inside pane bounds",
                   fits_pane, {"close": close_btn["frame"], "pane": narrow_frame})
        case.desktop.click(*center(close_btn["frame"]))
        wait_until(lambda: not case.browser.element(QUERY_FIELD), 6, 0.3)


def set_dark_mode(enabled: bool) -> None:
    value = "true" if enabled else "false"
    subprocess.run(
        ["osascript", "-e",
         f'tell application "System Events" to tell appearance preferences to set dark mode to {value}'],
        check=True,
    )


def floating_find_dark_mode(case: Case) -> None:
    set_dark_mode(True)
    try:
        time.sleep(0.6)
        open_page(case, PATH, PAGE, "l")
        case.desktop.key("f", "cmd")
        if not wait_until(lambda: case.browser.element(QUERY_FIELD), 6, 0.3):
            raise BrowserError("Command-F did not open the Find bar in dark mode")
        case.desktop.type(TERM)
        initial = wait_until(lambda: match_status(case, 1, TOTAL_MATCHES), 6, 0.3)
        case.look("dark-1-of-3")
        case.check("dark mode: Command-F shows the first match of three", bool(initial), initial)
    finally:
        set_dark_mode(False)
        time.sleep(0.4)


def floating_find_hebrew(case: Case) -> None:
    quit_app(case)
    use_language(case.browser, "he")
    case.browser.launch()
    open_page(case, PATH, PAGE, "l")
    case.desktop.key("f", "cmd")
    if not wait_until(lambda: case.browser.element(QUERY_FIELD), 6, 0.3):
        raise BrowserError("Command-F did not open the Find bar in Hebrew")
    case.desktop.type(TERM)
    initial = wait_until(lambda: case.browser.element("1 / 3"), 6, 0.3)
    time.sleep(0.4)
    case.look("hebrew-rtl")
    case.check("hebrew: Command-F shows 1 / 3 in RTL floating capsule", bool(initial), initial)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "floating find capsule mouse clicks in Chromium": with_new_profile(floating_find_chromium),
        "floating find capsule mouse clicks in macOS web engine": with_player_site(floating_find_webkit),
        "floating find capsule mouse clicks in split view": with_new_profile(floating_find_split_both_sides),
        "floating find capsule in dark mode": with_new_profile(floating_find_dark_mode),
        "floating find capsule in Hebrew": with_new_profile(floating_find_hebrew),
    })
