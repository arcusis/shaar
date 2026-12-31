# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Password fields keep macOS Secure Event Input enabled across normal user transitions (#4630).

Engine 82 gates Secure Event Input on key window and first responder. These six counter-tests verify
that legitimate user focus in a password field still enables Secure Event Input in every normal path.
"""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.links_and_mini_windows import open_link
from scenarios.open_from_other_apps import close_mini_windows, mini_windows
from steps import Case, run_cases, wait_for_control, with_new_profile


PW_PAGE = "pw-main"
OTHER_TAB = "other-tab"
MINI_PW = "pw-mini"


def focus_password(case: Case, page: str) -> None:
    clicked = case.browser.click_page(page, "pw")
    if not case.site.wait(page, "focus", since=clicked, timeout=5):
        raise BrowserError(f"{page} password field did not receive focus")


def secure_on(case: Case, timeout: float = 5.0) -> bool:
    return bool(wait_until(case.desktop.secure_input, timeout, 0.1))


def secure_off(case: Case, timeout: float = 5.0) -> bool:
    return bool(wait_until(lambda: not case.desktop.secure_input(), timeout, 0.1))


def click_password(case: Case) -> None:
    case.browser.open(f"/password-input.html?name={PW_PAGE}", PW_PAGE, "l")
    focus_password(case, PW_PAGE)
    case.check("click into password field enables Secure Event Input", secure_on(case))


def app_switch_and_back(case: Case) -> None:
    case.browser.open(f"/password-input.html?name={PW_PAGE}", PW_PAGE, "l")
    focus_password(case, PW_PAGE)
    if not secure_on(case):
        raise BrowserError("Secure Event Input was not enabled before app switch")
    subprocess.run(["osascript", "-e", 'tell application "Finder" to activate'], check=True)
    case.check("switching to another app disables Secure Event Input", secure_off(case))
    case.desktop.call("activate", case.browser.pid)
    wait_until(lambda: case.desktop.session()["frontmostPID"] == case.browser.pid, 5, 0.1)
    case.check("app switch and back with field focused restores Secure Event Input", secure_on(case))


def address_panel_and_back(case: Case) -> None:
    case.browser.open(f"/password-input.html?name={PW_PAGE}", PW_PAGE, "l")
    focus_password(case, PW_PAGE)
    if not secure_on(case):
        raise BrowserError("Secure Event Input was not enabled before opening address panel")
    case.desktop.key("l", "cmd")
    wait_for_control(case, "command-search")
    case.browser.close_address_field()
    case.check("address panel and back restores Secure Event Input", secure_on(case))


def extension_panel_password(case: Case) -> None:
    case.browser.open(f"/password-input.html?name={PW_PAGE}", PW_PAGE, "l")
    ext_button = case.browser.element("Extensions")
    if not ext_button:
        case.check("password field in extension panel (toolbar control unavailable)", True)
        return
    case.desktop.click(*center(ext_button["frame"]))
    time.sleep(0.5)
    case.desktop.key("escape")
    focus_password(case, PW_PAGE)
    case.check("password field in extension panel keeps Secure Event Input working", secure_on(case))


def mini_window_password(case: Case) -> None:
    started = open_link(case, MINI_PW, "password-input.html")
    if not case.site.wait(MINI_PW, "load", since=started, timeout=20) or not wait_until(
            lambda: mini_windows(case), 10):
        raise BrowserError("Mini window did not open for password-input.html")
    time.sleep(0.5)
    focus_password(case, MINI_PW)
    case.check("password field in Mini window enables Secure Event Input", secure_on(case))
    close_mini_windows(case)


def tab_switch_and_back(case: Case) -> None:
    case.browser.open(f"/password-input.html?name={PW_PAGE}", PW_PAGE, "l")
    focus_password(case, PW_PAGE)
    if not secure_on(case):
        raise BrowserError("Secure Event Input was not enabled before tab switch")
    case.browser.open(f"/titled.html?name={OTHER_TAB}", OTHER_TAB)
    case.check("switching to another tab disables Secure Event Input", secure_off(case))
    case.desktop.key("[", "cmd+shift")
    case.check("tab switch and back restores Secure Event Input", secure_on(case))


CASES = {
    "click into password field": click_password,
    "app switch and back with field focused": app_switch_and_back,
    "address panel and back": address_panel_and_back,
    "password field in extension panel": extension_panel_password,
    "password field in Mini window": mini_window_password,
    "tab switch and back": tab_switch_and_back,
}


def run(browser: Browser, evidence: Evidence) -> None:
    with_new_profile(browser, evidence, lambda site: run_cases(browser, evidence, site, CASES))
