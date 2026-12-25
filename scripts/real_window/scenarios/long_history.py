# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A history of thousands of pages, and the file that keeps closed tabs with their date.

In 0.3.4 the search in the Library finds nothing older than the loaded pages, Load more ends with an error, no file
keeps the closed tabs, and Clear History leaves them in Recently Closed.
The thousands of visits are written into the engine's own database while the app is closed.
"""

from __future__ import annotations

from collections.abc import Callable, Iterable
from contextlib import closing
import json
from pathlib import Path
import re
import sqlite3
import time
from urllib.parse import parse_qs, urlsplit

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
import history_view
from history_view import NO_MATCHES
from scenarios.clear_history import lists
from scenarios.install_notice import start_in_hebrew
from scenarios.session import choose_range, close_settings, press, press_key
from steps import Case, run_cases, wait_for_control, with_new_profile
from tabs import (check_addresses, close_with_mouse, comes_on_screen, open_page, open_tabs, quit_app, tab_count,
                  titles)


VISITED, OLD, NEVER = "heron", "bittern", "dodo"
OLD_TITLE = f"Page {OLD}"
FILLERS = 5200  # More than the 5,000 that the Library loads at most.
FIRST_LOAD, EVERY_LOAD = 500, [500, 1000, 2000, 4000, 5000]
DAY = 86400
CHROMIUM_EPOCH = 11644473600  # Seconds from 1601, where Chromium counts from, to 1970.
COUNT = re.compile(r"(\d[\d,.]*) recent pages")
LOAD_MORE, LOAD_FAILED = "Load more", "Could not load this Library section. Try again."
PAGE_FAILED = "Could not load History."
FIRST_ONES, GOES_ON = "control: only the newest pages are loaded at first", "the list goes on to the end"
NO_ERROR, STILL_FOUND = "it goes on without an error, and then there is no more", "the search finds the old page after that"

OPEN, CLOSED, IN_WINDOW = "heron", ("ibis", "jackdaw"), "kingfisher"
SENTENCE = {"en": "This deletes the visited pages and the closed tabs of this profile. Open tabs stay open.",
            "he": "הדפים שביקרתם בהם והלשוניות הסגורות של הפרופיל הזה יימחקו. הלשוניות הפתוחות יישארו פתוחות."}
CLEAR = {"en": "Clear History", "he": "מחיקת ההיסטוריה"}
EVERYTHING = {"en": "Everything", "he": "הכול"}
CLEARED = {"en": "History cleared.", "he": "ההיסטוריה נמחקה."}
NOTHING_CLOSED = {"en": "No recently closed tabs", "he": "אין לשוניות שנסגרו לאחרונה"}


# A long history

def chromium_time(seconds: float) -> int:
    return int((seconds + CHROMIUM_EPOCH) * 1_000_000)


def history_database(folder: Path, page: str) -> Path:
    """The history of the profile that has visited this page."""
    for path in sorted(folder.glob("Chromium/*/History")):
        with closing(sqlite3.connect(path)) as database:
            if database.execute("SELECT 1 FROM urls WHERE url LIKE ?", (f"%name={page}",)).fetchone():
                return path
    raise BrowserError(f"No profile has {page} in its history")


def insert(database: sqlite3.Connection, table: str, row: dict) -> int:
    names, places = ", ".join(row), ", ".join("?" * len(row))
    return database.execute(f"INSERT INTO {table} ({names}) VALUES ({places})", tuple(row.values())).lastrowid


def add_visits(path: Path, page: str, visits: Iterable[tuple[str, str, float]]) -> None:
    """Adds one visit per address, title and time. Each is a copy of the real visit to `page` in all other fields."""
    with closing(sqlite3.connect(path)) as database, database:
        database.row_factory = sqlite3.Row
        model = dict(database.execute(
            "SELECT visits.* FROM visits JOIN urls ON urls.id = visits.url WHERE urls.url LIKE ? ORDER BY visits.id",
            (f"%name={page}",)).fetchone())
        del model["id"]
        for address, title, seconds in visits:
            when = chromium_time(seconds)
            url = insert(database, "urls", {"url": address, "title": title, "visit_count": 1, "last_visit_time": when})
            insert(database, "visits", {**model, "url": url, "visit_time": when, "from_visit": 0, "visit_duration": 0})


def long_history(origin: str, now: float) -> list[tuple[str, str, float]]:
    """Thousands of pages of the last 30 days, and one that is older than all of them."""
    fillers = [(f"https://filler.example/{number}", f"Filler {number}", now - DAY - number * 30 * DAY / FILLERS)
               for number in range(FILLERS)]
    return [*fillers, (f"{origin}/titled.html?name={OLD}", OLD_TITLE, now - 60 * DAY)]


def page_count(text: str) -> int | None:
    """How many pages the Library says that it has loaded."""
    found = COUNT.search(text)
    return int(re.sub(r"\D", "", found[1])) if found else None


def library(case: Case) -> str:
    return history_view.text(case.browser)


def search(case: Case, word: str, expected: Callable[[str], bool]) -> str:
    text = history_view.search(case.browser, word, expected)
    case.look(f"search-{word}")
    return text


def load_everything(case: Case) -> list[int | None]:
    """Presses Load more until it is gone, says an error, or does nothing. The count after each step."""
    counts = [page_count(library(case))]
    while len(counts) <= len(EVERY_LOAD) and (button := case.browser.element(LOAD_MORE)):
        case.desktop.click(*center(button["frame"]))
        if not wait_until(lambda: LOAD_FAILED in library(case) or page_count(library(case)) != counts[-1], 20, 0.5):
            break
        counts.append(page_count(library(case)))
        if LOAD_FAILED in library(case):
            break
        time.sleep(1)
    return counts


def old_page(case: Case) -> None:
    open_tabs(case, [VISITED])
    quit_app(case)
    add_visits(history_database(case.browser.data_directories()[0], VISITED), VISITED,
               long_history(case.site.origin, time.time()))
    case.browser.launch()

    history_view.open_history(case.browser)
    is_page = history_view.is_page(history_view.opened(case.browser))
    if is_page:
        wait_until(lambda: history_view.titles(case.browser), 15, 0.5)
        listed = history_view.titles(case.browser)
        case.check(FIRST_ONES, listed and OLD_TITLE not in listed, listed[-3:])
    else:
        wait_until(lambda: page_count(library(case)) == FIRST_LOAD, 15, 0.5)
        count = page_count(library(case))
        case.check(FIRST_ONES, count == FIRST_LOAD, count)
    case.look("history")
    text = search(case, OLD, lambda shown: OLD_TITLE in shown)
    case.check("the search finds a page that is older than the loaded ones", lists(text, [OLD_TITLE]), text)
    text = search(case, NEVER, NO_MATCHES.search)
    case.check("control: the search does not find a page that was never visited", NO_MATCHES.search(text), text)
    press(case.browser, "Search History", "AXTextField")
    case.desktop.key("a", "cmd")
    case.desktop.key("backspace")
    wait_until(lambda: not NO_MATCHES.search(library(case)), 5, 0.3)
    (scroll_through_the_page if is_page else load_the_whole_panel)(case)
    text = search(case, OLD, lambda shown: OLD_TITLE in shown)
    case.check(STILL_FOUND, lists(text, [OLD_TITLE]), text)
    history_view.close_history(case.browser)


def scroll_through_the_page(case: Case) -> None:
    """The page loads older days while the user scrolls, down to the oldest visit."""
    time.sleep(1.5)  # The list begins anew after the search.
    listed = history_view.scroll_to(case.browser, OLD_TITLE)
    case.look("everything-loaded")
    text = library(case)
    case.check(GOES_ON, OLD_TITLE in listed, listed[-3:])
    case.check(NO_ERROR, PAGE_FAILED not in text and listed[-1:] == [OLD_TITLE], listed[-3:])


def load_the_whole_panel(case: Case) -> None:
    """The panel has a button that loads more. It ends after 5,000 pages, before the oldest one."""
    counts = load_everything(case)
    case.look("everything-loaded")
    text = library(case)
    case.check(GOES_ON, counts == EVERY_LOAD, counts)
    case.check(NO_ERROR, LOAD_FAILED not in text and not case.browser.element(LOAD_MORE), text[-300:])


# Closed tabs

def kept_tabs(browser: Browser) -> list[str] | None:
    """The closed tabs in the app's file, by the name of the test page or else the address. None without a file."""
    path = browser.data_directories()[0] / "closed-tabs.sqlite"
    if not path.is_file():
        return None
    with closing(sqlite3.connect(f"{path.as_uri()}?mode=ro", uri=True)) as database:
        addresses = [json.loads(content)["tab"]["url"]
                     for content, in database.execute("SELECT content FROM closed_tabs")]
    return sorted(parse_qs(urlsplit(address).query).get("name", [address])[0] for address in addresses)


def check_kept(case: Case, check: str, expected: Iterable[str]) -> None:
    names = sorted(expected)
    wait_until(lambda: kept_tabs(case.browser) == names, 5, 0.3)
    found = kept_tabs(case.browser)
    case.check(check, found == names, {"expected": names, "in the file": found})


def close_whole_window(case: Case) -> None:
    before = {item["id"] for item in case.browser.large_windows()}
    case.desktop.key("w", "cmd+shift")
    if not wait_until(lambda: {item["id"] for item in case.browser.large_windows()} < before, 8):
        raise BrowserError("Shift-Command-W did not close the window")
    case.browser.window_id = None
    time.sleep(1)


def after_a_restart(case: Case) -> None:
    open_tabs(case, [OPEN, *CLOSED])
    for name in CLOSED:
        close_with_mouse(case, name)
    check_kept(case, "the file has the closed tabs, and not the open one", CLOSED)
    quit_app(case)
    case.browser.launch()
    check_kept(case, "the file still has them after a restart", CLOSED)
    press_key(case.browser, "t", "cmd+shift")
    case.check("Shift-Command-T brings back the tab that was closed last", comes_on_screen(case, CLOSED[-1]),
               titles(case.browser))
    case.look("reopened")
    check_kept(case, "a tab that is back is no longer in the file", CLOSED[:-1])


def whole_window(case: Case) -> None:
    names = [OPEN, *CLOSED]
    open_tabs(case, names)
    kept = kept_tabs(case.browser)
    case.check("control: no closed tab is kept yet", not kept, kept)
    close_whole_window(case)
    check_kept(case, "the file has every tab of the closed window", names)
    press_key(case.browser, "t", "cmd+shift")
    wait_until(lambda: tab_count(case.browser) == len(names), 15, 0.5)
    case.look("window-is-back")
    case.check("Shift-Command-T brings back the window with its tabs", tab_count(case.browser) == len(names),
               titles(case.browser))
    check_kept(case, "the tabs of the window that is back are no longer in the file", [])


def recently_closed(case: Case, name: str, expected: str) -> str:
    """Opens Recently Closed with Option-Command-Y, reads it, and closes it."""
    press_key(case.browser, "y", "cmd+alt")
    wait_until(lambda: expected in library(case), 8, 0.4)
    case.look(name)
    text = library(case)
    case.desktop.key("escape")
    if not wait_until(lambda: not library(case), 5):
        raise BrowserError("Escape did not close Recently Closed")
    return text


def fill_closed_tabs(case: Case) -> None:
    """One page stays open, two tabs are closed, and one page goes away with its window."""
    open_tabs(case, [OPEN, *CLOSED])
    for name in CLOSED:
        close_with_mouse(case, name)
    case.browser.open_window("cmd")
    check_addresses(case, [open_page(case, f"/titled.html?name={IN_WINDOW}", IN_WINDOW, "l")])
    close_whole_window(case)
    check_kept(case, "control: the file has the closed tabs and the tab of the closed window", [*CLOSED, IN_WINDOW])


def clear(case: Case, language: str = "en") -> None:
    fill_closed_tabs(case)
    text = recently_closed(case, "closed-before", f"Page {CLOSED[0]}")
    closed = [f"Page {name}" for name in CLOSED]
    case.check("control: Recently Closed lists the closed tabs", lists(text, closed) == closed, text)

    press_key(case.browser, "backspace", "cmd+shift")
    wait_for_control(case, SENTENCE[language])
    choose_range(case.browser, EVERYTHING[language])
    case.look("question")
    case.check("the question says that the closed tabs go too", case.browser.element(SENTENCE[language]))
    press(case.browser, CLEAR[language], "AXButton")
    cleared = bool(wait_until(lambda: case.browser.element(CLEARED[language]), 30, 0.5))
    case.look("answer")
    case.check("Settings says that the history is cleared", cleared)
    close_settings(case.browser)

    check_kept(case, "the file has none of the closed tabs", [])
    text = recently_closed(case, "closed-after", NOTHING_CLOSED[language])
    case.check("Recently Closed is empty", NOTHING_CLOSED[language] in text and not lists(text, closed), text)
    press_key(case.browser, "t", "cmd+shift")
    time.sleep(3)
    case.look("nothing-to-reopen")
    shown = titles(case.browser)
    case.check("the open tab stays, and Shift-Command-T brings back neither a tab nor the closed window",
               len(shown) == 1 and OPEN in shown[0] and len(case.browser.large_windows()) == 1, shown)


def clear_in_hebrew(case: Case) -> None:
    start_in_hebrew(case)
    clear(case, "he")


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "an old page in a long history": with_new_profile(old_page),
        "closed tabs after a restart": with_new_profile(after_a_restart),
        "tabs of a closed window": with_new_profile(whole_window),
        "Clear History with closed tabs": with_new_profile(clear),
        "Clear History with closed tabs, in Hebrew": with_new_profile(clear_in_hebrew)})
