# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A playing video with a sheet open, and with Stage Manager on (#4039).

0.3.4 can leave the floating video open after a return, also with Stage Manager on. The sheet case
should pass there: it guards the rule that windows of the browser itself are not another app.
"""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
import subprocess
import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from scenarios.departures import VIDEO, Departure, another_space_that_closes, disturbs_the_next_round
from steps import Case, run_cases


STAGE_MANAGER = ("com.apple.WindowManager", "GloballyEnabled")
STAGE_MANAGER_ROUNDS = 40


def play(case: Case) -> Departure:
    """Starts with a new profile, so that no earlier page of the same name reports."""
    case.browser.start_clean()
    departure = Departure(case.browser, case.evidence, case.name, VIDEO, False)
    departure.start()
    return departure


def check_no_floating_video(case: Case, check: str, since: float) -> None:
    """Nothing may happen, so this waits longer than the app needs to float a video."""
    floated = bool(case.site.wait(VIDEO.page, "enterpictureinpicture", since=since, timeout=4))
    state = case.site.state(VIDEO.page) or {}
    playing = bool(state) and not state["video"]["paused"]
    case.check(check, playing and not floated and not state["pictureInPicture"],
               {"floated": floated, "playing": playing})


def sheet(case: Case) -> None:
    play(case)
    started = time.monotonic()
    case.desktop.key("s", "cmd+shift")
    if not wait_until(lambda: case.browser.element("Space name"), 8):
        raise BrowserError("The sheet for a new Space did not open")
    check_no_floating_video(case, "the video stays in the page behind a sheet", started)
    started = time.monotonic()
    case.browser.click_control("Change Space Icon")
    if not wait_until(lambda: case.browser.element("Search icons"), 8):
        raise BrowserError("The icons did not open")
    case.look("icons-over-the-sheet")
    check_no_floating_video(case, "the video stays in the page behind a popover of the sheet", started)
    for text in ("Search icons", "Space name"):
        case.desktop.key("escape")
        wait_until(lambda: not case.browser.element(text), 5)


@contextlib.contextmanager
def stage_manager(case: Case) -> Iterator[bool]:
    """Switches Stage Manager on. Yields whether macOS then shows its strip."""
    def switch(state: str) -> None:
        subprocess.run(["defaults", "write", *STAGE_MANAGER, "-bool", state], check=True)

    switch("true")
    try:
        yield bool(wait_until(lambda: any(item["owner"] == "WindowManager" for item in case.desktop.windows()), 10))
    finally:
        switch("false")
        time.sleep(2)


def with_stage_manager(case: Case) -> None:
    with stage_manager(case) as is_on:
        case.look("stage-manager")
        if not is_on:
            case.not_tested("the floating video closes on return with Stage Manager on",
                            "macOS showed no Stage Manager windows")
            return
        departure = play(case)
        for number in range(1, STAGE_MANAGER_ROUNDS + 1):
            first = len(case.evidence.checks)
            departure.round(number, another_space_that_closes)
            if disturbs_the_next_round(case.evidence.checks[first:]):
                return  # A video that stays open would make every later round fail too.


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "video behind a sheet": sheet,
        "video with Stage Manager": with_stage_manager})
