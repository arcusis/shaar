# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Clicking the localhost error pill over a Chromium page opens the Local issues popover (#4578).

On macOS 26, the Capsule().strokeBorder(...) overlay on LocalhostErrorPill intercepted pointer
hit-testing across the capsule interior without .allowsHitTesting(false). Marking the border
overlay non-hit-testing and presenting Local issues in a native NSPopover lets a direct click
open Local issues and launch Console.
"""

from __future__ import annotations

import time

from browser import Browser
from desktop import center, wait_until
from evidence import Evidence
from steps import Case, app_nodes, run_cases


EXPECTED_ERRORS = 2
PILL_LABEL = f"Local errors: {EXPECTED_ERRORS}"
POPOVER_TITLE = "Local issues"
OPEN_CONSOLE = "Open Console"
OPEN_NETWORK = "Open Network"
CLOSE_INSPECTOR = "Close Inspector"
PAGE = "/localhost_errors.html?name=localhost-errors"
OLD_BUILD = "0.3.6 and older do not show the localhost error pill"


def find_error_pill(case: Case) -> dict | None:
    """Returns the localhost error count pill accessibility node when visible with a frame."""
    return next(
        (
            node
            for node in app_nodes(case)
            if node.get("label") == PILL_LABEL and "frame" in node
        ),
        None,
    )


def popover_has_title(nodes: list[dict], title: str = POPOVER_TITLE) -> bool:
    """Whether any accessibility node displays the expected popover title."""
    return any(
        str(node.get(key, "")) == title
        for node in nodes
        for key in ("title", "label", "value")
    )


def click_localhost_error_pill(case: Case) -> None:
    if case.browser.has_old_setup:
        case.not_tested("clicking the pill opens Local issues", OLD_BUILD)
        return

    case.browser.open(PAGE, "localhost-errors")
    pill = wait_until(lambda: find_error_pill(case), 12, 0.3)
    time.sleep(0.3)
    case.look("localhost-error-pill")
    if not case.check("localhost error pill shows 2 errors", bool(pill), pill and pill.get("frame")):
        return

    x, y = center(pill["frame"])
    case.desktop.move(x, y)
    time.sleep(0.2)
    case.desktop.click(x, y)

    open_console = wait_until(lambda: case.browser.element(OPEN_CONSOLE), 6, 0.3)
    open_network = case.browser.element(OPEN_NETWORK)
    has_title = popover_has_title(app_nodes(case))
    case.look("localhost-issues-popover")
    detail = {
        "pill_frame": pill.get("frame"),
        "clicked": [x, y],
        "local_issues_title": has_title,
        "open_console_found": bool(open_console),
        "open_network_found": bool(open_network),
    }
    case.save("error-pill-click.json", detail)
    case.check(
        "clicking the pill opens Local issues popover with Open Console and Open Network",
        bool(has_title and open_console and open_network),
        detail,
    )
    if not open_console:
        return

    case.desktop.click(*center(open_console["frame"]))
    console_shown = wait_until(lambda: case.browser.element(CLOSE_INSPECTOR), 8, 0.3)
    time.sleep(0.5)
    case.look("localhost-open-console")
    case.check("Open Console opens Inspector", bool(console_shown))
    if console_shown:
        case.browser.click_control(CLOSE_INSPECTOR)
        time.sleep(0.4)


CASES = {"localhost error pill opens Local issues popover": click_localhost_error_pill}


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, CASES)
