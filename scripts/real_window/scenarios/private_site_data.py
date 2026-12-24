# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Websites work in private windows: they save data until the last one closes, and then nothing is left (#4321).

A page saves a word in five ways. Afterwards the word must not be in any file of the profile folder. An ordinary
window saves another word. That one has to be found, or the search would prove nothing.
"""

from __future__ import annotations

from collections.abc import Iterable, Iterator
from pathlib import Path
import time

from browser import Browser, BrowserError
from evidence import Evidence
from scenarios.private_windows import (block_site_data, close_window, open_private_window, open_privately,
                                       private_windows)
from scenarios.session import kill
from steps import Case, run_cases, with_new_profile
from tabs import check_addresses, open_page, quit_app


ORDINARY, PRIVATE = "harbourheron41907", "lanternotter58263"
PLACES = ("cookie", "storage", "database", "cache", "worker")
NOTHING = dict.fromkeys(PLACES)
# Chromium writes cookies and stored data up to half a minute late.
WRITTEN_SECONDS = 40


def files_with(word: str, folders: Iterable[Path]) -> Iterator[Path]:
    """The files that contain the word, as single bytes or as UTF-16, or have it in their name."""
    forms = word.encode(), word.encode("utf-16-le")
    for path in sorted(item for folder in folders for item in folder.rglob("*")):
        try:
            content = path.read_bytes() if path.is_file() else b""
        except FileNotFoundError:
            continue  # The running app deletes files meanwhile.
        if word in path.name or any(form in content for form in forms):
            yield path


def found(case: Case, word: str) -> list[str]:
    return [str(path) for path in files_with(word, case.browser.data_directories())]


def all_saved(word: str) -> dict:
    return dict.fromkeys(PLACES, word)


def address(page: str, word: str = "") -> str:
    return f"/saved_word.html?name={page}" + (f"&word={word}" if word else "")


def reported(case: Case, page: str, since: float) -> dict:
    report = case.site.wait(page, "saved", since=since, timeout=30)
    if not report:
        raise BrowserError(f"{page} did not say what is saved for it")
    return report["data"]


def visit(case: Case, page: str, word: str = "") -> dict:
    """Opens the page in a new tab of the ordinary window."""
    started = time.monotonic()
    check_addresses(case, [open_page(case, address(page, word), page)])
    return reported(case, page, started)


def visit_privately(case: Case, page: str, word: str = "") -> dict:
    """Opens the page in the private window in front."""
    started = time.monotonic()
    open_privately(case, address(page, word), page)
    return reported(case, page, started)


def save_in_ordinary_window(case: Case) -> None:
    """Puts the other word on the disk, which needs a quit. The search has to find it."""
    saved = visit(case, "ordinary", ORDINARY)
    case.check("control: a page in an ordinary window saves its word in all five ways",
               saved == all_saved(ORDINARY), saved)
    quit_app(case)
    files = found(case, ORDINARY)
    if not case.check("control: the search finds the word of the ordinary window", files, files):
        raise BrowserError("The search finds nothing, so it would not find a private word either")
    case.browser.launch()


def save_in_private_window(case: Case, page: str = "private") -> None:
    open_private_window(case)
    saved = visit_privately(case, page, PRIVATE)
    case.look("private-page")
    case.check("a page in a private window saves its word in all five ways", saved == all_saved(PRIVATE), saved)


def no_file_has_the_word(case: Case, when: str) -> None:
    files = found(case, PRIVATE)
    case.check(f"no file of the profile folder has the private word {when}", not files, files)


def ordinary_data_stays(case: Case) -> None:
    kept = visit(case, "ordinary-again")
    case.check("the ordinary window keeps its own word", kept == all_saved(ORDINARY), kept)


def last_window_closes(case: Case) -> None:
    save_in_ordinary_window(case)
    save_in_private_window(case)
    again = visit_privately(case, "private-again")
    case.check("a second page in the private window finds the word", again == all_saved(PRIVATE), again)
    time.sleep(WRITTEN_SECONDS)
    close_window(case)
    no_file_has_the_word(case, "after the last private window closed")
    open_private_window(case)
    later = visit_privately(case, "private-later")
    case.check("a new private window finds nothing", later == NOTHING, later)
    close_window(case)
    ordinary_data_stays(case)
    quit_app(case)
    no_file_has_the_word(case, "after Shaar quit")


def shaar_ends_by_force(case: Case) -> None:
    save_in_ordinary_window(case)
    save_in_private_window(case)
    time.sleep(WRITTEN_SECONDS)
    kill(case.browser)
    no_file_has_the_word(case, "after Shaar ended by force")
    case.browser.launch()
    case.look("started-again")
    case.check("no private window opens again", private_windows(case.browser) == 0, private_windows(case.browser))
    no_file_has_the_word(case, "after the next start")
    ordinary_data_stays(case)


def bring_forward(case: Case, window: int) -> None:
    if not case.browser.bring_window_forward(window):
        raise BrowserError("The private window did not come to the front")


def one_of_two_windows_closes(case: Case) -> None:
    save_in_private_window(case)
    first = case.browser.ordinary_windows()[0]["id"]
    open_private_window(case)
    second = case.browser.ordinary_windows()[0]["id"]
    shared = visit_privately(case, "second-window")
    case.check("a second private window finds the word", shared == all_saved(PRIVATE), shared)
    bring_forward(case, first)
    close_window(case)
    bring_forward(case, second)  # The ordinary window can be the next one in front.
    kept = visit_privately(case, "second-window-later")
    case.check("the second window keeps the word when the first one closes", kept == all_saved(PRIVATE), kept)
    close_window(case)
    open_private_window(case)
    later = visit_privately(case, "third-window")
    case.check("a new private window finds nothing", later == NOTHING, later)
    close_window(case)


def block_is_chosen(case: Case) -> None:
    save_in_private_window(case)
    if not case.check("Settings offers to block what websites save", block_site_data(case)):
        return
    kept = visit_privately(case, "private-after-choice")
    case.check("an open private window keeps the word when the setting changes", kept == all_saved(PRIVATE), kept)
    close_window(case)
    open_private_window(case)
    blocked = visit_privately(case, "private-blocked", PRIVATE)
    case.look("blocked")
    case.check("the next private window saves nothing", PRIVATE not in blocked.values(), blocked)
    close_window(case)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in {
        "the last private window closes": last_window_closes,
        "Shaar ends by force": shaar_ends_by_force,
        "one of two private windows closes": one_of_two_windows_closes,
        "Block for every site is chosen": block_is_chosen,
    }.items()})
