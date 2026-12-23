# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How long a window takes to close when no page asks, with one open page, with 100 and with 300.

It measures and sets no limit. Compare the times of two builds from the same kind of runner. Every page says when it
ends, so the times also tell the end of the pages from what the app does afterwards.
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from site_server import Site
from steps import Case, run_cases, with_new_profile
from tabs import open_page


SHORT_ROUNDS, MANY = 5, (100, 300)
LINKS = "links"
COLUMNS, CELL = 25, 30  # As in many.html.
TRIES = 3  # A click can get lost while the app is busy with the pages before.


def open_pages(site: Site) -> set[str]:
    """The pages that have loaded and have not ended."""
    loaded, ended = site.latest("load"), site.latest("pagehide")
    return {page for page, when in loaded.items() if ended.get(page, 0) < when}


def open_many(case: Case, count: int) -> None:
    """One page in front with a link to each of the others. A Command-click opens one behind, without waiting for it."""
    open_page(case, f"/many.html?name={LINKS}&count={count - 1}", LINKS, "l")
    links = case.browser.box(LINKS, "links")
    wanted = {f"open-{number}": number for number in range(count - 1)}
    for _ in range(TRIES):
        for page in [page for page in wanted if page not in open_pages(case.site)]:
            row, column = divmod(wanted[page], COLUMNS)
            case.desktop.command_click(links["x"] + CELL * (column + 0.5), links["y"] + CELL * (row + 0.5))
        if wait_until(lambda: len(open_pages(case.site)) == count, 60, 0.5):
            return
    raise BrowserError(f"{len(open_pages(case.site))} of {count} pages are open")


def closing_time(case: Case) -> dict:
    """Milliseconds from Shift-Command-W: until the first and the last page ended, and until the window is off the
    screen, or None for a window that is still there after 60 seconds."""
    window = case.browser.window()["id"]
    started = time.monotonic()
    case.desktop.key("w", "cmd+shift")
    gone = wait_until(lambda: all(item["id"] != window for item in case.browser.windows()), 60, 0.01)
    closed = round((time.monotonic() - started) * 1000) if gone else None
    time.sleep(2)  # A page can tell of its end after its window is gone.
    ends = [round((when - started) * 1000) for when in case.site.latest("pagehide", since=started).values()]
    return {"window": closed, "pages": len(ends), "first page": min(ends, default=None),
            "last page": max(ends, default=None)}


def one_page(case: Case) -> None:
    times = []
    for number in range(SHORT_ROUNDS):
        if number:
            case.browser.window_id = None
            case.browser.open_window("cmd")
        open_page(case, f"/titled.html?name=open-{number}", f"open-{number}", "l")
        times.append(closing_time(case))
    case.save("times.json", times)
    case.check("every window with one page closes", all(taken["window"] is not None for taken in times), times)


def many_pages(count: int) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        open_many(case, count)
        case.look("before")
        taken = closing_time(case)
        case.save("times.json", taken)
        case.look("after")
        case.check(f"the window with {count} pages closes", taken["window"] is not None, taken)
    return action


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"one open page": with_new_profile(one_page)}
              | {f"{count} open pages": with_new_profile(many_pages(count)) for count in MANY})
