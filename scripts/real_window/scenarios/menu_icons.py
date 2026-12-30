# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Captures real-window screenshots of the Tab menu (with Move to Space submenu),
Space three-dots menu, and Download three-dots menu in light/dark and English/Hebrew.
Runs only by name.
"""

from __future__ import annotations

from pathlib import Path
import subprocess
import time

from browser import Browser
from desktop import center, remove, wait_until, walk, without_isolates
from evidence import Evidence
from scenarios.downloads import FIRST, FOLDER, library_row
from scenarios.long_sidebar import copies, name_of, new_id, start_saved
from scenarios.spaces_overview import FOOTER, space_of
from steps import Case, app_nodes, run_cases, use_language, wait_for_file
from browser import BrowserError
from tabs import ROW, comes_on_screen, quit_app


HOME, WORK, HERITAGE, LAUNCH = "Home", "Work", "Heritage", "Launch"
ENGLISH = {
    "move_to_space": "Move to Space",
    "downloads": "Downloads",
    "spaces": "Spaces",
    "space_options": f"Space options for {HOME}",
    "download_actions": f"Actions for {FIRST}",
    "close_library": "Close Library",
}
HEBREW = {
    "move_to_space": "העברה למרחב",
    "downloads": "הורדות",
    "spaces": "מרחבים",
    "space_options": f"אפשרויות למרחב {HOME}",
    "download_actions": f"פעולות עבור {FIRST}",
    "close_library": "סגירת הספרייה",
}


def four_spaces(session: dict) -> dict:
    """Four Spaces sharing the current profile with SF Symbol, custom symbol, and emoji."""
    like = next(item for item in session["spaces"] if item["id"] == session["selectedSpaceID"])
    first = like["tabs"][0]
    home = space_of(like, HOME, copies(first, [name_of(1), name_of(2)]))
    home["symbol"] = "house"
    folder = {"id": new_id(), "name": "Reading", "isCollapsed": False, "isPinned": False}
    home["folders"] = [folder]
    work = space_of(like, WORK, copies(first, ["work-1"]))
    work["symbol"] = "briefcase"
    heritage = space_of(like, HERITAGE, copies(first, ["heritage-1"]))
    heritage["symbol"] = "shaar.star.of.david"
    launch = space_of(like, LAUNCH, copies(first, ["launch-1"]))
    launch["symbol"] = "🚀"
    session["spaces"] = [home, work, heritage, launch]
    session["selectedSpaceID"] = home["id"]
    return session


def set_dark_mode(enabled: bool) -> None:
    flag = "true" if enabled else "false"
    subprocess.run(
        ["osascript", "-e",
         f"tell application \"System Events\" to tell appearance preferences to set dark mode to {flag}"],
        check=True,
        timeout=15,
    )
    time.sleep(0.8)


def find_first_tab_row(case: Case) -> dict | None:
    for node in app_nodes(case):
        ident = node.get("identifier", "")
        frame = node.get("frame", {})
        if ident.startswith(ROW) and frame.get("width", 0) > 20 and frame.get("height", 0) > 10:
            return node
    return None


def find_menu_item(case: Case, title: str) -> dict | None:
    for node in app_nodes(case):
        if node.get("role") == "AXMenuItem":
            text = without_isolates(node.get("title") or node.get("label") or "")
            if text == title and node.get("frame", {}).get("width", 0) > 0:
                return node
    return None


def find_control(case: Case, label: str) -> dict | None:
    for node in app_nodes(case):
        text = without_isolates(node.get("label") or node.get("title") or "")
        if text == label and node.get("frame", {}).get("width", 0) > 0:
            return node
    return None


def seed_download(case: Case) -> None:
    remove(FOLDER / FIRST)
    case.browser.open("/downloads.html?name=menu-dl", "menu-dl")
    case.browser.click_page("menu-dl", "first")
    wait_for_file(FOLDER / FIRST, 15)
    time.sleep(1.0)


def capture_menus(case: Case, lang: str, texts: dict[str, str]) -> None:
    for mode, is_dark in (("light", False), ("dark", True)):
        set_dark_mode(is_dark)

        # 1. Tab menu + Move to Space submenu
        row = wait_until(lambda: find_first_tab_row(case), 10, 0.3)
        if case.check(f"{lang}-{mode}: sidebar tab row is visible", row is not None):
            case.desktop.right_click(*center(row["frame"]))
            time.sleep(0.6)
            move_item = wait_until(lambda: find_menu_item(case, texts["move_to_space"]), 5, 0.2)
            if move_item:
                case.desktop.move(*center(move_item["frame"]))
                time.sleep(0.8)
            case.shoot(f"tab-menu-{lang}-{mode}")
            case.desktop.key("escape")
            time.sleep(0.4)

        # 2. Space three-dots (...) menu in Library -> Spaces
        footer_btn = next(
            (n for n in case.browser.elements(FOOTER)
             if without_isolates(n.get("label", "")) == texts["downloads"]),
            None,
        )
        if case.check(f"{lang}-{mode}: library footer button is visible", footer_btn is not None):
            case.desktop.click(*center(footer_btn["frame"]))
            time.sleep(1.2)

            spaces_btn = wait_until(lambda: find_control(case, texts["spaces"]), 8, 0.3)
            if spaces_btn:
                case.desktop.click(*center(spaces_btn["frame"]))
                time.sleep(1.2)
                dots = wait_until(lambda: find_control(case, texts["space_options"]), 8, 0.3)
                if case.check(f"{lang}-{mode}: space three-dots button is visible", dots is not None):
                    case.desktop.click(*center(dots["frame"]))
                    time.sleep(0.8)
                    case.shoot(f"space-dots-{lang}-{mode}")
                    case.desktop.key("escape")
                    time.sleep(0.4)

            # 3. Download three-dots (...) menu in Library -> Downloads
            dl_btn = wait_until(lambda: find_control(case, texts["downloads"]), 8, 0.3)
            if dl_btn:
                case.desktop.click(*center(dl_btn["frame"]))
                time.sleep(1.2)
                try:
                    pos = library_row(case, FIRST)
                    case.desktop.move(*pos)
                    time.sleep(0.5)
                    dl_dots = wait_until(lambda: find_control(case, texts["download_actions"]), 6, 0.3)
                    if case.check(f"{lang}-{mode}: download three-dots button is visible", dl_dots is not None):
                        case.desktop.click(*center(dl_dots["frame"]))
                        time.sleep(0.8)
                        case.shoot(f"download-dots-{lang}-{mode}")
                        case.desktop.key("escape")
                        time.sleep(0.4)
                except StopIteration:
                    case.check(f"{lang}-{mode}: download row is visible in library", False)

            # Close Library drawer before next iteration
            close_btn = wait_until(lambda: find_control(case, texts["close_library"]), 5, 0.2)
            if close_btn:
                case.desktop.click(*center(close_btn["frame"]))
            else:
                case.desktop.key("escape")
            time.sleep(0.8)


def english(case: Case) -> None:
    try:
        start_saved(case, four_spaces, name_of(1))
        seed_download(case)
        capture_menus(case, "en", ENGLISH)
    finally:
        set_dark_mode(False)


def hebrew(case: Case) -> None:
    app = case.browser.info["CFBundleIdentifier"]
    try:
        quit_app(case)
        use_language(case.browser, "he")
        case.browser.launch()
        if not wait_until(lambda: find_first_tab_row(case), 20, 0.3):
            raise BrowserError("The app did not start again in Hebrew")
        time.sleep(1.0)
        capture_menus(case, "he", HEBREW)
    finally:
        set_dark_mode(False)
        subprocess.run(["defaults", "delete", app, "BrowserLanguage.selection"], check=False)
        subprocess.run(["defaults", "delete", app, "AppleLanguages"], check=False)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"english": english, "hebrew": hebrew})
