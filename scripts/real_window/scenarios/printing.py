# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Print with Command-P and with window.print(), and save as PDF in the system's print panel."""

from __future__ import annotations

from pathlib import Path
import time

from browser import Browser
from desktop import center, wait_until
from evidence import Evidence
from steps import Case, has_lines, print_panel, print_to_pdf, run_cases


FOLDER = Path.home() / "Shaar printed pages"
SHEETS = [["First sheet: lighthouse", "The kestrel waits by the harbour wall."],
          ["Second sheet: breakwater", "Ten ropes and a lantern."],
          ["Third sheet: driftwood", "The last line of the page is a cormorant."]]
WRONG = [*SHEETS[:2], ["Third sheet: driftwood", "A line that the page does not have."]]
SCREEN_ONLY = "Button that prints"


def check_pdf(case: Case, pages: list[str]) -> None:
    case.check("the PDF has every page with its text", has_lines(pages, SHEETS), pages)
    case.check("the PDF leaves out what the page hides in print",
               bool(pages) and not any(SCREEN_ONLY in text for text in pages), pages)
    case.check("control: a missing line is noticed", not has_lines(pages, WRONG))


def open_page(case: Case) -> str:
    """A name of its own for each case, so that an older tab cannot answer for this one."""
    page = case.name.replace(" ", "-")
    case.browser.open(f"/print.html?name={page}", page)
    return page


def check_page_lives(case: Case, page: str) -> None:
    case.check("the page answers after printing", bool(case.site.state(page)))


def panel_is_open(case: Case) -> bool:
    return any(item["title"] == "Print" for item in case.browser.windows())


def command_p(case: Case) -> None:
    page = open_page(case)
    case.check("no print panel is open before", not panel_is_open(case))
    case.desktop.key("p", "cmd")
    print_panel(case)
    check_pdf(case, print_to_pdf(case, FOLDER / "command-p.pdf"))
    check_page_lives(case, page)


def window_print(case: Case) -> None:
    page = open_page(case)
    started = case.browser.click_page(page, "print")
    print_panel(case)
    check_pdf(case, print_to_pdf(case, FOLDER / "window-print.pdf"))
    case.check("the page hears that printing ended",
               bool(case.site.wait(page, "afterprint", since=started)))
    check_page_lives(case, page)


def cancelled(case: Case) -> None:
    """Cancels the panel that the page opened, then opens it again with the keyboard."""
    page = open_page(case)
    started = case.browser.click_page(page, "print")
    print_panel(case)
    case.desktop.key("escape")
    closed = wait_until(lambda: not panel_is_open(case), 8)
    time.sleep(1)
    case.look("cancelled")
    case.check("Cancel closes the panel", bool(closed))
    case.check("the page hears that printing ended",
               bool(case.site.wait(page, "afterprint", since=started)))
    check_page_lives(case, page)
    case.desktop.key("p", "cmd")
    print_panel(case)
    case.check("the panel opens again after Cancel", panel_is_open(case))
    case.desktop.key("escape")
    case.check("Cancel closes the second panel", bool(wait_until(lambda: not panel_is_open(case), 8)))


def quit_after_cancel(case: Case) -> None:
    """Opens and cancels the print panel itself, then presses Command-Q a moment later."""
    open_page(case)
    case.desktop.key("p", "cmd")
    print_panel(case)
    case.desktop.key("escape")
    if not wait_until(lambda: not panel_is_open(case), 8):
        case.check("Command-Q quits the app after a cancelled print", False, "print panel did not close")
        return
    time.sleep(0.5)
    if not case.check("Command-Q quits the app after a cancelled print", case.browser.quit()):
        case.look("still-running")
        case.desktop.click(*center(case.browser.window()["frame"]))
        print(f"A second Command-Q quits the app: {case.browser.quit()}", flush=True)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"print with Command-P": command_p, "print with window.print": window_print,
                                  "print cancelled": cancelled, "quit after a cancelled print": quit_after_cancel})
