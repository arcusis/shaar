# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Leaving a looping video at the moment when it starts again.

A video that starts again has no picture data for a moment (#4135): mostly 2 to 10 ms, and up to 45 ms on a hosted
Mac. The browser asks once for the floating video. If it asks in that moment it is refused, and none opens. With
a clip of a minute that is rare. Here each round leaves shortly before a clip of ten seconds ends, a little
earlier than the last.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from functools import partial
import time

from browser import Browser, BrowserError
from evidence import Evidence
from scenarios.departures import (Departure, another_space_that_closes, click_window, place_in_the_corner,
                                  repeat_rounds)
from scenarios.fullscreen import Player
from space_order import app_times, read_log
from steps import Case, run_cases, with_new_profile


ROUNDS = 20
SHORT_CLIP = Player("loop-restart", options="short-clip")
EARLIEST, LATEST = 50, 400  # Milliseconds from the departure to the new start of the clip.
# When the clip should start again in the first and in the last round. It came 0 to 76 ms sooner than planned.
PLANNED = 130, 395
SOONEST, AHEAD = 0.3, 1.5  # Seconds before the departure in which the clip's position is read.
PATIENCE = 40
MOST_LOST_ROUNDS = 1  # In a case. In 660 rounds the way out had no effect once, so a second time is no accident.
NOT_LEFT = "The way out had no effect: Shaar is in front, and macOS reported no other active app"
RESTARTS = f"the clip starts again {EARLIEST} to {LATEST} ms after leaving"


def planned(number: int) -> float:
    """Seconds from the departure to the end of the clip. The rounds spread them evenly."""
    first, last = PLANNED
    return (first + (last - first) * (number - 1) / (ROUNDS - 1)) / 1000


def seconds_to_end(report: dict) -> float:
    video = report["state"]["video"]
    return report["at"] + video["duration"] - video["time"] - time.time()


def first_time(reports: list[dict], event: str) -> int | None:
    return next((item["ms"] for item in reports if item["event"] == event and item["ms"] >= 0), None)


@contextlib.contextmanager
def another_app(browser: Browser) -> Iterator[Callable]:
    """Has the other app and the pointer ready, and yields the departure."""
    with (browser.desktop.other_app("corner"),
          browser.desktop.prepared_click(*place_in_the_corner(browser)) as click):
        @contextlib.contextmanager
        def leave(_: Browser) -> Iterator[Callable]:
            click()
            yield lambda: click_window(browser)

        yield leave


def space_that_closes(_: Browser) -> contextlib.AbstractContextManager[Callable]:
    """Needs nothing in advance: the app in the other Space comes to the front when it starts."""
    return contextlib.nullcontext(another_space_that_closes)


class StayedInFront(Exception):
    """The user never left, so the round says nothing about the floating video."""


class TimedDeparture(Departure):
    """Has the way out ready first, and then leaves at a chosen moment of the clip."""
    moment: str  # The check that says whether the round left at that moment.
    lost_rounds = 0

    def wait_for_the_moment(self, number: int) -> None:
        raise NotImplementedError

    def leave_and_return(self, number: int, prepare: Callable) -> None:
        with prepare(self.browser) as leave:
            self.wait_for_the_moment(number)
            try:
                super().leave_and_return(number, leave)
            except StayedInFront:
                self.lose_round(f"round {number}")

    def lose_round(self, label: str) -> None:
        self.lost_rounds += 1
        self.view.not_tested(f"{self.moment} ({label})", NOT_LEFT)
        if self.lost_rounds > MOST_LOST_ROUNDS:
            raise BrowserError(f"{NOT_LEFT}, in {self.lost_rounds} rounds")

    def check_away(self, label: str, since: float, leaving: str = "leaving") -> None:
        """Asks macOS only when no video came, because a question costs time in the moment that counts."""
        if not self.opened(since) and not self.has_left(since):
            self.view.shoot(f"{label}-not-left")
            super().record(label, since)
            raise StayedInFront
        super().check_away(label, since, leaving)

    def has_left(self, since: float) -> bool:
        """An app that comes back to the front by itself was left too: macOS reported that it became active."""
        if self.browser.desktop.session()["frontmostPID"] != self.browser.pid:
            return True
        log = read_log(self.log.read_text(encoding="utf-8"))
        return any(item["event"] == "active" for item in app_times(log, time.time() - (time.monotonic() - since)))

    def wait_until_before_the_end(self, seconds: float) -> None:
        """Waits for the last click to be forgotten too, so that only the browser's own request is recorded."""
        deadline = time.monotonic() + PATIENCE
        while time.monotonic() < deadline:
            report = self.browser.site.wait(self.player.page, "state", since=time.monotonic(), timeout=5)
            if not report or report["state"]["userActive"]:
                continue
            remaining = seconds_to_end(report) - seconds
            if SOONEST < remaining < AHEAD:
                time.sleep(remaining)
                return
        raise BrowserError("The clip did not come near its end")

    def record(self, label: str, since: float) -> dict:
        found = super().record(label, since)
        self.check_moment(label, self.page_reports(time.time() - (time.monotonic() - since)))
        return found

    def check_moment(self, label: str, reports: list[dict]) -> None:
        raise NotImplementedError

    def left_in_time(self, label: str, in_time: bool, detail: dict) -> None:
        """A round that missed the moment proves nothing about the app."""
        name = f"{self.moment} ({label})"
        if in_time:
            self.view.check(name, True, detail)
        else:
            self.view.not_tested(name, detail)


class LoopDeparture(TimedDeparture):
    """Leaves when the clip is about to start again, and says when it did."""
    moment = RESTARTS

    def wait_for_the_moment(self, number: int) -> None:
        self.wait_until_before_the_end(planned(number))

    def check_moment(self, label: str, reports: list[dict]) -> None:
        times = {name: first_time(reports, event) for name, event in (
            ("clip starts again", "seeking"), ("clip has data again", "seeked"),
            ("video floats", "enterpictureinpicture"), ("page became active", "user activation"))}
        restarted = times["clip starts again"]
        self.left_in_time(label, restarted is not None and EARLIEST <= restarted <= LATEST, times)


def timed_rounds(kind: type[TimedDeparture], player: Player, rounds: int, prepare: Callable, case: Case) -> None:
    def start() -> TimedDeparture:
        departure = kind(case.browser, case.evidence, case.name.removeprefix("departure "), player, False)
        departure.start()
        return departure

    repeat_rounds(case.browser, case.evidence, start, rounds, prepare)


def run(browser: Browser, evidence: Evidence) -> None:
    ways = {"another app": another_app, "another Space that closes": space_that_closes}
    cases = {f"departure {name}, as the clip starts again": partial(timed_rounds, LoopDeparture, SHORT_CLIP, ROUNDS, way)
             for name, way in ways.items()}
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases.items()})
