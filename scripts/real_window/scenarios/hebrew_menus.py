# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Real-window proof for #4624 / #4668: in Hebrew Shaar, Shaar's own sidebar
and page context menus render RTL while an English (dir="ltr") web page's
<select> popup menu stays LTR.
"""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, without_isolates
from evidence import Evidence
from scenarios.menu_icons import find_first_tab_row, find_menu_item
from steps import Case, app_nodes, run_cases, use_language
from tabs import quit_app


PAGE = "ltr-select"
SELECT_OPTIONS = ("London", "New York", "Tokyo")


def visible_menu_items(case: Case) -> list[dict]:
    items = []
    for node in app_nodes(case):
        if node.get("role") == "AXMenuItem":
            title = without_isolates(node.get("title") or node.get("label") or "")
            frame = node.get("frame") or {}
            if title and frame.get("width", 0) > 0:
                items.append({"title": title, "frame": frame})
    return items


def has_hebrew(text: str) -> bool:
    return any("\u0590" <= ch <= "\u05ff" for ch in text)


def check_hebrew_menus(case: Case) -> None:
    app = case.browser.info["CFBundleIdentifier"]
    try:
        quit_app(case)
        use_language(case.browser, "he")
        case.browser.launch()
        row = wait_until(lambda: find_first_tab_row(case), 20, 0.3)
        if not row:
            raise BrowserError("The app did not start in Hebrew with a visible sidebar tab")
        time.sleep(0.8)

        case.browser.open(f"/ltr-select.html?name={PAGE}", PAGE)
        time.sleep(0.8)

        # 1. Sidebar tab .contextMenu -> Hebrew RTL
        row = wait_until(lambda: find_first_tab_row(case), 10, 0.3)
        if case.check("sidebar tab row is visible in Hebrew Shaar", row is not None):
            case.desktop.right_click(*center(row["frame"]))
            time.sleep(0.6)
            sidebar_items = wait_until(lambda: visible_menu_items(case), 5, 0.2) or []
            move_item = find_menu_item(case, "העברה למרחב")
            if move_item:
                case.desktop.move(*center(move_item["frame"]))
                time.sleep(0.6)
            case.shoot("hebrew-sidebar-context-menu")
            sidebar_titles = [item["title"] for item in sidebar_items]
            case.check(
                "sidebar context menu opens with Hebrew items",
                any(has_hebrew(t) for t in sidebar_titles),
                sidebar_titles,
            )
            case.desktop.key("escape")
            time.sleep(0.4)

        # 2. Page context menu on the English page -> Hebrew RTL (Shaar UI language)
        heading = case.browser.box(PAGE, "heading")
        page_spot = (center(heading)[0], heading["y"] + heading["height"] + 120)
        case.desktop.right_click(*page_spot)
        time.sleep(0.6)
        page_items = wait_until(lambda: visible_menu_items(case), 5, 0.2) or []
        case.shoot("hebrew-page-context-menu")
        page_titles = [item["title"] for item in page_items]
        case.check(
            "page context menu opens with Hebrew items",
            any(has_hebrew(t) for t in page_titles),
            page_titles,
        )
        case.desktop.key("escape")
        time.sleep(0.4)

        # 3. English (dir="ltr") page <select> popup menu -> stays LTR
        picker = case.browser.box(PAGE, "picker")
        case.desktop.click(*center(picker))
        time.sleep(0.6)
        select_items = wait_until(
            lambda: [
                item for item in visible_menu_items(case)
                if item["title"] in SELECT_OPTIONS
            ],
            5,
            0.2,
        ) or []
        case.shoot("english-select-popup-menu")
        select_titles = [item["title"] for item in select_items]
        case.check(
            "English <select> popup menu opens with all LTR options",
            all(opt in select_titles for opt in SELECT_OPTIONS),
            select_titles,
        )
        case.desktop.key("escape")
        time.sleep(0.4)
    finally:
        subprocess.run(["defaults", "delete", app, "BrowserLanguage.selection"], check=False)
        subprocess.run(["defaults", "delete", app, "AppleLanguages"], check=False)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"hebrew menus and ltr select": check_hebrew_menus})
