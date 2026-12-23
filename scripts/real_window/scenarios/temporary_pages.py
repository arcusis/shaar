# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Pages that a website makes with URL.createObjectURL and opens in a tab (#4081).

0.3.4 closes such a tab at once, so every case that opens one fails there. An empty tab that then
loads such a page stays open in 0.3.4, but keeps its old title and address.
"""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, same_frame, wait_until
from evidence import Evidence
from scenarios.pdf_viewer import drawn_sheet
from scenarios.save_and_open import LOCAL_COLOUR, shows_colour
from scenarios.session import RESTORE, choose_menu, find
from steps import Case, run_cases, wait_for_control, with_new_profile
from tabs import click_tabs, quit_app, row, titles, window_of_tab, window_rows


OPENER, KEPT = "opener", "kept"
OPENER_COLOUR = (223, 230, 238)
TEMPORARY, LATER = "temporary", "temporary-later"
MOVE_NOTICE = "Temporary pages cannot move between windows."
SLEEP_MINUTES = 5
SETTLE_SECONDS = 1.5  # After a drop.
# Side by side. The page of the left window must not lie under the sidebar of the right one.
LEFT = {"x": 0, "y": 31, "width": 760, "height": 677}
RIGHT = {"x": 770, "y": 31, "width": 760, "height": 677}


def reports_as(name: str) -> str:
    """A page without a name in its address reports under its title."""
    return f"Page {name}"


def is_listed(case: Case, name: str) -> bool:
    return any(f"Page {name}," in f"{label}," for label in titles(case.browser))


def open_opener(case: Case) -> None:
    case.browser.open(f"/temporary.html?name={OPENER}", OPENER, "l")


def open_temporary(case: Case) -> bool:
    """Clicks the button that opens the page. Without the page the case has nothing more to test."""
    clicked = case.browser.click_page(OPENER, "html")
    loaded = bool(case.site.wait(reports_as(TEMPORARY), "load", since=clicked, timeout=10))
    time.sleep(3)
    opened = case.check("the temporary page opens and stays", loaded and is_alive(case, TEMPORARY),
                        titles(case.browser))
    if not opened:
        case.look("no-temporary-page")
    return opened


def is_alive(case: Case, name: str) -> bool:
    return bool(case.site.wait(reports_as(name), "state", since=time.monotonic(), timeout=4))


def html_page(case: Case) -> None:
    open_opener(case)
    before = len(titles(case.browser))
    clicked = case.browser.click_page(OPENER, "html")
    loaded = bool(case.site.wait(reports_as(TEMPORARY), "load", since=clicked, timeout=10))
    time.sleep(5)  # The tab must stay, and there is no state to wait for.
    case.look("opened")
    case.check("the page opens in a new tab and stays", loaded and is_alive(case, TEMPORARY)
               and len(titles(case.browser)) == before + 1, titles(case.browser))
    case.check("the page is on screen", shows_colour(case, LOCAL_COLOUR, "colour"))
    case.check("the tab has the page's title", is_listed(case, TEMPORARY), titles(case.browser))


def pdf(case: Case) -> None:
    open_opener(case)
    before = len(titles(case.browser))
    case.browser.click_page(OPENER, "pdf")
    shown = wait_until(lambda: case.browser.element("Page number"), 15, 0.5)
    time.sleep(5)
    case.look("opened")
    case.check("the PDF opens in a new tab and stays", bool(shown) and len(titles(case.browser)) == before + 1,
               titles(case.browser))
    case.check("the first sheet is on screen", drawn_sheet(case, "sheet") == 1)


def empty_tab(case: Case) -> None:
    open_opener(case)
    clicked = case.browser.click_page(OPENER, "blank")
    if not case.site.wait(reports_as(LATER), "load", since=clicked, timeout=12):
        raise BrowserError("The empty tab did not load the temporary page")
    listed = wait_until(lambda: is_listed(case, LATER), 5)
    case.look("loaded")
    case.check("the tab takes the page's title", bool(listed), titles(case.browser))
    case.desktop.key("l", "cmd")
    address = wait_for_control(case, "command-search").get("value", "")
    case.desktop.key("escape")
    case.check("the address field shows the page's address", address.startswith("blob:http"), address)


def refused_page(case: Case) -> None:
    """The engine puts the new tab in front before Shaar closes it. The page there must come back."""
    check = "the page in front is on screen after Shaar refused a tab"
    open_opener(case)
    before = titles(case.browser)
    if not case.check("control: the page in front is on screen first", shows_colour(case, OPENER_COLOUR, "before")):
        return
    clicked = case.browser.click_page(OPENER, "refused")
    asked = case.site.wait(OPENER, "asked", since=clicked, timeout=10)
    time.sleep(3)
    case.look("refused")
    now = titles(case.browser)
    if not asked or not asked["data"]["opened"] or now != before:
        case.not_tested(check, {"asked": asked and asked["data"], "tabs": now})
        return
    case.check(check, shows_colour(case, OPENER_COLOUR, "after"))


def pin_is_off(case: Case) -> None:
    open_opener(case)
    if not open_temporary(case):
        return
    enabled = {}
    for name in (OPENER, TEMPORARY):
        case.desktop.right_click(*center(row(case, name)["frame"]))
        item = find(case.browser, "Pin tab", "AXMenuItem")
        case.look(f"menu-{name}")
        enabled[name] = item and item.get("enabled")
        case.desktop.key("escape")
        time.sleep(0.5)
    case.check("the tab's menu cannot pin a temporary page", enabled[TEMPORARY] is False, enabled)
    case.check("control: it can pin an ordinary page", enabled[OPENER] is True, enabled)


def reopen_closed_tab(case: Case) -> None:
    """Closes an ordinary tab first, so that Shift-Command-T has something to bring back."""
    open_opener(case)
    case.browser.open(f"/titled.html?name={KEPT}", KEPT)
    case.browser.close_tab()
    click_tabs(case, OPENER)
    if not open_temporary(case):
        return
    case.browser.close_tab()
    if not wait_until(lambda: not is_listed(case, TEMPORARY), 5):
        raise BrowserError("Command-W did not close the temporary page")
    case.desktop.key("t", "cmd+shift")
    returned = wait_until(lambda: is_listed(case, KEPT), 8)
    time.sleep(2)
    case.look("reopened")
    case.check("Shift-Command-T brings back the ordinary tab and not the temporary page",
               bool(returned) and not is_listed(case, TEMPORARY), titles(case.browser))


def quit_and_relaunch(case: Case) -> None:
    open_opener(case)
    case.browser.open(f"/titled.html?name={KEPT}", KEPT)
    expected = titles(case.browser)
    click_tabs(case, OPENER)
    if not open_temporary(case):
        return
    quit_app(case)
    case.browser.launch()
    wait_until(lambda: len(titles(case.browser)) >= len(expected), 10)
    time.sleep(2)
    case.look("relaunched")
    case.check("after a relaunch the other tabs return, without an empty one", titles(case.browser) == expected,
               {"expected": expected, "tabs": titles(case.browser)})
    case.check("no offer to restore a session appears", not case.browser.element(RESTORE))


def reopen_window(case: Case) -> None:
    first = case.browser.window()["id"]
    case.browser.open_window("cmd")
    open_opener(case)
    if not open_temporary(case):
        return
    second = case.browser.window_id
    case.desktop.key("w", "cmd+shift")
    if not wait_until(lambda: all(item["id"] != second for item in case.browser.windows()), 8):
        raise BrowserError("Shift-Command-W did not close the window")
    case.browser.window_id = first
    case.browser.bring_window_forward(first)
    known = {item["id"] for item in case.browser.ordinary_windows()}
    started = time.monotonic()
    choose_menu(case.browser, "History", "Reopen Last Closed Window")
    opened = wait_until(lambda: [item["id"] for item in case.browser.ordinary_windows() if item["id"] not in known], 10)
    loaded = bool(case.site.wait(OPENER, "load", since=started, timeout=15))
    time.sleep(2)
    case.look("reopened")
    case.check("the closed window returns with its ordinary tab and without the temporary page",
               bool(opened) and loaded and not is_listed(case, TEMPORARY), titles(case.browser))


def tab_rows(case: Case, name: str) -> list[dict]:
    """The rows of the window that has this tab, from top to bottom."""
    return window_rows(window_of_tab(case.browser, f"Page {name}"))


def drag_to_window(case: Case, name: str, target: str) -> None:
    """Drops the tab just under the last tab of the window that shows the target."""
    last = tab_rows(case, target)[-1]["frame"]
    place = center(last)[0], last["y"] + last["height"] + 24
    case.desktop.drag(center(row(case, name)["frame"]), place, lambda: case.shoot(f"held-{name}"))
    time.sleep(SETTLE_SECONDS)


def is_beside(case: Case, name: str, target: str) -> bool:
    return any(f"Page {name}" in node.get("label", "") for node in tab_rows(case, target))


def side_by_side(case: Case, first: int, second: int) -> bool:
    """Both sidebars must be in view. The right window reaches over the edge of the screen."""
    def frames() -> dict[int, dict]:
        return {item["id"]: item["frame"] for item in case.browser.ordinary_windows()}

    for window, place in ((second, RIGHT), (first, LEFT)):
        case.desktop.place_window(case.browser.pid, frames()[window], place)
    return bool(wait_until(lambda: same_frame(frames()[first], LEFT) and same_frame(frames()[second], RIGHT), 5))


def move_to_window(case: Case) -> None:
    check = "a temporary page stays in its window, and a notice says why"
    open_opener(case)
    case.browser.open(f"/titled.html?name={KEPT}", KEPT)
    click_tabs(case, OPENER)
    if not open_temporary(case):
        return
    first = case.browser.window()["id"]
    case.browser.open_window("cmd")
    case.browser.open("/titled.html?name=target", "target", "l")
    placed = side_by_side(case, first, case.browser.window_id)
    time.sleep(1)
    case.look("two-windows")
    if not placed:
        case.not_tested(check, "the two windows did not go side by side")
        return
    drag_to_window(case, KEPT, "target")
    case.look("ordinary-tab-dropped")
    if not is_beside(case, KEPT, "target"):
        case.not_tested(check, "an ordinary tab did not move between the windows in the same way")
        return
    drag_to_window(case, TEMPORARY, "target")
    notice = bool(wait_until(lambda: case.browser.element(MOVE_NOTICE), 3))
    case.look("temporary-page-dropped")
    case.check(check, notice and is_beside(case, TEMPORARY, OPENER) and is_alive(case, TEMPORARY),
               {"notice": notice, "tabs": titles(case.browser)})


def outlives_sleep(case: Case) -> None:
    """The sidebar says when an ordinary tab of the same age has gone to sleep."""
    check = "the temporary page is still there after other tabs went to sleep"
    quit_app(case)
    subprocess.run(["defaults", "write", case.browser.info["CFBundleIdentifier"],
                    "settingsSleepTimeoutMinutes", "-int", str(SLEEP_MINUTES)], check=True)
    case.browser.launch()
    open_opener(case)
    case.browser.open("/titled.html?name=sleeper", "sleeper")
    click_tabs(case, OPENER)
    if not open_temporary(case):
        return
    case.browser.open("/titled.html?name=front", "front")
    if not wait_until(lambda: "Sleeping" in row(case, "sleeper")["label"], (SLEEP_MINUTES + 4) * 60, 5):
        case.not_tested(check, "the ordinary tab did not go to sleep")
        return
    case.look("asleep")
    returned = time.monotonic()
    case.desktop.click(*center(row(case, TEMPORARY)["frame"]))
    time.sleep(2)
    case.look("returned")
    loaded_again = bool(case.site.events(reports_as(TEMPORARY), "load", since=returned))
    case.check(check, is_alive(case, TEMPORARY) and not loaded_again and shows_colour(case, LOCAL_COLOUR, "colour"),
               {"loaded again": loaded_again, "tabs": titles(case.browser)})


def run(browser: Browser, evidence: Evidence) -> None:
    cases = {
        "page made by a website": html_page,
        "PDF made by a website": pdf,
        "empty tab that loads a temporary page": empty_tab,
        "page that Shaar refuses": refused_page,
        "pinning a temporary page": pin_is_off,
        "reopening after a temporary page": reopen_closed_tab,
        "window with a temporary page": reopen_window,
        "relaunch with a temporary page": quit_and_relaunch,
        "dragging a temporary page to another window": move_to_window,
        "temporary page and sleeping tabs": outlives_sleep}
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases.items()})
