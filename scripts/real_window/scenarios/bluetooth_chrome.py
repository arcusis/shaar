# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The same pages in the runner's Google Chrome, to compare with."""

from __future__ import annotations

import contextlib
import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time

import bluetooth_calls
from browser import Browser, BrowserError
from desktop import Desktop, center, wait_until, walk
from evidence import Evidence


CASE = "bluetooth in Chrome"
APP = Path("/Applications/Google Chrome.app")
IDENTIFIER = "com.google.Chrome"
TURNS = 2


class Chrome:
    def __init__(self, desktop: Desktop, profile: Path):
        self.desktop, self.profile = desktop, profile

    def running(self) -> int:
        return (self.desktop.call("pid", IDENTIFIER) or [0])[0]

    def open(self, url: str = "about:blank") -> None:
        subprocess.run(["open", "-na", APP, "--args", f"--user-data-dir={self.profile}", "--no-first-run",
                        "--no-default-browser-check", url], check=True)

    def stop(self) -> None:
        if pid := self.running():
            with contextlib.suppress(ProcessLookupError):
                os.kill(pid, signal.SIGTERM)
        if not wait_until(lambda: not self.running(), 20):
            raise BrowserError("Chrome did not stop")

    def restart(self) -> None:
        self.stop()
        bluetooth_calls.forget_answer(IDENTIFIER)
        self.open()
        if not wait_until(self.running, 30):
            raise BrowserError("Chrome did not start")
        time.sleep(4)


def check_chooser(chrome: Chrome, browser: Browser, evidence: Evidence) -> None:
    chrome.restart()
    page = "chrome-device-chooser"
    chrome.open(f"{browser.site.other_origin}/bluetooth.html?name={page}")
    if not browser.site.wait(page, "load", timeout=20):
        raise BrowserError("The chooser page did not load in Chrome")
    time.sleep(1)
    button = next((node for node in walk(chrome.desktop.tree(chrome.running()))
                   if node.get("title") == "Choose a Bluetooth device" and "frame" in node), None)
    if not button:
        evidence.not_tested(CASE, "a click on requestDevice", "the button was not found")
        return
    clicked = time.time()
    chrome.desktop.click(*center(button["frame"]))
    asked = wait_until(lambda: bluetooth_calls.prompt_window(chrome.desktop), bluetooth_calls.WAIT)
    chrome.desktop.screenshot(evidence.path(CASE, f"{page}.png"))
    text = chrome.desktop.dismiss_system_prompt() if asked else None
    answer = browser.site.wait(page, "answer", since=clicked, timeout=5)
    evidence.check(CASE, "a click on requestDevice gets an answer or a question", bool(asked or answer),
                   {"prompt": text, "answer": answer and answer["data"]})


def run(browser: Browser, evidence: Evidence) -> None:
    if not APP.is_dir():
        evidence.not_tested(CASE, "macOS does not ask in Chrome", "Chrome is not installed on this runner")
        return
    browser.quit()
    with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as profile:
        chrome = Chrome(browser.desktop, Path(profile))
        subject = bluetooth_calls.Subject(CASE, chrome.restart, chrome.open)
        bluetooth_calls.check_page_loads(subject, browser.desktop, browser.site, evidence, TURNS)
        check_chooser(chrome, browser, evidence)
        chrome.stop()
