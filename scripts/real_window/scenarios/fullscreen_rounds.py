# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Website fullscreen, many times in a row and in every kind of window (#3955).

The failure was a race, so one pass proves little. Each round enters fullscreen twice, holds it for
five seconds and leaves once with Escape and once with the site's button. Nothing is retried.
"""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
from dataclasses import dataclass, replace
import os
import subprocess
import sys
import time

from browser import Browser, BrowserError
from desktop import DesktopError
from evidence import FAIL, Evidence
from scenarios.fullscreen import FullscreenCase, Player


ROUNDS = 10
# Enough to show that a build is broken, without spending the rest of the job on it.
MAXIMUM_FAILURES = 3
DIV = Player("player-div")
CROSS_ORIGIN = Player("cross-origin-iframe", embedded="cross-origin")


@dataclass(frozen=True)
class Place:
    """A player in one kind of window. modifiers open that window together with Command-N."""

    name: str
    player: Player
    modifiers: str = ""
    busy: bool = False

    @property
    def video(self) -> Player:
        """The player under a name of its own, so a window left open cannot answer for another."""
        return replace(self.player, name=self.name.replace(",", "").replace(" ", "-"))


PLACES = (
    Place("player div", DIV),
    Place("native controls", Player("native-controls", target="video")),
    Place("whole page", Player("whole-page", target="page")),
    Place("same-origin iframe", Player("same-origin-iframe", embedded="same-origin")),
    Place("cross-origin iframe", CROSS_ORIGIN),
    Place("own picture-in-picture handler", Player("own-handler", options="own-handler")),
    Place("Mini window, player div", DIV, "cmd+alt"),
    Place("Mini window, cross-origin iframe", CROSS_ORIGIN, "cmd+alt"),
    Place("private window, player div", DIV, "cmd+shift"),
    Place("private window, cross-origin iframe", CROSS_ORIGIN, "cmd+shift"),
    # The pauses between the reports of macOS change when the machine is slow.
    Place("busy machine, player div", DIV, busy=True),
)


@contextlib.contextmanager
def busy_machine() -> Iterator[None]:
    workers = [subprocess.Popen([sys.executable, "-c", "while True: pass"]) for _ in range(2 * (os.cpu_count() or 1))]
    try:
        yield
    finally:
        for worker in workers:
            worker.kill()
            worker.wait()


def open_player(browser: Browser, place: Place) -> None:
    path, page = place.video.path(browser), place.video.host or place.video.page
    if not place.modifiers:
        browser.open(path, page)
        return
    browser.open_window(place.modifiers)
    started = time.time()
    if "alt" in place.modifiers:
        browser.click_control("Enter address")
        browser.desktop.type(browser.site.origin + path)
        browser.desktop.key("return")
    else:
        browser.enter_address(browser.site.origin + path)
        with contextlib.suppress(BrowserError):  # A private window asks before it opens plain HTTP.
            browser.click_control("Continue with HTTP", timeout=5)
    if not browser.site.wait(page, "load", since=started, timeout=20):
        raise BrowserError(f"{page} did not load in the {place.name}")
    time.sleep(1)


class Rounds:
    def __init__(self, browser: Browser, evidence: Evidence, place: Place):
        self.browser, self.evidence, self.place = browser, evidence, place
        self.case = f"rounds {place.name}"
        # The checks of a round become one line of the report.
        self.details = Evidence(evidence.directory)
        self.fullscreen = FullscreenCase(browser, self.details, place.video)
        self.fullscreen.case = self.case
        self.entries = self.failures = 0
        self.stopped = False

    def entry(self, number: int, label: str, leave) -> bool:
        """Enters, holds and leaves. Passes only if every check of it passed."""
        first = len(self.details.checks)
        try:
            if self.fullscreen.enter(f"round {number} {label}"):
                self.fullscreen.leave(label, leave)
            failed = [item for item in self.details.checks[first:] if item.status == FAIL]
            problem = "; ".join(f"{item.name}: {item.detail}" for item in failed)
        except (BrowserError, DesktopError) as error:
            problem = str(error)
            self.fullscreen.shoot(f"9-round-{number}-{label}-stopped")
        self.entries += 1
        self.failures += bool(problem)
        self.evidence.check(self.case, f"round {number}, leaving by {label}", not problem, problem)
        return not problem

    def start(self) -> None:
        open_player(self.browser, self.place)
        if not self.fullscreen.start_video():
            raise BrowserError("The video does not play")

    def start_again(self) -> None:
        """After a failure the keyboard and stray windows are in an unknown state."""
        self.browser.start_clean()
        self.start()

    def enter_and_leave(self, ways: dict) -> None:
        for number in range(1, ROUNDS + 1):
            for label, leave in ways.items():
                if self.entry(number, label, leave):
                    continue
                if self.failures == MAXIMUM_FAILURES:
                    return
                self.start_again()

    def run(self) -> None:
        ways = {"Escape": lambda: self.browser.desktop.key("escape"),
                "the site's button": self.fullscreen.press_fullscreen_button}
        try:
            self.start()
            with busy_machine() if self.place.busy else contextlib.nullcontext():
                self.enter_and_leave(ways)
            if "alt" not in self.place.modifiers:  # A Mini window has its own address field.
                self.evidence.check(self.case, "Command-L opens the address field afterwards",
                                    self.browser.address_field_opens(), self.browser.desktop.session()["frontmost"])
        except (BrowserError, DesktopError) as error:
            self.fullscreen.shoot("9-stopped")
            self.evidence.check(self.case, "the case runs to its end", False, str(error))
            self.stopped = True
        finally:
            self.evidence.save(self.case, "page-events.json", self.fullscreen.page_events())
            self.evidence.check(
                self.case, f"{ROUNDS} rounds in a row without a failure",
                not self.failures and not self.stopped and self.entries == ROUNDS * len(ways),
                f"{self.entries - self.failures} of {self.entries} entries passed")


def run(browser: Browser, evidence: Evidence) -> None:
    for place in PLACES:
        Rounds(browser, evidence, place).run()
        browser.start_clean()
