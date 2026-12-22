# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Tabs with local HTML and PDF files after a normal relaunch and after the app was killed (#3974).

One file is deleted before the last launch: its tab must not show the old page.
"""

from __future__ import annotations

from pathlib import Path
import shutil
import subprocess
import time

from browser import Browser
from desktop import wait_until
from evidence import Evidence
from scenarios.finder_open_with import (LocalFileCase, click_tab, current_address, dismiss_app_alerts, make_html,
                                        pdf_page_number, wait_for_colour)
from scenarios.session import RESTORE, kill
from site_server import PAGES
from steps import run_cases
from tabs import tab_count, titles


FOLDER = Path.home() / "Shaar file tab relaunch"
HTTP_PAGE, HTTP_TITLE, HTTP_COLOUR = "relaunch-http", "Plain page", (224, 96, 16)
HTML, HTML_TITLE, HTML_COLOUR = FOLDER / "local-hebrew עמוד 1.html", "Local File Tab", (24, 156, 104)
PDF, PDF_COLOUR = FOLDER / "colours.pdf", (199, 41, 41)
DELETED, DELETED_TITLE, DELETED_COLOUR = FOLDER / "vanishing-local.html", "Vanishing Local File", (156, 48, 184)
SAVE_SECONDS = 3  # The app saves its open tabs a moment after they change.


def prepare_files() -> None:
    shutil.rmtree(FOLDER, ignore_errors=True)
    FOLDER.mkdir()
    make_html(HTML, HTML_TITLE, HTML_COLOUR)
    make_html(DELETED, DELETED_TITLE, DELETED_COLOUR)
    shutil.copy2(PAGES / "colours.pdf", PDF)


def open_file(browser: Browser, path: Path) -> None:
    before = tab_count(browser)
    subprocess.run(["open", "-a", browser.app, path], check=True)
    wait_until(lambda: tab_count(browser) > before or dismiss_app_alerts(browser), 15, 0.25)
    time.sleep(1.5)


def check_html_tab(case: LocalFileCase, when: str) -> None:
    clicked = click_tab(case, HTML_TITLE) or click_tab(case, HTML.stem)
    drawn, pixel = wait_for_colour(case, [HTML_COLOUR], f"{when}-local-html", 12)
    address = current_address(case.browser)
    case.check(f"{when}: the local HTML tab is restored and drawn", clicked and drawn,
               {"clicked": clicked, "pixel": pixel})
    case.check(f"{when}: the local HTML tab keeps its file:// address",
               address["full"].startswith("file://"), address)


def check_pdf_tab(case: LocalFileCase, when: str) -> None:
    clicked = click_tab(case, PDF.stem)
    drawn, pixel = wait_for_colour(case, [PDF_COLOUR], f"{when}-local-pdf", 12)
    wait_until(lambda: pdf_page_number(case.browser) == "1", 8, 0.3)
    number, address = pdf_page_number(case.browser), current_address(case.browser)
    case.check(f"{when}: the local PDF tab is restored and draws page 1", clicked and drawn and number == "1",
               {"clicked": clicked, "pixel": pixel, "page number": number})
    case.check(f"{when}: the local PDF tab keeps its file:// address", address["full"].startswith("file://"), address)


def check_tab_of_deleted_file(case: LocalFileCase, when: str) -> None:
    clicked = click_tab(case, DELETED_TITLE) or click_tab(case, DELETED.stem)
    if DELETED.exists():
        drawn, pixel = wait_for_colour(case, [DELETED_COLOUR], f"{when}-fourth-file", 12)
        address = current_address(case.browser)
        case.check(f"{when}: control tab renders while its local file still exists on disk",
                   clicked and drawn and address["full"].startswith("file://"),
                   {"clicked": clicked, "pixel": pixel, "address": address})
        return
    time.sleep(3)
    drawn, pixel = wait_for_colour(case, [DELETED_COLOUR], f"{when}-deleted-file", 0)
    case.look(f"{when}-deleted-file-state")
    case.check(f"{when}: control: deleted local file tab is selected and no longer draws its old colour",
               clicked and pixel and not drawn, {"clicked": clicked, "pixel": pixel})


def check_tabs(case: LocalFileCase, when: str) -> None:
    case.save(f"{when}-tabs.json", titles(case.browser))
    clicked = click_tab(case, HTTP_TITLE)
    drawn, pixel = wait_for_colour(case, [HTTP_COLOUR], f"{when}-http")
    case.check(f"{when}: the HTTP tab is restored and drawn", clicked and drawn, {"clicked": clicked, "pixel": pixel})
    check_html_tab(case, when)
    check_pdf_tab(case, when)
    check_tab_of_deleted_file(case, when)


def before_relaunch(case: LocalFileCase) -> None:
    case.browser.open(f"/plain.html?name={HTTP_PAGE}", HTTP_PAGE)
    for path in (HTML, PDF, DELETED):
        open_file(case.browser, path)
    case.look("opened")
    check_tabs(case, "before relaunch")
    time.sleep(SAVE_SECONDS)


def after_quit(case: LocalFileCase) -> None:
    expected, old = titles(case.browser), case.browser.pid
    stopped = case.browser.quit()
    if not stopped:
        case.browser.stop()
    case.check("Command-Q ends the app cleanly", stopped, old)
    case.browser.launch()
    time.sleep(3)
    case.look("relaunched")
    case.check("relaunch after Command-Q starts a new process without first-run setup",
               case.browser.pid != old and not case.browser.element("Skip Setup"),
               {"old": old, "new": case.browser.pid})
    case.check("Command-Q relaunch shows no Restore Session offer", not case.browser.element(RESTORE))
    check_tabs(case, "Command-Q")
    shown = titles(case.browser)
    case.check("Command-Q relaunch keeps the exact tab order", shown == expected, {"before": expected, "after": shown})
    time.sleep(SAVE_SECONDS)


def after_kill(case: LocalFileCase) -> None:
    old = kill(case.browser)
    case.check("SIGKILL terminates the app process", not case.browser.running(), old)
    DELETED.unlink()
    case.browser.launch()
    time.sleep(3.5)
    case.look("relaunched")
    case.check("relaunch after SIGKILL starts a new process", case.browser.pid != old and case.browser.large_windows(),
               {"old": old, "new": case.browser.pid})
    check_tabs(case, "SIGKILL")


def run(browser: Browser, evidence: Evidence) -> None:
    prepare_files()
    try:
        run_cases(browser, evidence, {
            "file tabs before relaunch": before_relaunch,
            "file tabs after Command-Q relaunch": after_quit,
            "file tabs after SIGKILL relaunch": after_kill}, LocalFileCase)
    finally:
        shutil.rmtree(FOLDER, ignore_errors=True)
