# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Real-window Inspector screenshots with a locked element selected (#4606, #4615).

Captures the Inspector at >= 420pt width (labeled tabs) and at 320pt narrow side-dock width:
1. Design tab with Layout, Typography, Colors open and remaining sections folded (light & dark).
2. Styles tab with matched CSS rules (light).
3. Search for "focus" showing the match list and folded Force state opened (light).
4. Accessibility audit results (light).
5. Real Hebrew RTL with an element selected.
"""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from site_controls import BUTTON, click_entry, entry, inside, open_panel, shown_panel
from steps import Case, run_cases, wait_for_control, with_new_profile
from tabs import open_page, quit_app


PAGE = "inspector"
PATH = f"/inspector.html?name={PAGE}"
LAST_ENTRY = "site-inspect-element"
CLOSE_INSPECTOR = {"en": "Close Inspector", "he": "סגירת כלי הבדיקה"}
UNLOCK_ELEMENT = {"en": "Unlock element", "he": "שחרור נעילת האלמנט"}
HEBREW_BUTTON = "הצגת בקרות האתר עבור הדף הזה"
NARROW_DOCK_WINDOW = {"x": 20, "y": 32, "width": 980, "height": 670}
WIDE_INSPECTOR_WINDOW = {"x": 120, "y": 32, "width": 740, "height": 670}


def open_inspector_and_lock(case: Case, language: str = "en") -> bool:
    node = open_panel(case)
    _, window = entry(node, LAST_ENTRY)
    case.desktop.scroll(*center(window), -1200)
    time.sleep(0.8)
    frame, view = entry(shown_panel(case), LAST_ENTRY)
    if not inside(frame, view):
        case.check("Inspect Element is visible in site controls", False, {"entry": frame, "view": view})
        return False
    click_entry(case, LAST_ENTRY)
    opened = wait_until(lambda: case.browser.element(CLOSE_INSPECTOR[language]), 8)
    if not case.check("Inspector opens", opened):
        return False
    time.sleep(0.8)
    case.browser.click_page(PAGE, "primary-btn")
    locked = wait_until(lambda: case.browser.element(UNLOCK_ELEMENT[language]), 10)
    case.check("element locks in Inspector", locked)
    time.sleep(0.8)
    return bool(locked)


def place(case: Case, target: dict) -> None:
    case.desktop.place_window(case.browser.pid, case.browser.window()["frame"], target)
    time.sleep(0.8)


def inspector_tabs(case: Case) -> list[dict]:
    tree = case.desktop.tree(case.browser.pid)
    buttons = [
        node for node in walk(tree)
        if node.get("role") == "AXButton" and node.get("label") == "Inspector section"
        and node.get("frame")
    ]
    return sorted(buttons, key=lambda node: node["frame"]["x"])


def six_inspector_tabs(case: Case) -> list[dict] | None:
    tabs = inspector_tabs(case)
    return tabs if len(tabs) == 6 else None


def design_styles_search_audit_light(case: Case) -> None:
    open_page(case, PATH, PAGE, "l")
    place(case, NARROW_DOCK_WINDOW)
    if not open_inspector_and_lock(case, "en"):
        return
    case.look("design-narrow-light")

    place(case, WIDE_INSPECTOR_WINDOW)
    case.look("design-wide-light")

    tabs = wait_until(lambda: six_inspector_tabs(case), 6)
    if case.check("all 6 Inspector tabs are present", bool(tabs)):
        case.desktop.click(*center(tabs[1]["frame"]))
        time.sleep(1.5)
        case.look("styles-wide-light")

    search_field = wait_until(lambda: case.browser.element("Search…"), 6)
    if case.check("Search field is present", search_field):
        case.desktop.click(*center(search_field["frame"]))
        time.sleep(0.3)
        case.desktop.type("focus")
        time.sleep(1.0)
        case.look("search-focus-light")
        clear = case.browser.element("Clear search")
        if clear:
            case.desktop.click(*center(clear["frame"]))
            time.sleep(0.5)

    tabs = inspector_tabs(case)
    if case.check("Accessibility tab is present", len(tabs) == 6):
        case.desktop.click(*center(tabs[3]["frame"]))
        time.sleep(1.2)
        audit_header = wait_until(lambda: case.browser.element("Accessibility audit"), 6)
        if audit_header:
            case.desktop.click(*center(audit_header["frame"]))
            time.sleep(0.5)
        run_button = wait_until(lambda: case.browser.element("Run audit"), 6)
        if case.check("Run audit button is present", run_button):
            case.desktop.click(*center(run_button["frame"]))
            time.sleep(3.0)
            case.look("audit-light")


def design_dark(case: Case) -> None:
    quit_app(case)
    bundle_id = case.browser.info["CFBundleIdentifier"]
    subprocess.run(["defaults", "write", bundle_id, "settingsAppearance", "dark"], check=True)
    case.browser.launch()
    open_page(case, PATH, PAGE)
    place(case, NARROW_DOCK_WINDOW)
    if not open_inspector_and_lock(case, "en"):
        return
    case.look("design-narrow-dark")
    place(case, WIDE_INSPECTOR_WINDOW)
    case.look("design-wide-dark")


def design_hebrew(case: Case) -> None:
    quit_app(case)
    bundle_id = case.browser.info["CFBundleIdentifier"]
    subprocess.run(["defaults", "write", bundle_id, "settingsAppearance", "light"], check=True)
    subprocess.run(["defaults", "write", bundle_id, "BrowserLanguage.selection", "he"], check=True)
    case.browser.launch()
    open_page(case, PATH, PAGE)
    if wait_for_control(case, BUTTON).get("label") != HEBREW_BUTTON:
        raise BrowserError("The app did not start in Hebrew")
    place(case, NARROW_DOCK_WINDOW)
    if not open_inspector_and_lock(case, "he"):
        return
    case.look("hebrew-narrow-light")
    place(case, WIDE_INSPECTOR_WINDOW)
    case.look("hebrew-wide-light")


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in {
        "Inspector Design Styles Search and Audit in light mode": design_styles_search_audit_light,
        "Inspector Design in dark mode": design_dark,
        "Inspector with selected element in Hebrew": design_hebrew,
    }.items()})
