# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The panel of the site controls on a screen that is lower than its contents (#4182).

From the name of the site to the last entry the contents take 775 points, and the hosted Mac has 674 for windows.
Element trees of 0.3.4 from other scenarios show that macOS makes the panel as low as the screen and cuts off its
contents at both ends: the name of the site at the top, Developer Tools and Inspect Element at the bottom. So the
first and the last entry should fail there. Reload is not cut off and should work.
"""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from steps import Case, app_nodes, run_cases, wait_for_control, with_new_profile
from tabs import open_page, quit_app


PAGE = "low-screen"
PATH = f"/titled.html?name={PAGE}"
BUTTON = "slider.horizontal.3"  # Its picture is its identifier in every language.
RELOAD = "Reload this page (Command-R)"
LAST_ENTRY = "site-inspect-element"
CLOSE_INSPECTOR = {"en": "Close Inspector", "he": "סגירת כלי הבדיקה"}
HEBREW_BUTTON = "הצגת בקרות האתר עבור הדף הזה"
EDGE = 13  # macOS counts the arrow and the shadow around the panel as a part of its frame.
SMALL_WINDOW = {"width": 760, "height": 520}
SHOWN_AT_THE_LOWER_EDGE = 100  # Points of the window that stay above the Dock.


def inside(frame: dict, area: dict, tolerance: float = 1) -> bool:
    """Whether the whole frame lies in the area."""
    return (frame["x"] >= area["x"] - tolerance and frame["y"] >= area["y"] - tolerance
            and frame["x"] + frame["width"] <= area["x"] + area["width"] + tolerance
            and frame["y"] + frame["height"] <= area["y"] + area["height"] + tolerance)


def panel(case: Case) -> dict | None:
    return next((node for node in app_nodes(case) if node.get("role") == "AXPopover" and "frame" in node), None)


def body(node: dict) -> dict:
    """The part of the panel that a person sees."""
    frame = node["frame"]
    return {"x": frame["x"] + EDGE, "y": frame["y"] + EDGE,
            "width": frame["width"] - 2 * EDGE, "height": frame["height"] - 2 * EDGE}


def entry(node: dict, text: str) -> dict:
    """The frame of an entry in the panel. It has one also where the panel cuts it off."""
    found = next((item for item in walk(node) if "frame" in item
                  and text in (item.get("identifier"), item.get("label"), item.get("value"))), None)
    if not found:
        raise BrowserError(f"The panel has no {text!r}")
    return found["frame"]


def open_panel(case: Case) -> dict:
    case.browser.click_control(BUTTON)
    if not wait_until(lambda: panel(case), 8):
        raise BrowserError("The button did not open the panel")
    time.sleep(1.5)  # The permissions arrive, and the panel grows.
    return panel(case)


def scroll_to_the_end(case: Case) -> dict:
    case.desktop.scroll(*center(body(panel(case))), -1200)
    time.sleep(1)
    return panel(case)


def click_entry(case: Case, check: str, text: str) -> bool:
    """Clicks only what a person sees: something else, such as the Dock, lies where the panel ends."""
    shown = panel(case)
    frame, seen = entry(shown, text), body(shown)
    if not case.check(check, inside(frame, seen), {"entry": frame, "panel": seen}):
        return False
    case.desktop.click(*center(frame))
    return True


def reach_the_last_entry(case: Case, language: str = "en") -> None:
    screen, button = case.desktop.visible_area(), case.browser.control(BUTTON)["frame"]
    title = case.site.origin.split("//")[1]
    shown = open_panel(case)
    case.look("panel")
    seen, first, last = body(shown), entry(shown, title), entry(shown, LAST_ENTRY)
    contents = last["y"] + last["height"] - first["y"]
    measured = {"screen": screen, "button": button, "panel": seen, "title": first, "last entry": last}
    if contents <= seen["height"]:
        case.not_tested("the panel is lower than its contents", measured)
        return
    case.check("the whole panel is on the screen", inside(seen, screen), measured)
    case.check("the name of the site is in the panel", inside(first, seen), measured)
    shown = scroll_to_the_end(case)
    case.look("scrolled")
    case.check("the name of the site stays in its place", entry(shown, title) == first, entry(shown, title))
    if click_entry(case, "the wheel brings the last entry into the panel", LAST_ENTRY):
        opened = wait_until(lambda: case.browser.element(CLOSE_INSPECTOR[language]), 8)
        case.check("a click on the last entry opens the inspector", opened)
        case.look("clicked")


def at_the_top(case: Case) -> None:
    open_page(case, PATH, PAGE, "l")
    reach_the_last_entry(case)


def at_the_lower_edge(case: Case) -> None:
    """The window hangs out of the screen, so that its button has no room below it."""
    open_page(case, PATH, PAGE, "l")
    screen = case.desktop.visible_area()
    lower_edge = screen["y"] + screen["height"]
    target = {"x": screen["x"] + 100, "y": lower_edge - SHOWN_AT_THE_LOWER_EDGE, **SMALL_WINDOW}
    case.desktop.place_window(case.browser.pid, case.browser.window()["frame"], target)
    time.sleep(1)
    button = wait_for_control(case, BUTTON)["frame"]
    if not lower_edge - SHOWN_AT_THE_LOWER_EDGE <= button["y"] <= lower_edge - button["height"]:
        case.not_tested("the button is near the lower edge", {"screen": screen, "button": button})
        return
    reach_the_last_entry(case)


def in_hebrew(case: Case) -> None:
    quit_app(case)
    subprocess.run(["defaults", "write", case.browser.info["CFBundleIdentifier"], "BrowserLanguage.selection", "he"],
                   check=True)
    case.browser.launch()
    open_page(case, PATH, PAGE)
    if wait_for_control(case, BUTTON).get("label") != HEBREW_BUTTON:
        raise BrowserError("The app did not start in Hebrew")
    reach_the_last_entry(case, "he")


def reload_works(case: Case) -> None:
    """The control: an entry that the low screen does not cut off, with the same steps."""
    open_page(case, PATH, PAGE, "l")
    open_panel(case)
    case.look("panel")
    started = time.monotonic()
    if click_entry(case, "Reload is in the panel", RELOAD):
        case.check("a click on Reload loads the page again", case.site.wait(PAGE, "load", since=started, timeout=15))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in {
        "site controls at the top of the screen": at_the_top,
        "site controls near the lower edge": at_the_lower_edge,
        "site controls in Hebrew": in_hebrew,
        "Reload in the site controls": reload_works,
    }.items()})
