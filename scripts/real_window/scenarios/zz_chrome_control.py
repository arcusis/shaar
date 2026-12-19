# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Temporary: what Google Chrome does after a click on a notification on the same runner."""

from pathlib import Path
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_cases
from scenarios.notifications import (allow_questions, banner, close_alerts, keyboard_after_click,
                                     start_notification_center)


TITLE = "Real window page note"


def notification(case: PromptCase) -> None:
    browser = case.browser
    start_notification_center(case)
    subprocess.run(["sudo", "defaults", "write", "/Library/Preferences/com.google.Chrome",
                    "DefaultNotificationsSetting", "-int", "1"], check=True)
    subprocess.Popen([browser.app / "Contents/MacOS/Google Chrome", f"--user-data-dir={tempfile.mkdtemp()}",
                      "--no-first-run", "--no-default-browser-check",
                      f"{case.site.origin}/notifications.html?name=chrome-sender"],
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    case.site.wait("chrome-sender", "load", timeout=30)
    browser.pid = wait_until(browser.running, 20)
    time.sleep(5)
    case.shoot("loaded")
    print("      note  macOS asked about", allow_questions(case, "Google Chrome"), flush=True)
    close_alerts(case)
    case.shoot("allowed")
    started = case.click_page("chrome-sender", "from-page")
    case.desktop.key("t", "cmd")
    time.sleep(1)
    case.desktop.type(case.site.origin + "/plain.html?name=chrome-other")
    case.desktop.key("return")
    case.site.wait("chrome-other", "load", since=started, timeout=10)
    shown = wait_until(lambda: banner(case, TITLE), 10, 0.3)
    case.shoot("banner")
    if not shown:
        raise BrowserError("Chrome shows no banner")
    case.desktop.click(*center(shown["frame"]))
    case.site.wait("chrome-sender", "note-click", since=started, timeout=8)
    time.sleep(1.5)
    case.shoot("clicked")
    keyboard = keyboard_after_click(case, "chrome-sender", TITLE)
    case.check("the tab has the keyboard after the click", keyboard["right after the click"], keyboard)
    case.desktop.key("q", "cmd")
    time.sleep(3)


def run(browser: Browser, evidence: Evidence) -> None:
    chrome = Browser(Path("/Applications/Google Chrome.app"), browser.desktop, browser.site)
    run_cases(chrome, evidence, {"chrome notification": notification})
