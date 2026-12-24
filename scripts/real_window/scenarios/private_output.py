# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Print and Save Page As in a private window (#4098).

In 0.3.4 both commands are off there: no print panel and no save panel opens.
"""

from __future__ import annotations

from collections.abc import Callable
import contextlib
from pathlib import Path
import time

from browser import Browser, BrowserError
from desktop import center, remove, wait_until
from evidence import Evidence
import history_view
from scenarios.printing import SHEETS, panel_is_open
from scenarios.private_settings import PAGE, close_private_window, open_private_page, window_texts
from scenarios.private_windows import open_private_window, open_privately
from scenarios.save_and_open import NAME_FIELD, SINGLE_FILE, TEXT, choose_files, choose_html, parts
from scenarios.session import find, nodes, press
from site_server import PAGES
from steps import (Case, clear_system_prompt, has_lines, print_panel, print_to_pdf, run_cases, save_in_panel,
                   wait_for_control, wait_for_file, with_new_profile)


FOLDER = Path.home() / "Shaar private pages"
DOWNLOADS = Path.home() / "Downloads"
SAVED = {"private-single.mht", "private-source.html"}
TITLES = {"Harbour saved page", "Harbour print test"}


def a_panel_is_open(case: Case) -> bool:
    return panel_is_open(case) or bool(case.browser.element(NAME_FIELD))


def close_panel(case: Case) -> bool:
    """Whether Escape closes it. If not, this clicks Cancel, so that the next case can start."""
    case.desktop.key("escape")
    if wait_until(lambda: not a_panel_is_open(case), 8):
        return True
    case.look("panel-stays")
    clear_system_prompt(case)
    with contextlib.suppress(BrowserError):
        case.browser.click_control("Cancel", 2)
    wait_until(lambda: not a_panel_is_open(case), 5)
    return False


def on_its_own(action: Callable[[Case], None]) -> Callable[[Case], None]:
    """A new profile, no question of macOS in the way of a key, and no panel left open for the next case."""
    def start(case: Case) -> None:
        case.desktop.before_key = lambda: clear_system_prompt(case)
        try:
            action(case)
        finally:
            if case.browser.running() and a_panel_is_open(case):
                case.look("panel-left-open")
                close_panel(case)
            del case.desktop.before_key
    return with_new_profile(start)


def command_opens(case: Case, name: str, panel: Callable[[], object]) -> bool:
    """A check of its own, because the panel is what a user waits for. Without it the case is over."""
    opened = case.check(name, bool(wait_until(panel, 15, 0.3)))
    if not opened:
        case.look("no-panel")
    return opened


def printing(case: Case) -> None:
    window = open_private_page(case, f"/print.html?name={PAGE}")
    case.desktop.key("p", "cmd")
    if not command_opens(case, "Command-P opens the print panel", lambda: panel_is_open(case)):
        return
    print_panel(case)
    pages = print_to_pdf(case, FOLDER / "printed.pdf")
    case.check("Command-P prints this page", has_lines(pages, SHEETS), pages)
    wait_until(lambda: not panel_is_open(case), 8)

    clear_system_prompt(case)
    frame = case.browser.window()["frame"]
    case.desktop.right_click(frame["x"] + frame["width"] - 80, frame["y"] + frame["height"] - 80)
    item = find(case.browser, "Print…", "AXMenuItem")
    case.look("page-menu")
    if item and item.get("enabled"):
        case.desktop.click(*center(item["frame"]))
    opened = wait_until(lambda: panel_is_open(case), 10)
    time.sleep(4)  # macOS asks its question a moment after the panel.
    case.look("from-the-page-menu")
    case.check("Print in the page's menu opens the print panel", bool(opened), item and item.get("enabled"))
    if opened:
        case.check("Escape closes the print panel", close_panel(case))
    close_private_window(case, window)


def save_panel_opens(case: Case) -> bool:
    case.desktop.key("s", "cmd+ctrl")
    opened = command_opens(case, "Control-Command-S opens the save panel", lambda: case.browser.element(SINGLE_FILE))
    time.sleep(1)
    return opened


def open_save_panel_again(case: Case) -> None:
    case.desktop.key("s", "cmd+ctrl")
    wait_for_control(case, SINGLE_FILE)
    time.sleep(1)


def file_names(folder: Path) -> set[str]:
    return {path.name for path in folder.iterdir()} if folder.is_dir() else set()


def saving(case: Case) -> None:
    before = file_names(DOWNLOADS)
    window = open_private_page(case, f"/save.html?name={PAGE}")
    if not save_panel_opens(case):
        return
    save_in_panel(case, FOLDER / "private-single")
    single = parts(wait_for_file(FOLDER / "private-single.mht"))
    time.sleep(1)
    open_save_panel_again(case)
    choose_html(case)
    save_in_panel(case, FOLDER / "private-source")
    source = wait_for_file(FOLDER / "private-source.html")
    time.sleep(1)
    case.look("saved")
    case.check("the single file holds the page's text", TEXT.encode() in single.get("text/html", b""), sorted(single))
    case.check("the HTML file is the page's own HTML", source == (PAGES / "save.html").read_bytes(), len(source))
    case.check("the files exist only in the chosen folder",
               SAVED <= file_names(FOLDER) and file_names(DOWNLOADS) == before,
               {"chosen": sorted(file_names(FOLDER)), "new in Downloads": sorted(file_names(DOWNLOADS) - before)})
    close_private_window(case, window)
    regular_window(case)


def in_text(names: set[str], text: str) -> list[str]:
    return sorted(name for name in names if name in text)


def recent_items(case: Case) -> str | None:
    """The titles in the Apple menu's Recent Items. None when the menu does not open."""
    press(case.browser, "Apple", "AXMenuBarItem")
    item = find(case.browser, "Recent Items", "AXMenuItem", timeout=3)
    if item:
        case.desktop.move(*center(item["frame"]))
        time.sleep(1.5)
    case.look("recent-items")
    titles = "\n".join(node.get("title", "") for node in nodes(case.browser) if node.get("role") == "AXMenuItem")
    for _ in range(2):
        case.desktop.key("escape")
    return titles if item else None


def regular_window(case: Case) -> None:
    """The regular window of the same profile, after the private one has saved its page and closed."""
    case.browser.open("/titled.html?name=regular-gull", "regular-gull", "l")
    history_view.open_history(case.browser)
    text = history_view.wait_for(case.browser, lambda shown: "Page regular-gull" in shown)
    listed = "Page regular-gull" in text
    case.look("history")
    found = in_text(TITLES, text)
    case.check("control: history lists a page from the regular window", listed)
    case.check("history does not list the private pages", listed and not found, found)
    history_view.close_history(case.browser)
    time.sleep(1)

    case.desktop.key("j", "cmd+shift")
    wait_for_control(case, "No downloads")
    case.look("downloads")
    found = in_text(SAVED, window_texts(case))
    case.check("the downloads list stays empty", not found, found)
    case.desktop.key("escape")
    time.sleep(1)

    recent = recent_items(case)
    if recent is None:
        case.not_tested("Recent Items does not list the saved files", "the Apple menu showed no Recent Items")
    else:
        found = in_text(SAVED, recent)
        case.check("Recent Items does not list the saved files", not found, found)


def opening_the_files(case: Case) -> None:
    """Last, because a regular window remembers what it opens."""
    for name in sorted(SAVED):
        if not (FOLDER / name).is_file():
            case.not_tested(f"{name} opens and shows the page's text", "the file was not saved")
            continue
        choose_files(case, FOLDER / name)
        case.desktop.key("return")
        shown = wait_until(lambda: case.browser.element(TEXT), 15, 0.5)
        case.look(f"opened-{name}")
        case.check(f"{name} opens and shows the page's text", bool(shown))
        case.browser.close_tab()


def save_item(case: Case) -> bool | None:
    """Whether Save Page As can be chosen, as the open File menu shows it."""
    press(case.browser, "File", "AXMenuBarItem")
    item = find(case.browser, "Save Page As…", "AXMenuItem", timeout=3)
    case.shoot("file-menu")
    case.desktop.key("escape")
    time.sleep(0.5)
    return item and item.get("enabled")


def cancelling(case: Case) -> None:
    open_private_window(case)
    case.browser.window_id = case.browser.ordinary_windows()[0]["id"]
    on_start_page = save_item(case)
    open_privately(case, f"/save.html?name={PAGE}", PAGE)
    on_page = save_item(case)
    case.check("Save Page As is off on the start page and on for a page", on_start_page is False and on_page is True,
               {"start page": on_start_page, "page": on_page})
    before = file_names(FOLDER)
    if not save_panel_opens(case):
        return
    closed = close_panel(case)
    time.sleep(1)
    case.look("cancelled")
    case.check("Escape closes the save panel and saves nothing", closed and file_names(FOLDER) == before,
               sorted(file_names(FOLDER) - before))
    close_private_window(case, case.browser.window_id)


def run(browser: Browser, evidence: Evidence) -> None:
    remove(FOLDER)
    FOLDER.mkdir()
    cases = {
        "printing from a private window": printing,
        "saving from a private window": saving,
        "cancelled save in a private window": cancelling,
        "opening the saved files": opening_the_files}
    run_cases(browser, evidence, {name: on_its_own(action) for name, action in cases.items()})
