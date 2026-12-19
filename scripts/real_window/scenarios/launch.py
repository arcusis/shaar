# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""First run, pages, tabs, and quitting with the tabs restored afterwards."""

from __future__ import annotations

import time

from browser import Browser
from desktop import center, wait_until
from evidence import Evidence
from scenarios.fullscreen import is_clip


CASE = "launch"
TAB = "sidebar-tab-select-"


def tab_count(browser: Browser) -> int:
    return len(browser.elements(TAB))


def run(browser: Browser, evidence: Evidence) -> None:
    def check(name: str, passed: bool, detail: object = "") -> bool:
        return evidence.check(CASE, name, passed, detail)

    def shoot(name: str):
        path = evidence.path(CASE, f"{name}.png")
        browser.desktop.screenshot(path)
        return path

    shoot("1-browser")
    check("the browser window opens after first-run setup", bool(browser.window()), browser.window())
    browser.open("/plain.html?name=first", "first")
    image = shoot("2-page")
    window = browser.window()["frame"]
    check("a page loads and is drawn", is_clip(browser.desktop.pixels(image, [center(window)])[0]), window)
    one = tab_count(browser)

    browser.open("/plain.html?name=second", "second")
    shoot("3-second-tab")
    two = tab_count(browser)
    check("a new tab adds one tab", two == one + 1, {"before": one, "after": two})
    first = browser.site.state("first", timeout=3)
    check("the page behind is no longer visible", bool(first and first["hidden"]), first)

    browser.open("/plain.html?name=third", "third")
    closing = time.monotonic()
    browser.desktop.key("w", "cmd")
    gone = wait_until(lambda: tab_count(browser) == two, 5)
    closed = bool(browser.site.wait("third", "pagehide", since=closing, timeout=5))
    shoot("4-closed-tab")
    check("closing a tab removes it and ends its page", bool(gone and closed),
          {"tabs": tab_count(browser), "pagehide": closed})

    time.sleep(2)
    check("the app quits", browser.quit())
    shoot("5-quit")
    started = time.monotonic()
    browser.launch()
    restored = browser.site.wait("second", "load", since=started, timeout=15)
    time.sleep(1)
    shoot("6-relaunched")
    check("relaunch shows the browser, not first-run setup", not browser.element("Skip Setup"))
    check("the last open page loads again", bool(restored))
    check("the tabs are restored", tab_count(browser) == two, {"before": two, "after": tab_count(browser)})
