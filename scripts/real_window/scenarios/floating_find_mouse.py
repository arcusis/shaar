# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Real mouse clicks on the floating Find capsule buttons above a live page (#4609).

Verifies on macOS 26 whether mouse clicks arrive at the floating Find buttons (Next match,
Previous match, Done) without clicking through to the page underneath.
"""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from steps import Case, app_nodes, run_cases, with_new_profile
from tabs import open_page


PAGE = "find-mouse"
PATH = f"/find-mouse.html?name={PAGE}"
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


def page_clicks(case: Case, since: float) -> list[dict]:
    """Any pointer or trap-button event that leaked through to the page since the click began."""
    return [item for item in case.site.events(PAGE, since=since) if item["event"] in CLICK_EVENTS]


def floating_find_mouse_clicks(case: Case) -> None:
    open_page(case, PATH, PAGE, "l")
    case.desktop.key("f", "cmd")
    if not wait_until(lambda: case.browser.element(QUERY_FIELD), 6, 0.3):
        raise BrowserError("Command-F did not open the Find bar")

    case.desktop.type(TERM)
    initial = wait_until(lambda: match_status(case, 1, TOTAL_MATCHES), 6, 0.3)
    case.look("opened")
    case.check("Command-F shows the first match of three", bool(initial), initial)

    next_btn = require_button(case, NEXT_BUTTON)
    before_next = time.monotonic()
    case.desktop.click(*center(next_btn["frame"]))
    second = wait_until(lambda: match_status(case, 2, TOTAL_MATCHES), 6, 0.3)
    time.sleep(0.5)
    leaked_next = page_clicks(case, before_next)
    case.look("after-next")
    case.check("mouse click on Next match advances to 2 of 3", bool(second),
               {"button": next_btn["frame"], "status": second, "leaked": leaked_next})
    case.check("mouse click on Next match does not reach the page underneath", not leaked_next, leaked_next)

    prev_btn = require_button(case, PREVIOUS_BUTTON)
    before_prev = time.monotonic()
    case.desktop.click(*center(prev_btn["frame"]))
    first_again = wait_until(lambda: match_status(case, 1, TOTAL_MATCHES), 6, 0.3)
    time.sleep(0.5)
    leaked_prev = page_clicks(case, before_prev)
    case.look("after-previous")
    case.check("mouse click on Previous match returns to 1 of 3", bool(first_again),
               {"button": prev_btn["frame"], "status": first_again, "leaked": leaked_prev})
    case.check("mouse click on Previous match does not reach the page underneath", not leaked_prev, leaked_prev)

    close_btn = require_button(case, CLOSE_BUTTON)
    before_close = time.monotonic()
    case.desktop.click(*center(close_btn["frame"]))
    closed = wait_until(lambda: not case.browser.element(QUERY_FIELD), 6, 0.3)
    time.sleep(0.5)
    leaked_close = page_clicks(case, before_close)
    case.look("after-close")
    case.check("mouse click on Close dismisses the Find capsule", bool(closed),
               {"button": close_btn["frame"], "leaked": leaked_close})
    case.check("mouse click on Close does not reach the page underneath", not leaked_close, leaked_close)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "floating find capsule mouse clicks": with_new_profile(floating_find_mouse_clicks),
    })
