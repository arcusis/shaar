# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The menu of a page has View Page Source, inside a frame also View Frame Source, and nothing else has them (#4077).

`page_source` tests what the two commands open.
"""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from steps import Case, app_nodes, run_cases
from tabs import tab_count


PAGE = "menu-host"
FRAME = "menu-frame"
USUAL = ("Back", "Reload", "Inspect")
SOURCE_COMMANDS = ("page source", "frame source")


def menu_titles(nodes: list[dict]) -> list[str]:
    return [node["title"] for node in nodes if node.get("role") == "AXMenuItem" and node.get("title")]


def source_commands(titles: list[str]) -> list[str]:
    """By name, because Shaar's own Open source command belongs to its inspector."""
    return [title for title in titles if any(name in title.lower() for name in SOURCE_COMMANDS)]


def open_page(case: Case) -> None:
    case.browser.open(f"/frame.html?name={PAGE}&src=/plain.html?name={FRAME}", PAGE, "l")


def page_menu(case: Case, place: tuple[float, float]) -> list[str]:
    case.desktop.right_click(*place)
    titles = wait_until(lambda: menu_titles(app_nodes(case)), 5, 0.3)
    case.look("menu")
    case.desktop.key("escape")
    time.sleep(0.5)
    if not titles:
        raise BrowserError("The right-click showed no menu whose items can be read")
    return titles


def check_menu(case: Case, titles: list[str], command: str, usual: tuple[str, ...]) -> None:
    case.check(f"the menu has {command} once", source_commands(titles).count(command) == 1, titles)
    missing = [item for item in usual if not any(title.startswith(item) for title in titles)]
    case.check("the other usual commands are there", not missing, {"missing": missing, "menu": titles})


def on_the_page(case: Case) -> None:
    open_page(case)
    frame = case.browser.box(PAGE, "embed")
    below = center(frame)[0], frame["y"] + frame["height"] + 40
    check_menu(case, page_menu(case, below), "View Page Source", USUAL)


def in_a_frame(case: Case) -> None:
    open_page(case)
    place = center(case.browser.box(PAGE, "embed"))
    check_menu(case, page_menu(case, place), "View Frame Source", (*USUAL, "Reload Frame"))


def elsewhere(case: Case) -> None:
    """Shaar has no such command of its own, neither in the menu bar nor as a shortcut."""
    open_page(case)
    bar = menu_titles(list(walk(case.desktop.tree(case.browser.pid, include_menu_bar=True))))
    case.check("the menu bar offers no page source", len(bar) > 20 and not source_commands(bar),
               {"items": len(bar), "found": source_commands(bar)})
    before = tab_count(case.browser)
    case.desktop.key("u", "cmd+alt")
    time.sleep(2)
    case.look("after-the-shortcut")
    case.check("Option-Command-U opens no tab", tab_count(case.browser) == before)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "page menu": on_the_page,
        "page menu in a frame": in_a_frame,
        "page source elsewhere": elsewhere})
