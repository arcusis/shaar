# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Links that start Shaar, and the page of a Mini window that was closed (#4031, #4032).

In 0.3.4 a link that starts Shaar opens behind the browser window, also on the first run, and the page
of a closed Mini window keeps running. A link while Shaar runs opens in front, and the page of a closed
tab ends, in 0.3.4 too: they are the controls.
"""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from scenarios.open_from_other_apps import MINI_WINDOW, close_mini_windows, mini_windows
from steps import Case, run_cases, wait_for_control
from tabs import quit_app


SETTLE = 4  # The browser window may still come in front of a Mini window that is already there.
SILENCE, PATIENCE = 3, 30  # A page behind a window reports at least once a second.


def open_link(case: Case, page: str, file: str = "titled.html") -> float:
    """What another app does with a link. Starts Shaar when it does not run."""
    started = time.monotonic()
    subprocess.run(["open", "-a", case.browser.app, f"{case.site.origin}/{file}?name={page}"], check=True)
    case.browser.pid = wait_until(case.browser.running, 30) or 0
    if not case.browser.pid:
        raise BrowserError("The app did not start")
    return started


def check_in_front(case: Case, name: str, page: str, started: float) -> None:
    """The Mini window has to be in front of the browser window, so both have to be there."""
    loaded = bool(case.site.wait(page, "load", since=started, timeout=30))
    both = bool(wait_until(lambda: mini_windows(case) and len(case.browser.ordinary_windows()) > 1, 20, 0.3))
    time.sleep(SETTLE)
    order = [item["title"] for item in case.browser.ordinary_windows()]
    active = case.desktop.session()["frontmostPID"] == case.browser.pid
    case.look(page)
    case.check(name, loaded and both and order[:1] == [MINI_WINDOW] and active,
               {"loaded": loaded, "windows from front to back": order, "Shaar is active": active})


def while_running(case: Case) -> None:
    check_in_front(case, "control: a link while Shaar runs opens in front", "link-running",
                   open_link(case, "link-running"))
    close_mini_windows(case)


def starts_shaar(case: Case) -> None:
    quit_app(case)
    check_in_front(case, "a link that starts Shaar opens in front of the browser window", "link-start",
                   open_link(case, "link-start"))
    close_mini_windows(case)


def on_first_run(case: Case) -> None:
    quit_app(case)
    case.browser.reset_profile()
    started = open_link(case, "link-first-run")
    wait_for_control(case, "Skip Setup", 40)
    time.sleep(1)
    case.browser.skip_first_run()
    check_in_front(case, "a link that starts Shaar for the first time is in front after setup", "link-first-run",
                   started)
    close_mini_windows(case)


def page_ends(case: Case, page: str) -> bool:
    """Whether the page stops reporting. One that still runs is given time, because closing can take a moment."""
    return bool(wait_until(
        lambda: not case.site.wait(page, "state", since=time.monotonic(), timeout=SILENCE), PATIENCE))


def closed_page(case: Case) -> None:
    case.browser.open("/titled.html?name=closed-tab", "closed-tab")
    case.browser.close_tab()
    case.check("control: the page of a closed tab ends", page_ends(case, "closed-tab"))
    started = open_link(case, "closed-mini")
    if not case.site.wait("closed-mini", "load", since=started, timeout=20) or not wait_until(
            lambda: mini_windows(case), 10):
        raise BrowserError("The link opened no Mini window")
    time.sleep(1)
    case.check("control: the page of the open Mini window reports", bool(case.site.state("closed-mini")))
    close_mini_windows(case)
    ended = page_ends(case, "closed-mini")
    case.look("closed")
    case.check("the page of a closed Mini window ends", ended, case.site.state("closed-mini", 2))


def run(browser: Browser, evidence: Evidence) -> None:
    browser.open("/titled.html?name=main", "main", "l")
    run_cases(browser, evidence, {
        "link while Shaar runs": while_running,
        "closed Mini window": closed_page,
        "link that starts Shaar": starts_shaar,
        "link on the first run": on_first_run})
