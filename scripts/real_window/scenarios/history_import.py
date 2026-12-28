# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The import of a long history from a folder that the person chooses in the real open panel.

0.3.5 refuses it as a whole. The engine takes 5,000 pages in one request, 1,000 visits of one page, and only four of
the six sources in the menu by their name.
"""

from __future__ import annotations

from contextlib import closing
from pathlib import Path
import sqlite3
import time

from browser import Browser, BrowserError
from desktop import remove, wait_until
from evidence import Evidence
import history_view
from scenarios.arc_import import open_import, wait_for_found, wait_for_library_import, wait_for_text, words
from scenarios.long_history import chromium_time, history_database
from scenarios.session import press, press_key
from steps import Case, go_to, run_cases, wait_for_new_window, with_new_profile
from tabs import open_tabs, quit_app


FOLDER = Path.home() / "Shaar import files"
SOURCE = "Brave"  # The engine does not know this name. 0.3.6 and older ask for its folder right away.
VISITED = "heron"
ONCE, OFTEN = "https://once.example/", "https://often.example/"
PAGES, VISITS = 5001, 2500
OLD_IMPORT = "Import Data"
HOUR = 3600


def write_history(folder: Path, now: float) -> None:
    """The part of another browser's history that the import reads."""
    remove(folder)
    folder.mkdir()
    pages = [(number, f"{ONCE}{number}", f"Once {number}") for number in range(1, PAGES + 1)]
    often = PAGES + 1
    visits = [(number, chromium_time(now - HOUR - number * 60)) for number, _, _ in pages]
    visits += [(often, chromium_time(now - HOUR - number * 60)) for number in range(VISITS)]
    with closing(sqlite3.connect(folder / "History")) as database, database:
        database.execute("CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT)")
        database.execute("CREATE TABLE visits (url INTEGER, visit_time INTEGER)")
        database.executemany("INSERT INTO urls VALUES (?, ?, ?)", [*pages, (often, OFTEN, "Often")])
        database.executemany("INSERT INTO visits VALUES (?, ?)", visits)


def stored(path: Path, address: str) -> dict[str, int]:
    """How many pages below this address the engine keeps, and how many visits of them."""
    with closing(sqlite3.connect(path)) as database:
        pages, visits = database.execute(
            "SELECT COUNT(DISTINCT urls.id), COUNT(*) FROM visits JOIN urls ON urls.id = visits.url "
            "WHERE urls.url LIKE ?", (f"{address}%",)).fetchone()
    return {"pages": pages, "visits": visits}


def import_folder(case: Case, folder: Path, name: str) -> bool:
    """Whether the import ends without an error."""
    if case.browser.has_old_setup:
        return import_in_the_library(case, folder, name)
    open_import(case, source=SOURCE)
    if not wait_for_text(case, f"No {SOURCE} data on this Mac."):
        raise BrowserError(f"The import does not say that this Mac has no {SOURCE}")
    wait_for_new_window(case, lambda: press(case.browser, "Choose a File…", "AXButton"))
    go_to(case, folder)
    case.look(f"panel-{name}")
    case.desktop.key("return")
    wait_for_found(case, 30)
    press(case.browser, "Import", "AXButton")
    ended = wait_for_library_import(case, "your history", 180)
    case.look(f"imported-{name}")
    press(case.browser, words(case)["done"], "AXButton")
    return ended


def import_in_the_library(case: Case, folder: Path, name: str) -> bool:
    """The question about the folder closes only without an error."""
    press_key(case.browser, "b", "cmd+alt")  # The history page of engine 73 also imports through the bookmarks.
    if not wait_until(lambda: history_view.text(case.browser), 8, 0.3):
        raise BrowserError("Option-Command-B did not open the Library")
    press(case.browser, "Import…")
    wait_for_new_window(case, lambda: press(case.browser, SOURCE, "AXMenuItem"))
    go_to(case, folder)
    case.look(f"panel-{name}")
    case.desktop.key("return")
    if not wait_until(lambda: case.browser.element(OLD_IMPORT), 30, 0.5):
        raise BrowserError("The app does not offer to import the folder")
    case.look(f"offer-{name}")
    press(case.browser, OLD_IMPORT)
    closed = wait_until(lambda: not case.browser.element(OLD_IMPORT), 180, 1)
    case.look(f"imported-{name}")
    for _ in range(1 if closed else 2):  # The Library, and the question above it.
        press_key(case.browser, "escape")
    return bool(closed)


def check_stored(case: Case, when: str) -> None:
    """The app is closed, because the engine writes its history with a delay."""
    quit_app(case)
    path = history_database(case.browser.data_directories()[0], VISITED)
    once, often = stored(path, ONCE), stored(path, OFTEN)
    case.check(f"every page is in the history ({when})", once == {"pages": PAGES, "visits": PAGES}, once)
    case.check(f"every visit of a page is in the history ({when})", often == {"pages": 1, "visits": VISITS}, often)


def long_import(case: Case) -> None:
    open_tabs(case, [VISITED])
    write_history(FOLDER, time.time())
    try:
        for when in ("first import", "the same again"):
            case.check(f"the import ends without an error ({when})", import_folder(case, FOLDER, when.split()[0]))
            check_stored(case, when)
            case.browser.launch()
    finally:
        remove(FOLDER)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"import of a long history": with_new_profile(long_import)})
