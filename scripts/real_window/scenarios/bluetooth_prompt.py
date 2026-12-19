# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""macOS must not ask for Bluetooth because a page opened. A click on a device chooser may ask."""

from __future__ import annotations

import time

import bluetooth_calls
from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence


CASE = "bluetooth"
TURNS = 5


def restart(browser: Browser) -> None:
    if browser.running() and not browser.quit():
        raise BrowserError("The app did not quit")
    bluetooth_calls.forget_answer(browser.info["CFBundleIdentifier"])
    browser.launch()


def check_chooser(browser: Browser, evidence: Evidence) -> None:
    """Records what a click on requestDevice does. The runner has no Bluetooth hardware."""
    restart(browser)
    page = "device-chooser"
    browser.enter_address(f"{browser.site.other_origin}/bluetooth.html?name={page}")
    if not browser.site.wait(page, "load", timeout=20):
        raise BrowserError("The chooser page did not load")
    time.sleep(1)
    clicked = browser.click_page(page, "choose")
    asked = wait_until(lambda: bluetooth_calls.prompt_window(browser.desktop), bluetooth_calls.WAIT)
    browser.desktop.screenshot(evidence.path(CASE, f"{page}.png"))
    text = browser.desktop.dismiss_system_prompt() if asked else None
    answer = browser.site.wait(page, "answer", since=clicked, timeout=5)
    evidence.check(CASE, "a click on requestDevice gets an answer or a question", bool(asked or answer),
                   {"prompt": text, "answer": answer and answer["data"]})


def run(browser: Browser, evidence: Evidence) -> None:
    subject = bluetooth_calls.Subject(CASE, lambda: restart(browser), browser.enter_address)
    bluetooth_calls.check_page_loads(subject, browser.desktop, browser.site, evidence, TURNS)
    check_chooser(browser, evidence)
