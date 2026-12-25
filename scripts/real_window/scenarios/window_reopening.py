# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Closes the last private window and opens the next one at once. It opens every time, and its page loads."""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser, BrowserError
from evidence import Evidence
from rounds import DOWNLOAD, LEAVE, Round, rounds
from scenarios.dialogs import PromptCase
from scenarios.window_endings import PLAIN, open_page_that_asks, start_download
from steps import run_cases
from tabs import window_titles


TIMES = 4  # How often one start of the app closes a window and opens the next.
OPEN_SECONDS = 3  # A person who waits longer presses the keys again.
SLOW = "slow"


def plain(this: Round) -> None:
    this.open_page(f"/titled.html?name={PLAIN}", PLAIN)


def asks_before_it_closes(this: Round) -> None:
    open_page_that_asks(this)


def needs_a_second_to_close(this: Round) -> None:
    this.open_page(f"/leave.html?name={SLOW}&wait=1000", SLOW)
    this.case.click_page(SLOW, "draft")  # A page is only heard before it closes when somebody used it.


def second_window(this: Round) -> None:
    plain(this)
    this.private_window()
    plain(this)


def close_and_open(this: Round, question: str | None = None, windows: int = 1, pause: float = 0) -> None:
    """Presses the keys for the next window without a look at the old one."""
    for _ in range(windows):
        this.press_key("w", "cmd+shift")
        if question:
            this.expect(question, True)
        time.sleep(pause)
    this.waited.append(this.open_window("cmd+shift", OPEN_SECONDS))


def check_new_window(this: Round) -> None:
    """One empty tab, nothing of the window before, and a page loads."""
    time.sleep(0.5)
    titles = window_titles(this.elements_of(this.browser.window_id))
    if len(titles) != 1 or any(page in titles[0] for page in (PLAIN, "Unsaved page", "Tide files")):
        raise BrowserError(f"The new window has {titles}")
    this.open_page("/titled.html?name=next", "next")


def reopen(prepare: Callable[[Round], None], question: str | None = None, windows: int = 1) -> Callable[[Round], None]:
    def steps(this: Round) -> None:
        this.private_window()
        for turn in range(TIMES):
            prepare(this)
            close_and_open(this, question, windows, turn * 0.1)
            check_new_window(this)
        this.command_q()
    return steps


def quit_at_once(this: Round) -> None:
    this.private_window()
    plain(this)
    this.press_key("w", "cmd+shift")
    time.sleep((this.number - 1) % 4 * 0.1)
    this.press_key("n", "cmd+shift")
    time.sleep((this.number - 1) % 5 * 0.1)
    this.command_q()


def cases() -> dict[str, Callable[[PromptCase], None]]:
    """Every round of the first five has four windows that close and open."""
    return {"close and open at once": rounds(reopen(plain), 4),
            "the page asked before it closed": rounds(reopen(asks_before_it_closes, LEAVE), 2),
            "a download was cancelled with the window": rounds(reopen(start_download, DOWNLOAD), 2),
            "the page needs a second to close": rounds(reopen(needs_a_second_to_close), 2),
            "two windows close, one opens": rounds(reopen(second_window, windows=2), 2),
            "close, open and Command-Q at once": rounds(quit_at_once, 5)}


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, cases(), PromptCase)
