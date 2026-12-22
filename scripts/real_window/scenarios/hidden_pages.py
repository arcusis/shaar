# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page that somebody can see draws, and a page that nobody can see stops drawing (#4093).

The repair of #4093 lets one place decide whether a page is visible. A mistake there could leave a page hidden
that is in front, or keep a page drawing that nobody sees, which costs battery and shows nowhere. The page counts
its own pictures. Chromium asks a hidden page for none, so the count stands still.

Two controls: a page that goes on counting behind another tab has to be noticed, and a page beside a small window
of another app has to go on drawing.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from functools import partial
import time

from browser import Browser, BrowserError
from desktop import center, static_text, wait_until
from evidence import Evidence
from scenarios.departures import another_app, another_space_that_closes, covered, minimized
from scenarios.session import close_settings, find, nodes, open_settings, press, reveal
from steps import Case, run_cases, with_new_profile


CHANGE_SECONDS = 6  # For macOS and Chromium to notice the change. Covered windows are judged after a delay.
WATCH_SECONDS = 4  # A hidden page reports once a second.
ENOUGH_REPORTS = 2
DRAWS = 10  # Pictures in that time. A busy Mac without a graphics card still draws several a second.
PAGE, FRONT = "watched", "in-front"
ACCOUNT_COLOURS = 3
ACCOUNT_SECONDS = 20


def counted(reports: list[dict]) -> dict:
    """What a page said while it was watched: whether it was hidden, and how many pictures it drew."""
    counts = [item["data"]["pictures"] for item in reports]
    return {"reports": len(reports), "hidden": sorted({item["state"]["hidden"] for item in reports}),
            "pictures": max(counts) - min(counts) if counts else None}


def draws(seen: dict) -> bool:
    return seen["reports"] >= ENOUGH_REPORTS and seen["hidden"] == [False] and seen["pictures"] >= DRAWS


def rests(seen: dict) -> bool:
    """A page that says nothing at all proves nothing, so it does not count as resting."""
    return seen["reports"] >= ENOUGH_REPORTS and seen["hidden"] == [True] and seen["pictures"] == 0


def watch(case: Case, page: str) -> dict:
    started = time.monotonic()
    time.sleep(WATCH_SECONDS)
    return counted(case.site.events(page, "pictures", since=started))


def wait_for_visibility(case: Case, page: str, hidden: bool) -> None:
    wait_until(lambda: (case.site.state(page, timeout=2) or {}).get("hidden") is hidden, CHANGE_SECONDS)
    time.sleep(0.5)


def check_draws(case: Case, page: str, when: str) -> None:
    wait_for_visibility(case, page, hidden=False)
    seen = watch(case, page)
    case.check(f"{when}: the page is visible and draws", draws(seen), seen)


def check_rests(case: Case, page: str, when: str) -> None:
    wait_for_visibility(case, page, hidden=True)
    seen = watch(case, page)
    case.check(f"{when}: the page is hidden and draws nothing", rests(seen), seen)


def open_page(case: Case, page: str, options: str = "") -> None:
    case.browser.open(f"/watch.html?name={page}{options}", page)


@contextlib.contextmanager
def app_hidden(browser: Browser) -> Iterator[Callable]:
    browser.desktop.key("h", "cmd")
    if not wait_until(lambda: not browser.windows(), 5):
        raise BrowserError("Command-H did not hide Shaar")
    yield browser.bring_to_front


def goes_and_comes_back(leave: Callable, case: Case) -> None:
    open_page(case, PAGE)
    check_draws(case, PAGE, "before")
    with leave(case.browser) as come_back:
        case.shoot("away")
        check_rests(case, PAGE, "away")
        come_back()
    check_draws(case, PAGE, "back again")
    case.shoot("back")


def another_tab(case: Case) -> None:
    open_page(case, PAGE)
    open_page(case, FRONT)
    check_draws(case, FRONT, "in front")
    check_rests(case, PAGE, "behind another tab")
    case.browser.close_tab()
    check_draws(case, PAGE, "the tab in front closed")


def counts_behind_another_tab(case: Case) -> None:
    """Without this, a test that looks at the wrong number would pass every time."""
    open_page(case, PAGE, "&draws=always")
    open_page(case, FRONT)
    wait_for_visibility(case, PAGE, hidden=True)
    seen = watch(case, PAGE)
    case.check("control: a page that goes on behind another tab is noticed",
               seen["hidden"] == [True] and bool(seen["pictures"]) and not rests(seen), seen)


def beside_another_app(case: Case) -> None:
    open_page(case, PAGE)
    with another_app(case.browser):
        case.shoot("beside")
        check_draws(case, PAGE, "control: beside a small window of another app")


def split_view(case: Case) -> None:
    pages = ("left", "right")
    for page in pages:
        open_page(case, page)
    check_rests(case, "left", "before the split")
    case.desktop.key("=", "ctrl+shift")
    wait_for_visibility(case, "left", hidden=False)
    case.look("split")
    for page in pages:
        check_draws(case, page, f"in Split View ({page})")
    # Control-Shift-= only adds a pane.
    press(case.browser, "Pane options")
    press(case.browser, "Separate from Split", "AXMenuItem")
    case.check("Separate from Split ends Split View",
               bool(wait_until(lambda: not case.browser.element("Pane options"), 8)))
    time.sleep(CHANGE_SECONDS)
    case.look("no-split")
    seen = {page: watch(case, page) for page in pages}
    case.check("after Split View one page draws and the other one rests",
               sorted((draws(item), rests(item)) for item in seen.values()) == [(False, True), (True, False)], seen)


def developer_tools(case: Case) -> None:
    open_page(case, PAGE)
    case.desktop.key("i", "cmd+alt")
    try:
        if not wait_until(lambda: case.browser.element("Console"), 15, 0.5):
            case.not_tested("with docked developer tools the page draws", "the developer tools were not found")
            return
        case.look("docked")
        check_draws(case, PAGE, "with docked developer tools")
        open_page(case, FRONT)
        check_rests(case, PAGE, "with docked developer tools, behind another tab")
        case.browser.close_tab()
        check_draws(case, PAGE, "with docked developer tools, in front again")
    finally:
        case.desktop.key("i", "cmd+alt")
        time.sleep(1)
    check_draws(case, PAGE, "after the developer tools closed")


def lies_in(inner: dict, outer: dict) -> bool:
    return all(outer[start] <= inner[start] and inner[start] + inner[size] <= outer[start] + outer[size]
               for start, size in (("x", "width"), ("y", "height")))


def web_area(case: Case, window: dict) -> dict | None:
    """The page in this window, once it has text. The provider's page does not report to the test."""
    return next((node for node in nodes(case.browser) if node.get("role") == "AXWebArea"
                 and lies_in(node["frame"], window["frame"]) and static_text(node)), None)


def colours_of(case: Case, frame: dict, name: str) -> int:
    points = [(frame["x"] + frame["width"] * (column + 0.5) / 40, frame["y"] + frame["height"] * (row + 0.5) / 40)
              for column in range(40) for row in range(40)]
    return len({tuple(pixel) for pixel in case.desktop.pixels(case.shoot(name), points)})


def account_window(case: Case) -> None:
    """The window to connect an account has a page of its own. Only its picture says whether it is drawn."""
    open_settings(case.browser, "profiles")
    option = find(case.browser, "settings.connect.", prefix=True)
    if not option:
        raise BrowserError("Settings offers no account to connect")
    before = {item["id"] for item in case.browser.ordinary_windows()}
    case.desktop.click(*center(reveal(case.browser, option["identifier"])["frame"]))
    window = wait_until(lambda: next((item for item in case.browser.ordinary_windows()
                                      if item["id"] not in before), None), 15)
    if not window:
        raise BrowserError("No window to connect an account appeared")
    page = wait_until(lambda: web_area(case, window), ACCOUNT_SECONDS, 0.5)
    drawn = "the page of the account window is drawn"
    if page:
        time.sleep(1)
        first = colours_of(case, page["frame"], "account-window")
        case.check(drawn, first >= ACCOUNT_COLOURS, first)
        with covered(case.browser):
            time.sleep(CHANGE_SECONDS)
        case.browser.bring_to_front()
        time.sleep(1)
        again = colours_of(case, page["frame"], "account-window-uncovered")
        case.check(f"{drawn} after another app covered it", again >= ACCOUNT_COLOURS, again)
    else:
        case.look("account-window")
        case.not_tested(drawn, "the provider's page did not load")
    press(case.browser, "Cancel", "AXButton")
    case.check("Cancel closes the account window",
               bool(wait_until(lambda: all(item["id"] != window["id"] for item in case.browser.windows()), 6)))
    close_settings(case.browser)


def run(browser: Browser, evidence: Evidence) -> None:
    ways = {"minimized": minimized, "app hidden": app_hidden, "covered by another app": covered,
            "another Space": another_space_that_closes}
    cases = {
        "page behind another tab": another_tab,
        "page that goes on behind another tab": counts_behind_another_tab,
        "page beside another app": beside_another_app,
        **{f"page, {name}": partial(goes_and_comes_back, way) for name, way in ways.items()},
        "pages in Split View": split_view,
        "page with developer tools": developer_tools,
        "account window": account_window,
    }
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases.items()})
