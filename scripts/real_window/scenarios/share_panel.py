# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The Share popover opened from the right toolbar group (#4604)."""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import wait_until, walk
from evidence import Evidence
from site_controls import body, entry, inside, panel, shown_panel
from steps import Case, run_cases, use_language, wait_for_control, with_new_profile
from tabs import open_page, quit_app


SHARE_BUTTON = "browser.chrome.share"
COPY_LINK = "share-panel-copy-link"
MORE_ROW = "share-panel-more"
NARROW_WINDOW = {"width": 760, "height": 520}


def open_share_panel(case: Case) -> dict:
    wait_for_control(case, SHARE_BUTTON)
    case.browser.click_control(SHARE_BUTTON)
    if not wait_until(lambda: panel(case), 8):
        raise BrowserError("The Share button did not open the Share panel")
    time.sleep(0.8)
    return shown_panel(case)


def verify_panel_open(case: Case, picture: str) -> None:
    node = open_share_panel(case)
    case.look(picture)
    screen = case.desktop.visible_area()
    rows = [item for item in walk(node) if item.get("identifier") == COPY_LINK]
    if not case.check("the Share panel has a Copy Link row", rows):
        return
    seen = body(node)
    case.check("the whole Share panel is on screen", inside(seen, screen), {"screen": screen, "panel": seen})
    copy_frame, _ = entry(node, COPY_LINK)
    more_frame, _ = entry(node, MORE_ROW)
    case.check("Copy Link is inside the panel", inside(copy_frame, seen), {"copy": copy_frame, "panel": seen})
    case.check("More row is inside the panel", inside(more_frame, seen), {"more": more_frame, "panel": seen})
    left_margin = copy_frame["x"] - seen["x"]
    right_margin = (seen["x"] + seen["width"]) - (copy_frame["x"] + copy_frame["width"])
    case.check(
        "Copy Link has equal left and right margins",
        abs(left_margin - right_margin) <= 1.0,
        {"left": left_margin, "right": right_margin, "copy": copy_frame, "panel": seen},
    )


def set_appearance(case: Case, appearance: str) -> None:
    quit_app(case)
    subprocess.run(
        ["defaults", "write", case.browser.info["CFBundleIdentifier"], "settingsAppearance", appearance],
        check=True,
    )
    case.browser.launch()


def light_with_clean(case: Case) -> None:
    set_appearance(case, "light")
    open_page(case, "/titled.html?name=typography-guide&utm_source=feed&fbclid=abc", "typography-guide", "l")
    verify_panel_open(case, "light-with-clean")


def light_without_clean(case: Case) -> None:
    set_appearance(case, "light")
    open_page(case, "/titled.html?name=clean-article", "clean-article", "l")
    verify_panel_open(case, "light-without-clean")


def dark_long_title(case: Case) -> None:
    set_appearance(case, "dark")
    name = "A-Comprehensive-Field-Guide-to-Modern-Web-Typography-and-Adaptive-Design-Systems"
    open_page(case, f"/titled.html?name={name}&utm_medium=newsletter", name, "l")
    verify_panel_open(case, "dark-long-title")


def narrow_window(case: Case) -> None:
    set_appearance(case, "light")
    open_page(case, "/titled.html?name=narrow-page&utm_source=x", "narrow-page", "l")
    screen = case.desktop.visible_area()
    target = {"x": screen["x"] + 60, "y": screen["y"] + 40, **NARROW_WINDOW}
    case.desktop.place_window(case.browser.pid, case.browser.window()["frame"], target)
    time.sleep(1)
    verify_panel_open(case, "narrow")


def in_hebrew(case: Case) -> None:
    quit_app(case)
    use_language(case.browser, "he")
    case.browser.launch()
    open_page(case, "/titled.html?name=hebrew-guide&utm_source=x", "hebrew-guide")
    verify_panel_open(case, "hebrew")


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in {
        "Share panel light with Clean badge": light_with_clean,
        "Share panel light without Clean badge": light_without_clean,
        "Share panel dark with long title": dark_long_title,
        "Share panel in narrow window": narrow_window,
        "Share panel in Hebrew": in_hebrew,
    }.items()})
