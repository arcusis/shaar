# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Typing goes to the open command panel or find field of the window in front (#4101).

0.3.4 loses the typing after a return to a window whose field was open while another field had the
keyboard: the two-window cases and the one with Settings fail. The other cases should pass there.
A panel without the keyboard does not even close with Escape, so every case starts with a new profile.
Windows change with Command-` because a click outside the panel closes it (#4097).
"""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.session import close_settings
from steps import Case, run_cases, wait_for_control, with_new_profile
from tabs import window_of_tab


FIRST, SECOND = "typing-one", "typing-two"
SEARCH, FIND = "command-search", "Find in page"
QUICK_ROUNDS = 10


def open_page(case: Case, name: str) -> None:
    """Replaces the page of the tab, so that one page of each name reports."""
    case.browser.open(f"/controls.html?name={name}", name, "l")


def window_nodes(case: Case, page: str) -> list[dict]:
    """The elements of the window that has this page."""
    window = window_of_tab(case.browser, f"Page {page}")
    if not window:
        raise BrowserError(f"No window has the tab Page {page}")
    return list(walk(window))


def field_text(case: Case, page: str, field: str) -> str | None:
    """The text of the panel or find field in the window that has this page. None without such a field."""
    found = next((node for node in window_nodes(case, page)
                  if field in (node.get("identifier"), node.get("label"))), None)
    return found and found.get("value", "")


def check_text(case: Case, check: str, page: str, field: str, expected: str) -> None:
    wait_until(lambda: field_text(case, page, field) == expected, 3, 0.2)
    text = field_text(case, page, field)
    case.check(check, text == expected, {"expected": expected, "field": text})


def open_field(case: Case, page: str, key: str, field: str) -> None:
    case.desktop.key(key, "cmd")
    if not wait_until(lambda: field_text(case, page, field) is not None, 6):
        raise BrowserError(f"Command-{key.upper()} opened no field in the window of {page}")


def next_window(case: Case, window: int) -> None:
    case.desktop.key("`", "cmd")
    if not wait_until(lambda: case.browser.window_is_front(window), 5):
        raise BrowserError("Command-` did not bring the other window forward")


@contextlib.contextmanager
def second_window(case: Case) -> Iterator[tuple[int, int]]:
    """Opens a window with the second page, gives the numbers of both windows, and closes it at the end."""
    first = case.browser.window()["id"]
    case.desktop.key("n", "cmd")
    second = wait_until(lambda: next((item["id"] for item in case.browser.ordinary_windows()
                                      if item["id"] != first), None), 10)
    if not second:
        raise BrowserError("Command-N opened no window")
    case.browser.window_id = second
    try:
        open_page(case, SECOND)
        yield first, second
    finally:
        if case.browser.bring_window_forward(second):
            case.desktop.key("escape")
            case.desktop.key("w", "cmd+shift")
        case.browser.window_id = None
        case.browser.bring_window_forward(first)
        case.desktop.key("escape")


def two_windows(case: Case, key: str, field: str) -> None:
    """Types in one window, then in the other, returns and goes on typing."""
    open_page(case, FIRST)
    with second_window(case) as (first, second):
        next_window(case, first)
        open_field(case, FIRST, key, field)
        case.desktop.type("abc")
        next_window(case, second)
        open_field(case, SECOND, key, field)
        case.desktop.type("x")
        check_text(case, "typing reaches the second window", SECOND, field, "x")
        next_window(case, first)
        case.desktop.type("d")
        case.look("back-in-the-first-window")
        check_text(case, "typing goes on in the first window after the return", FIRST, field, "abcd")
        check_text(case, "the second window keeps its text", SECOND, field, "x")


def panels(case: Case) -> None:
    two_windows(case, "t", SEARCH)


def find_fields(case: Case) -> None:
    two_windows(case, "f", FIND)


def settings(case: Case) -> None:
    open_page(case, FIRST)
    open_field(case, FIRST, "t", SEARCH)
    case.desktop.type("abc")
    case.desktop.key("comma", "cmd")
    case.browser.click_control("settings.section.general")
    sites = wait_for_control(case, "settings-never-sleep-hosts")
    case.desktop.click(*center(sites["frame"]))
    case.desktop.type("heron.example")
    time.sleep(0.5)
    text = (case.browser.element("settings-never-sleep-hosts") or {}).get("value", "")
    case.look("settings")
    case.check("typing stays in Settings while it is in front", text == "heron.example", text)
    check_text(case, "the panel behind Settings keeps its text", FIRST, SEARCH, "abc")
    close_settings(case.browser)
    time.sleep(0.5)
    case.desktop.type("d")
    check_text(case, "typing goes to the panel again after Settings closes", FIRST, SEARCH, "abcd")
    case.desktop.key("escape")


def page_field(case: Case) -> None:
    open_page(case, FIRST)
    open_field(case, FIRST, "f", FIND)
    case.desktop.type("lock")
    clicked = case.browser.click_page(FIRST, "field")
    case.desktop.type("heron")
    typed = wait_until(lambda: next((item for item in case.site.events(FIRST, "typed", since=clicked)
                                     if item["data"]["value"] == "heron"), None), 3)
    case.check("after a click in the page, letters stay in its field", bool(typed))
    check_text(case, "the find field keeps its text", FIRST, FIND, "lock")
    case.desktop.click(*center(wait_for_control(case, FIND)["frame"]))
    case.desktop.key("escape")


def whole_address(case: Case) -> None:
    open_page(case, FIRST)
    open_field(case, FIRST, "l", SEARCH)
    before = field_text(case, FIRST, SEARCH) or ""
    case.check("Command-L shows the page's address", FIRST in before, before)
    case.desktop.type("z")
    check_text(case, "the whole address is selected, so one letter replaces it", FIRST, SEARCH, "z")
    case.desktop.key("escape")


def quick_opening(case: Case) -> None:
    open_page(case, FIRST)
    for _ in range(QUICK_ROUNDS):
        case.desktop.key("t", "cmd")
        case.desktop.key("escape")
    wait_until(lambda: field_text(case, FIRST, SEARCH) is None, 4)
    open_field(case, FIRST, "t", SEARCH)
    case.desktop.type("heron")
    check_text(case, "after ten quick openings, typing still reaches the panel", FIRST, SEARCH, "heron")
    case.desktop.key("escape")


def run(browser: Browser, evidence: Evidence) -> None:
    cases = {
        "command panel in two windows": panels,
        "find field in two windows": find_fields,
        "command panel and Settings": settings,
        "find field and a page field": page_field,
        "address selected by Command-L": whole_address,
        "panel opened and closed quickly": quick_opening}
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases.items()})
