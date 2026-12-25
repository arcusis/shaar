# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""History by day, with visits of three years, and how long they are kept (#4309, #4310).

The visits are written into the engine's own database while the app is closed. Then the app shows them, deletes some,
and the database says what is left.
"""

from __future__ import annotations

from collections.abc import Callable
from contextlib import closing
from datetime import datetime, timedelta
import sqlite3
import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
import history_view
from history_view import NO_MATCHES
from saved_data import bookmarks, read_json
from scenarios.install_notice import start_in_hebrew
from scenarios.long_history import add_visits, check_kept, history_database
from scenarios.private_settings import window_texts
from scenarios.session import choose_range, close_settings, open_settings, press, press_in_settings, press_key
from steps import Case, run_cases, wait_for_control, with_new_profile
from tabs import close_with_mouse, comes_on_screen, open_page, open_tabs, quit_app, tab_count


VISITED = "heron"
YEARS, PAGES_A_DAY = 3, 25  # Together more than 27,000 visits.
OLDEST = "The oldest page of all"
YESTERDAY, WEBSITE, FILLER = "A page of yesterday", "website.example", "filler.example"
KEEP = "settings.historyKeepTime"
EARLIER = "bittern"
LIMIT = 3.0  # Seconds until the first list. The engine needs 0.04 s for it.


def noon(days_ago: int) -> float:
    """Noon is on the right day in every time zone, also when the clocks change."""
    day = datetime.now().replace(hour=12, minute=0, second=0, microsecond=0) - timedelta(days=days_ago)
    return day.timestamp()


def three_years() -> list[tuple[str, str, float]]:
    fillers = [(f"https://{FILLER}/{day}/{number}", f"Filler {day} {number}", noon(day) - number * 60)
               for day in range(1, YEARS * 365) for number in range(PAGES_A_DAY)]
    return [*fillers, ("https://yesterday.example/", YESTERDAY, noon(1) + 60),
            *((f"https://{WEBSITE}/{day}", f"Website {day}", noon(day) + 120) for day in (1, 500)),
            ("https://oldest.example/", OLDEST, noon(YEARS * 365))]


def fill(case: Case, visits: list[tuple[str, str, float]]) -> None:
    open_tabs(case, [VISITED])
    quit_app(case)
    add_visits(history_database(case.browser.data_directories()[0], VISITED), VISITED, visits)


def choose_keep_time(case: Case, time_name: str, *answer: str) -> None:
    open_settings(case.browser, "privacy")
    press_in_settings(case.browser, KEEP, "AXPopUpButton")
    press(case.browser, time_name, "AXMenuItem")
    for button in answer:
        case.look("keep-time-question")
        press(case.browser, button, "AXButton")
    time.sleep(2)
    case.look("keep-time")
    close_settings(case.browser)


def check_keep_time(case: Case, check: str, expected: str) -> None:
    open_settings(case.browser, "privacy")
    chosen = (wait_until(lambda: case.browser.element(KEEP), 8, 0.3) or {}).get("value")
    case.look("chosen-time")
    case.check(check, chosen == expected, chosen)
    close_settings(case.browser)


def visits_left(case: Case, condition: str, *values: object) -> int:
    """How many visits the engine's database has. The app is closed."""
    with closing(sqlite3.connect(history_database(case.browser.data_directories()[0], VISITED))) as database:
        return database.execute("SELECT COUNT(*) FROM visits JOIN urls ON urls.id = visits.url WHERE " + condition,
                                values).fetchone()[0]


def check_list(case: Case, check: str, name: str, expected: Callable[[str], bool]) -> None:
    text = history_view.wait_for(case.browser, expected)
    case.look(name)
    case.check(check, expected(text), text[:600])


def open_filled(case: Case) -> None:
    choose_keep_time(case, "Forever")
    fill(case, three_years())
    case.browser.launch()
    started = time.monotonic()
    history_view.open_history(case.browser)
    listed = wait_until(lambda: YESTERDAY in history_view.text(case.browser), 20, 0.1)
    took = round(time.monotonic() - started, 2)
    case.look("page")
    case.check("the newest days are listed", listed, history_view.titles(case.browser)[:5])
    case.check(f"the list is there within {LIMIT:.0f} seconds", listed and took <= LIMIT, took)


# The cases

def day_by_day(case: Case) -> None:
    open_filled(case)
    titles = history_view.titles(case.browser)
    case.check("today comes before yesterday", f"Page {VISITED}" in titles and YESTERDAY in titles
               and titles.index(f"Page {VISITED}") < titles.index(YESTERDAY), titles[:8])
    press_key(case.browser, "down", "alt")
    check_list(case, "Option-Down goes to the day before", "day-before",
               lambda text: YESTERDAY in text and f"Page {VISITED}" not in text)
    press_key(case.browser, "up", "alt")
    check_list(case, "Option-Up goes back to today", "today-again", lambda text: f"Page {VISITED}" in text)

    text = history_view.search(case.browser, "oldest page", lambda shown: OLDEST in shown)
    case.look("search")
    case.check("the search finds the page of three years ago", OLDEST in text, text[:600])
    text = history_view.search(case.browser, "dodo", NO_MATCHES.search)
    case.check("control: the search does not find a page that was never visited", NO_MATCHES.search(text), text[:600])
    text = history_view.search(case.browser, "yesterday", lambda shown: "Go to Yesterday" in shown)
    case.check("the search offers a typed day", "Go to Yesterday" in text, text[:600])
    press_key(case.browser, "return")
    check_list(case, "Return goes to the typed day", "typed-day",
               lambda shown: YESTERDAY in shown and f"Page {VISITED}" not in shown)


def deleting(case: Case) -> None:
    open_filled(case)
    history_view.remove(case.browser, YESTERDAY)
    check_list(case, "a deleted page leaves the list", "page-deleted", lambda text: YESTERDAY not in text)
    press_key(case.browser, "z", "cmd")
    check_list(case, "Command-Z brings it back", "page-back", lambda text: YESTERDAY in text)
    history_view.remove(case.browser, YESTERDAY)
    time.sleep(8)  # The engine deletes it when the note with Undo is gone.

    history_view.search(case.browser, WEBSITE, lambda shown: "Website 500" in shown)
    row = next((row for row in history_view.rows(case.browser)
                if "Website 1" in (history_view.buttons(row)[0].get("label") or "")), None)
    if not row:
        raise BrowserError("The search does not list the website")
    case.desktop.right_click(*center(row["frame"]))
    press(case.browser, f"Delete All from {WEBSITE}…", "AXMenuItem")
    wait_for_control(case, "Delete All")
    case.look("website-question")
    press(case.browser, "Delete All", "AXButton")
    check_list(case, "a deleted website leaves the list", "website-deleted",
               lambda text: "Website 1" not in text and "Website 500" not in text)
    press_key(case.browser, "escape")
    press_key(case.browser, "escape")
    press_key(case.browser, "down", "alt")
    check_list(case, "control: the day before is shown", "day-to-delete", lambda text: "Filler 1 " in text)
    press(case.browser, "history.delete-day")
    check_list(case, "a deleted day leaves the list", "day-deleted", lambda text: "Filler 1 " not in text)
    quit_app(case)  # At once: what the note still offers is deleted too.

    left = {"yesterday's page": visits_left(case, "urls.title = ?", YESTERDAY),
            "the website": visits_left(case, "urls.url LIKE ?", f"https://{WEBSITE}/%"),
            "the day": visits_left(case, "urls.title LIKE 'Filler 1 %'")}
    case.check("the engine has deleted all three", not any(left.values()), left)
    others = visits_left(case, "urls.url LIKE ?", f"https://{FILLER}/%")
    expected = (YEARS * 365 - 2) * PAGES_A_DAY
    case.check("every other visit is still there", others == expected, {"expected": expected, "found": others})


def closed_tab(case: Case) -> None:
    open_tabs(case, [VISITED, "ibis"])
    close_with_mouse(case, "ibis")
    check_kept(case, "control: the closed tab is kept", ["ibis"])
    history_view.open_history(case.browser)
    check_list(case, "the closed tab can be reopened", "closed-tab", lambda text: "Reopen" in text)
    press(case.browser, "Reopen", "AXButton")
    case.check("Reopen brings the tab back", comes_on_screen(case, "ibis"))
    case.look("reopened")
    history_view.open_history(case.browser)
    history_view.close_history(case.browser)
    case.check("Command-W closes the page and no tab", tab_count(case.browser) == 2, tab_count(case.browser))


def keep_time(case: Case) -> None:
    """A new installation keeps one year. The engine deletes the rest soon after the start."""
    fill(case, [("https://older.example/", "Older", noon(400)), ("https://autumn.example/", "Autumn", noon(120)),
                ("https://newer.example/", "Newer", noon(20))])
    case.browser.launch()
    time.sleep(10)
    choose_keep_time(case, "3 months", "Cancel")
    check_keep_time(case, "Cancel keeps the time of before", "1 year")
    choose_keep_time(case, "3 months", "Delete Older History")
    check_keep_time(case, "the shorter time is chosen", "3 months")
    quit_app(case)
    left = {title: visits_left(case, "urls.title = ?", title) for title in ("Older", "Autumn", "Newer")}
    case.check("three months leave only what is newer", left == {"Older": 0, "Autumn": 0, "Newer": 1}, left)
    case.browser.launch()
    check_keep_time(case, "the choice is there after a restart", "3 months")


def one_year(case: Case) -> None:
    fill(case, [("https://older.example/", "Older", noon(400)), ("https://autumn.example/", "Autumn", noon(120))])
    case.browser.launch()
    time.sleep(10)
    quit_app(case)
    left = {title: visits_left(case, "urls.title = ?", title) for title in ("Older", "Autumn")}
    case.check("without a choice a visit goes after a year, and not after 90 days", left == {"Older": 0, "Autumn": 1},
               left)


def is_suggested(case: Case, name: str) -> bool:
    """Whether the address panel offers this page, which has no tab, when its name is typed."""
    press_key(case.browser, "t", "cmd")
    wait_for_control(case, "command-search")
    case.desktop.type(name)
    found = bool(wait_until(lambda: f"Page {name}" in window_texts(case), 4, 0.4))
    case.look(f"suggestions-{name}")
    if not case.browser.close_address_field():
        raise BrowserError("The address panel did not close")
    return found


def saved_bookmarks(case: Case) -> list[str]:
    place = history_database(case.browser.data_directories()[0], EARLIER).with_name("Bookmarks")
    return list(bookmarks(read_json(place).get("roots")))


def check_after_last_hour(case: Case, when: str) -> None:
    history_view.open_history(case.browser)
    text = history_view.wait_for(case.browser, lambda shown: "Earlier" in shown)
    case.look("list")
    case.check(f"{when} the page of the last hour is not listed, and the earlier one is",
               "Earlier" in text and "Page ibis" not in text, text[:600])
    history_view.close_history(case.browser)
    case.check(f"{when} the page of the last hour is not suggested", not is_suggested(case, "ibis"))
    case.check(f"{when} the open tab is still there", tab_count(case.browser) == 1, tab_count(case.browser))


def last_hour(case: Case) -> None:
    """The earlier visit is written with the name of a test page, so that its profile is found when the rest is gone."""
    fill(case, [(f"{case.site.origin}/titled.html?name={EARLIER}", "Earlier", time.time() - 3 * 3600)])
    case.browser.launch()
    comes_on_screen(case, VISITED)
    press_key(case.browser, "d", "cmd")
    press(case.browser, "Save", "AXButton")
    case.look("bookmarked")
    open_page(case, "/titled.html?name=ibis", "ibis", "t")  # Beside the bookmarked page, not in its place.
    close_with_mouse(case, "ibis")
    case.check("control: the open tab is there before", tab_count(case.browser) == 1, tab_count(case.browser))
    case.check("control: the page is suggested before", is_suggested(case, "ibis"))

    press_key(case.browser, "backspace", "cmd+shift")
    choose_range(case.browser, "Last hour")
    case.look("range")
    press(case.browser, "Clear History", "AXButton")
    case.check("Settings says that the history is cleared",
               wait_until(lambda: case.browser.element("History cleared."), 30, 0.5))
    close_settings(case.browser)
    check_after_last_hour(case, "at once")
    quit_app(case)
    case.browser.launch()
    check_after_last_hour(case, "after a restart")
    quit_app(case)
    kept = saved_bookmarks(case)
    case.check("the bookmark is still there", any(VISITED in text for text in kept), kept)


def hebrew(case: Case) -> None:
    start_in_hebrew(case)
    open_tabs(case, [VISITED, "ibis"])
    close_with_mouse(case, "ibis")
    history_view.open_history(case.browser)
    check_list(case, "the page lists the visits in Hebrew", "hebrew",
               lambda text: f"Page {VISITED}" in text and "פתיחה מחדש" in text)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "day by day": with_new_profile(day_by_day),
        "deleting": with_new_profile(deleting),
        "a closed tab": with_new_profile(closed_tab),
        "one year without a choice": with_new_profile(one_year),
        "three months": with_new_profile(keep_time),
        "the last hour": with_new_profile(last_hour),
        "in Hebrew": with_new_profile(hebrew)})
