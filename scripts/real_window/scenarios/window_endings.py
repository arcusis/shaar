# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Closes windows and quits in every order, many times.

The app ends normally each time, and the pages of the ordinary window are there again.
"""

from __future__ import annotations

from collections.abc import Callable
import functools
from pathlib import Path
import time

from browser import Browser, BrowserError
from desktop import remove, wait_until
from evidence import Evidence
from rounds import DOWNLOAD, LEAVE, Round, rounds
from site_server import UNFINISHED_NAME
from steps import run_cases, save_in_panel, wait_for_new_window
from scenarios.dialogs import PromptCase


ASKS, FILES, PLAIN = "asks", "files", "plain"
TEXT = "typed text"
FOLDER = Path.home() / "Downloads" / "Rounds"


def write_text(this: Round) -> None:
    started = this.case.click_page(ASKS, "draft")
    this.desktop.type(TEXT)
    if not wait_until(lambda: any(item["data"]["value"] == TEXT
                                  for item in this.case.site.events(ASKS, "draft", since=started)), 5):
        raise BrowserError("The page did not receive the typed text")


def open_page_that_asks(this: Round, shortcut: str = "l") -> None:
    this.open_page(f"/leave.html?name={ASKS}", ASKS, shortcut)
    write_text(this)


def start_download(this: Round) -> None:
    """A download that does not end by itself. A private window asks first where the file goes."""
    remove(FOLDER)
    FOLDER.mkdir(parents=True)
    this.open_page(f"/downloads.html?name={FILES}", FILES)
    wait_for_new_window(this.case, lambda: this.browser.click_page(FILES, "unfinished"))
    save_in_panel(this.case, FOLDER / UNFINISHED_NAME)
    if not wait_until(lambda: any(FOLDER.iterdir()), 3):
        raise BrowserError("The download did not start")
    time.sleep(1)


def stays(this: Round, window: int) -> None:
    time.sleep(1)
    if not this.is_open(window):
        raise BrowserError("The window did not stay after Cancel")


def download(yes: bool, this: Round) -> None:
    window = this.private_window()
    start_download(this)
    this.press_red_button(window)
    this.expect(DOWNLOAD, yes)
    if not yes:
        stays(this, window)
    this.command_q()


def typed_text(cancel_first: bool, ordinary: bool, this: Round) -> None:
    first = this.browser.window()["id"]
    window = this.private_window()
    open_page_that_asks(this)
    if not ordinary:
        this.close_window(first)
        this.browser.bring_window_forward(window)
    this.command_q()
    this.expect(LEAVE, not cancel_first)
    if cancel_first:
        stays(this, window)
        this.command_q()


def text_and_download(cancel_first: bool, this: Round) -> None:
    """One question after the other, whichever comes first."""
    window = this.private_window()
    start_download(this)
    open_page_that_asks(this, "t")
    this.command_q()
    if not cancel_first:
        return
    if not this.answer(False):
        raise BrowserError("No question came")
    stays(this, window)
    this.command_q()


def while_it_closes(how: str, this: Round) -> None:
    """Between 0 and 0.28 seconds after the window was told to close."""
    window = this.private_window()
    if how == "Leave":
        open_page_that_asks(this)
    else:
        this.open_page(f"/titled.html?name={PLAIN}", PLAIN)
    if how == "red button":
        this.press_red_button(window)
    else:
        this.press_key("w", "cmd+shift")
    if how == "Leave":
        this.expect(LEAVE, True)
    pause = (this.number - 1) % 5 * 0.07
    this.note("pause", pause)
    time.sleep(pause)
    this.command_q()


def two_windows(this: Round) -> None:
    for number in (1, 2):
        this.private_window()
        this.open_page(f"/titled.html?name={PLAIN}-{number}", f"{PLAIN}-{number}")
    this.press_key("w", "cmd+shift")
    time.sleep(0.5)
    this.press_key("w", "cmd+shift")
    time.sleep((this.number - 1) % 3 * 0.14)
    this.command_q()


def cases() -> dict[str, Callable[[PromptCase], None]]:
    part = functools.partial
    return {
        "a download runs, Cancel, then Command-Q": rounds(part(download, False), 5),
        "a download runs, Close Window, then Command-Q": rounds(part(download, True), 5),
        "a page with typed text, Leave": rounds(part(typed_text, False, True), 5),
        "a page with typed text, Cancel, then Command-Q": rounds(part(typed_text, True, True), 5),
        "no ordinary window, Leave": rounds(part(typed_text, False, False), 3, keeps_pages=False),
        "no ordinary window, Cancel, then Command-Q": rounds(part(typed_text, True, False), 3, keeps_pages=False),
        "typed text and a download, Leave": rounds(part(text_and_download, False), 3),
        "typed text and a download, Cancel, then Command-Q": rounds(part(text_and_download, True), 3),
        "Command-Q while a window closes": rounds(part(while_it_closes, "keys"), 5),
        "Command-Q after the red button": rounds(part(while_it_closes, "red button"), 5),
        "Command-Q after Leave": rounds(part(while_it_closes, "Leave"), 5),
        "two windows close one after the other, then Command-Q": rounds(two_windows, 3)}


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, cases(), PromptCase)
