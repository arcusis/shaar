# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What a click on the store's Add to Chrome button shows when the approval cannot appear at once (#4085).

0.3.4 says nothing: the sheet for a new Space has no line about the waiting extension, in English and
in Hebrew, and a request that ends early shows no notice. The first case should pass there.
The store is a public site; when it cannot be driven, the case is recorded as not tested.
"""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.extensions import CONSENT, NAME, STORE, open_store
from scenarios.session import close_settings, open_settings
from steps import Case, run_cases, wait_for_control
from tabs import comes_on_screen, quit_app


FAILED = "Couldn't start the installation. Try again."
WAITING = {"en": "An extension is waiting for your approval. It appears when you finish here.",
           "he": "תוסף ממתין לאישורכם. הבקשה תופיע כשתסיימו כאן."}
SPACE_NAME = {"en": "Space name", "he": "שם המרחב"}
APPROVE = {"en": CONSENT, "he": "הוספת תוסף"}
ATTEMPTS = 4
BEFORE = "before-store"
TOO_FAST = "the approval was on screen before the shortcut, each time"
LOG_FILTER = ('subsystem == "com.arcusis.browser" AND '
              '(category == "ExtensionInstall" OR category == "EngineRequests")')


def store_is_ready(case: Case, check: str) -> bool:
    if open_store(case, "l", f"{STORE}?hl=en"):  # In English also while the app is in Hebrew.
        return True
    case.not_tested(check, "the store showed no Add button")
    return False


def add(case: Case) -> None:
    case.browser.click_control("Add to Chrome")


def add_and_press(case: Case, key: str, modifiers: str) -> None:
    """The store answers within a moment, so the shortcut must follow the click at once."""
    button = wait_for_control(case, "Add to Chrome")
    case.desktop.click_and_key(*center(button["frame"]), key, modifiers)


def is_shown(case: Case, text: str, timeout: float) -> bool:
    return bool(wait_until(lambda: case.browser.element(text), timeout, 0.3))


def cancel(case: Case, language: str = "en") -> None:
    """Refuses the approval, so that nothing is installed."""
    case.desktop.key("escape")
    if not wait_until(lambda: not case.browser.element(APPROVE[language]), 5):
        raise BrowserError("Escape did not close the approval")
    time.sleep(1)


def approval_appears(case: Case) -> None:
    check = "the approval appears, without a notice"
    if not store_is_ready(case, check):
        return
    add(case)
    shown = is_shown(case, CONSENT, 30)
    case.look("approval")
    case.check(check, shown and not case.browser.element(FAILED))
    if shown:
        cancel(case)


def open_space_sheet_first(case: Case, language: str) -> bool:
    """Shift-Command-S right after the click. The approval must not have been faster."""
    for _ in range(ATTEMPTS):
        add_and_press(case, "s", "cmd+shift")
        if is_shown(case, SPACE_NAME[language], 5):
            return True
        if is_shown(case, APPROVE[language], 20):
            cancel(case, language)
    return False


def waits_behind_a_sheet(case: Case, language: str = "en") -> None:
    check = "the open sheet says that an extension waits"
    if not store_is_ready(case, check):
        return
    if not open_space_sheet_first(case, language):
        case.not_tested(check, TOO_FAST)
        return
    waits = is_shown(case, WAITING[language], 25)
    case.look("sheet")
    case.check(check, waits)
    case.desktop.key("escape")
    follows = is_shown(case, APPROVE[language], 10)
    case.look("after-the-sheet")
    case.check("the approval follows when the sheet closes", follows)
    if follows:
        cancel(case, language)


def dropped_requests(since: float) -> list[str]:
    """The lines that the app and its engine bridge logged about requests they could not ask about."""
    done = subprocess.run(["log", "show", "--style", "compact", "--last", str(int(time.monotonic() - since) + 2),
                           "--predicate", LOG_FILTER], capture_output=True, text=True, check=True)
    return [line for line in done.stdout.splitlines() if "install" in line.lower()]


def leave_page_first(case: Case) -> float | None:
    """Goes back right after the click, and returns when. None when the approval was faster each time."""
    for _ in range(ATTEMPTS):
        clicked = time.monotonic()
        add_and_press(case, "[", "cmd")
        if comes_on_screen(case, BEFORE, 5):
            return clicked
        if is_shown(case, CONSENT, 20):
            cancel(case)
    return None


def leaving_the_page(case: Case) -> None:
    """After the page is gone, either no request starts, or the user is told."""
    check = "a request that ends early shows a notice, and the log has the reason"
    case.browser.open(f"/titled.html?name={BEFORE}", BEFORE, "l")
    if not store_is_ready(case, check):
        return
    clicked = leave_page_first(case)
    if clicked is None:
        case.look("store-stays")
        case.not_tested(check, TOO_FAST)
        return
    noticed = is_shown(case, FAILED, 15)
    asked = bool(case.browser.element(CONSENT))
    case.look("left-the-page")
    logged = dropped_requests(clicked)
    case.save("log.json", logged)
    case.check("no approval appears for a page that is gone", not asked)
    if asked:
        cancel(case)
    if noticed or logged:
        case.check(check, noticed and bool(logged), {"notice": noticed, "log": logged})
    else:
        case.not_tested(check, "no request started")
    if not store_is_ready(case, "a new click shows the approval"):
        return
    add(case)
    shown = is_shown(case, CONSENT, 30)
    case.look("second-click")
    case.check("a new click shows the approval and removes the notice", shown and not case.browser.element(FAILED))
    if shown:
        cancel(case)


def start_in_hebrew(case: Case) -> None:
    """Starts the app in Hebrew, as its own language setting does after a restart."""
    quit_app(case)
    app = case.browser.info["CFBundleIdentifier"]
    subprocess.run(["defaults", "write", app, "BrowserLanguage.selection", "he"], check=True)
    subprocess.run(["defaults", "write", app, "AppleLanguages", "-array", "he"], check=True)
    case.browser.launch()


def in_hebrew(case: Case) -> None:
    start_in_hebrew(case)
    waits_behind_a_sheet(case, "he")


def nothing_installed(case: Case) -> None:
    open_settings(case.browser, "extensions")
    time.sleep(1)
    case.look("extensions")
    case.check("control: the refused requests installed nothing", not case.browser.element(f"Details for {NAME}"))
    close_settings(case.browser)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "Add to Chrome": approval_appears,
        "Add to Chrome, then a new Space": waits_behind_a_sheet,
        "Add to Chrome, then another page": leaving_the_page,
        "refused extensions": nothing_installed,
        "Add to Chrome, then a new Space, in Hebrew": in_hebrew})
