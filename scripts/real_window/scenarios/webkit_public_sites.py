# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The built-in list of streaming services, on public pages without signing in or playing anything (#4096).

A local page cannot stand for the list. Each address is opened once in a run. Only the notice tells the
engine from outside such a page, so a service that shows no page at all is recorded as not tested.
"""

from __future__ import annotations

from pathlib import Path
import time

from browser import Browser
from desktop import wait_until, walk
from evidence import Evidence
from page_engine import grid, notice
from scenarios.session import close_settings, open_settings, press_in_settings
from steps import Case, run_cases, with_new_profile


LIST_SWITCH = "settings.protectedVideo"
SERVICE_ON, SERVICE_OFF, CONTROL = "https://www.netflix.com/", "https://www.deezer.com/", "https://www.youtube.com/"


def loaded_page(case: Case) -> dict | None:
    """A web page with content, in the element tree. What it says, such as a bot check, does not matter."""
    return next((node for node in walk(case.desktop.tree(case.browser.pid))
                 if node.get("role") == "AXWebArea" and node.get("children")), None)


def is_drawn(case: Case, image: Path, page: dict) -> bool:
    """The element tree also has pages whose place in the window is empty. Such a place has one colour."""
    window = case.browser.window()
    if not window:
        return False
    points = grid(visible_part(page["frame"], window["frame"]), 96, 72)
    return len(set(map(tuple, case.desktop.pixels(image, points)))) > 3


def visible_part(page: dict, window: dict, edge: float = 10) -> dict:
    """The frame of a page has the length of the whole document."""
    left, top = max(page["x"], window["x"]) + edge, max(page["y"], window["y"]) + edge
    right = min(page["x"] + page["width"], window["x"] + window["width"]) - edge
    bottom = min(page["y"] + page["height"], window["y"] + window["height"]) - edge
    return {"x": left, "y": top, "width": right - left, "height": bottom - top}


def check_notice(case: Case, check: str, address: str, expected: bool, shortcut: str) -> None:
    case.browser.enter_address(address, shortcut)
    name = address.split(".")[1]
    wait_until(lambda: loaded_page(case), 30, 1)
    time.sleep(3)
    image, page = case.look(name), loaded_page(case)
    if page:
        case.check(f"the picture shows the page of {name}", is_drawn(case, image, page), page["frame"])
        case.check(check, bool(notice(case)) == expected, {"address": address, "notice": bool(notice(case))})
    else:
        case.not_tested(check, f"{address} showed no page")


def built_in_list(case: Case) -> None:
    check_notice(case, "control: a video site that is not on the list opens in Chromium", CONTROL, False, "l")
    check_notice(case, "a listed service opens in the macOS web engine", SERVICE_ON, True, "t")
    open_settings(case.browser, "privacy")
    press_in_settings(case.browser, LIST_SWITCH)
    case.look("switch-off")
    close_settings(case.browser)
    check_notice(case, "with the switch off, a listed service opens in Chromium", SERVICE_OFF, False, "t")


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"built-in list of services": with_new_profile(built_in_list)})
