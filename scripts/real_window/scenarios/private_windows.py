# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Private windows: what a site stored is gone after the last private window closes."""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from scenarios.session import (AccountHandler, Steps, account, find, history_shows, is_user, open_account, press,
                               press_key, sign_in)


MARKER = "browser.private.marker"
ALLOW_COOKIES = "Allow cookies for this site"


def private_windows(browser: Browser) -> int:
    return len(browser.elements(MARKER))


def open_private_window(steps: Steps) -> None:
    before = private_windows(steps.browser)
    press_key(steps.browser, "n", "cmd+shift")
    if not wait_until(lambda: private_windows(steps.browser) > before, 10):
        steps.shoot("no-private-window")
        raise BrowserError("Shift-Command-N opened no private window")
    time.sleep(1)


def close_window(steps: Steps) -> None:
    before = private_windows(steps.browser)
    steps.desktop.key("w", "cmd+shift")
    if not wait_until(lambda: private_windows(steps.browser) == before - 1, 10):
        steps.shoot("window-stays")
        raise BrowserError("Shift-Command-W did not close the private window")
    time.sleep(2)


def open_privately(steps: Steps, path: str, page: str) -> None:
    """Opens a loopback page. A private window asks first, because the address is plain HTTP."""
    browser = steps.browser
    started = time.time()
    browser.enter_address(browser.site.origin + path)
    proceed = find(browser, "Continue with HTTP", "AXButton", timeout=5)
    if proceed:
        steps.shoot("http-question")
        press(browser, "Continue with HTTP", "AXButton")
    if not browser.site.wait(page, "load", since=started, timeout=20):
        raise BrowserError(f"{page} did not load in the private window")
    time.sleep(1)


def private_account(steps: Steps, page: str) -> dict | None:
    started = time.time()
    open_privately(steps, f"/account.html?name={page}", page)
    return account(steps.browser, page, started)


def allow_cookies(steps: Steps, page: str) -> None:
    """Turns on the site's cookie switch and reloads, as the panel asks."""
    browser = steps.browser
    press(browser, "Site controls", "AXButton")
    switch = find(browser, ALLOW_COOKIES, "AXCheckBox", "AXSwitch")
    steps.shoot("site-controls")
    if not switch:
        raise BrowserError("The private site controls show no cookie switch")
    frame = switch["frame"]
    browser.desktop.click(frame["x"] + frame["width"] - 14, frame["y"] + frame["height"] / 2)
    time.sleep(1)
    steps.shoot("cookies-allowed")
    browser.desktop.key("escape")
    time.sleep(0.5)
    started = time.time()
    press_key(browser, "r", "cmd")
    if not account(browser, page, started):
        raise BrowserError("The private page did not reload")


def sign_in_privately(steps: Steps) -> None:
    browser = steps.browser
    open_private_window(steps)
    steps.shoot("private-window")
    state = private_account(steps, "private")
    steps.check("a private window does not see the regular sign-in", is_user(state, None), state)
    blocked = sign_in(browser, "private", "carol")
    steps.shoot("cookies-blocked")
    steps.check("a private window blocks cookies until they are allowed", is_user(blocked, None), blocked)
    allow_cookies(steps, "private")
    state = sign_in(browser, "private", "carol")
    steps.shoot("private-signed-in")
    steps.check("once cookies are allowed the sign-in works", is_user(state, "carol"), state)
    steps.check("once cookies are allowed the page can store data", state and state["stored"] == "carol", state)
    state = private_account(steps, "private-tab")
    steps.check("control: a second private tab sees the data", is_user(state, "carol"), state)


def closing_one_window(steps: Steps) -> None:
    """The data lives as long as any private window does."""
    browser = steps.browser
    open_private_window(steps)
    private_account(steps, "other-window")
    allow_cookies(steps, "other-window")
    state = browser.site.events("other-window", "account")[-1]["data"]
    steps.shoot("second-private-window")
    steps.check("control: a second private window sees the data", is_user(state, "carol"), state)
    close_window(steps)
    close_window(steps)
    steps.shoot("private-windows-closed")


def data_is_gone(steps: Steps) -> None:
    browser = steps.browser
    open_private_window(steps)
    private_account(steps, "later")
    allow_cookies(steps, "later")
    state = browser.site.events("later", "account")[-1]["data"]
    steps.shoot("new-private-window")
    steps.check("a new private window has neither the cookie nor the stored data",
                is_user(state, None) and state["stored"] is None, state)
    close_window(steps)


def regular_window_is_untouched(steps: Steps) -> None:
    browser = steps.browser
    state = open_account(browser, "regular-again")
    steps.shoot("regular-window")
    steps.check("the regular window keeps its own sign-in", is_user(state, "alice"), state)
    browser.open("/titled.html?name=regular-visit", "regular-visit")
    press_key(browser, "y", "cmd")
    time.sleep(1)
    steps.shoot("history")
    steps.check("control: history lists the regular page", history_shows(browser, "Page regular-visit"))
    steps.check("history does not list the private page", not history_shows(browser, "Page private-visit"))
    browser.desktop.key("escape")


def run(browser: Browser, evidence: Evidence) -> None:
    browser.site.RequestHandlerClass = AccountHandler
    steps = Steps(browser, evidence, "private windows")
    open_account(browser, "regular")
    steps.check("the regular window signs in", is_user(sign_in(browser, "regular", "alice"), "alice"))
    sign_in_privately(steps)
    open_privately(steps, "/titled.html?name=private-visit", "private-visit")
    closing_one_window(steps)
    data_is_gone(steps)
    regular_window_is_untouched(steps)
