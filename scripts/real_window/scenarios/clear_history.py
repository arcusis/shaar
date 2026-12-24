# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Clear History in Settings empties the history, also after a restart (#4121).

In 0.3.4 Settings says that the history could not be cleared, and every page stays. A local file does
not open there (#4030), so the second case stops early. The first case has web pages only, because an
engine before 71 refuses to delete a local file.
"""

from __future__ import annotations

from collections.abc import Callable
from pathlib import Path

from browser import Browser, BrowserError
from desktop import remove, wait_until
from evidence import Evidence
import history_view
from scenarios.file_tab_relaunch import open_file
from scenarios.finder_open_with import LocalFileCase, make_html, wait_for_colour
from scenarios.session import choose_range, close_settings, press, press_key
from steps import Case, run_cases, with_new_profile
from tabs import open_tabs, quit_app, tab_count


NAMES = ("heron", "ibis", "jackdaw")
LATER = "kingfisher"
FOLDER = Path.home() / "Shaar clear history"
LOCAL_FILE, LOCAL_TITLE, LOCAL_COLOUR = FOLDER / "local.html", "Local page to forget", (24, 156, 104)
CLEARED, NOT_CLEARED = "History cleared.", "Could not clear history. Try again."


def lists(text: str, titles: list[str]) -> list[str]:
    return [title for title in titles if title in text]


def read_history(case: Case, name: str, expected: Callable[[str], bool]) -> str:
    """Opens the history with Command-Y, gives it time to show what is expected, and closes it."""
    history_view.open_history(case.browser)
    text = history_view.wait_for(case.browser, expected)
    case.look(name)
    history_view.close_history(case.browser)
    return text


def check_empty(case: Case, check: str, name: str, titles: list[str]) -> None:
    text = read_history(case, name, history_view.is_empty)
    case.check(check, history_view.is_empty(text) and not lists(text, titles), text)


def close_every_tab(case: Case) -> None:
    """A page that is still open would come back into the history when it loads again after the restart."""
    while count := tab_count(case.browser):
        case.browser.close_tab()
        if not wait_until(lambda: tab_count(case.browser) < count, 5):
            raise BrowserError("Command-W did not close the tab")


def clear_history(case: Case) -> str | None:
    """Clears everything with Command-Shift-Delete and its question. Gives what Settings says then."""
    press_key(case.browser, "backspace", "cmd+shift")
    choose_range(case.browser)
    case.look("question")
    press(case.browser, "Clear History", "AXButton")
    said = wait_until(lambda: next((text for text in (CLEARED, NOT_CLEARED) if case.browser.element(text)), None),
                      30, 0.5)
    case.look("answer")
    close_settings(case.browser)
    return said


def clear_and_restart(case: Case, titles: list[str]) -> None:
    text = read_history(case, "before", lambda shown: lists(shown, titles) == titles)
    case.check("control: the history lists every visited page", lists(text, titles) == titles, text)
    close_every_tab(case)
    said = clear_history(case)
    case.check("Settings says that the history is cleared", said == CLEARED, said)
    check_empty(case, "the history is empty", "after", titles)
    quit_app(case)
    case.browser.launch()
    check_empty(case, "the history is still empty after a restart", "after-restart", titles)
    later = f"Page {LATER}"
    open_tabs(case, [LATER])
    text = read_history(case, "later-page", lambda shown: later in shown)
    case.check("control: the history lists a page visited later, and only that one",
               later in text and not lists(text, titles), text)


def web_pages(case: Case) -> None:
    open_tabs(case, NAMES)
    clear_and_restart(case, [f"Page {name}" for name in NAMES])


def web_pages_and_local_file(case: Case) -> None:
    open_tabs(case, NAMES)
    open_file(case.browser, LOCAL_FILE)
    drawn, pixel = wait_for_colour(case, [LOCAL_COLOUR], "local-file")
    if case.check("control: the local file opens", drawn, pixel):
        clear_and_restart(case, [*(f"Page {name}" for name in NAMES), LOCAL_TITLE])


def run(browser: Browser, evidence: Evidence) -> None:
    remove(FOLDER)
    FOLDER.mkdir()
    make_html(LOCAL_FILE, LOCAL_TITLE, LOCAL_COLOUR)
    try:
        run_cases(browser, evidence, {
            "clear web pages": with_new_profile(web_pages),
            "clear web pages and a local file": with_new_profile(web_pages_and_local_file)}, LocalFileCase)
    finally:
        remove(FOLDER)
