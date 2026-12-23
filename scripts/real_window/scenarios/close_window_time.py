# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How long a window takes to close when no page asks, with one open page and with 100.

It measures and sets no limit. Compare the times of two builds from the same kind of runner.
"""

from __future__ import annotations

import time

from browser import Browser
from desktop import wait_until
from evidence import Evidence
from steps import Case, run_cases, with_new_profile
from tabs import open_page, tab_count


SHORT_ROUNDS, MANY = 5, 100


def open_pages(case: Case, count: int) -> None:
    """Opens each page in front, so that it is loaded and runs when the window closes."""
    for number in range(count):
        name = f"open-{number}"
        open_page(case, f"/titled.html?name={name}", name, "t" if number else "l")


def closing_time(case: Case) -> int | None:
    """Milliseconds from Shift-Command-W until the window is off the screen, or None after 60 seconds."""
    window = case.browser.window()["id"]
    started = time.monotonic()
    case.desktop.key("w", "cmd+shift")
    gone = wait_until(lambda: all(item["id"] != window for item in case.browser.windows()), 60, 0.01)
    return round((time.monotonic() - started) * 1000) if gone else None


def one_page(case: Case) -> None:
    times = []
    for number in range(SHORT_ROUNDS):
        if number:
            case.browser.window_id = None
            case.browser.open_window("cmd")
        open_pages(case, 1)
        times.append(closing_time(case))
    case.save("times.json", times)
    case.check("every window with one page closes", None not in times, {"milliseconds": times})


def many_pages(case: Case) -> None:
    open_pages(case, MANY)
    shown = tab_count(case.browser)
    case.look("before")
    taken = closing_time(case)
    case.save("times.json", {"tabs": shown, "milliseconds": taken})
    case.look("after")
    case.check(f"the window with {MANY} pages closes", taken is not None and shown == MANY,
               {"tabs": shown, "milliseconds": taken})


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"one open page": with_new_profile(one_page),
                                  "100 open pages": with_new_profile(many_pages)})
