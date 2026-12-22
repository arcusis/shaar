# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Which comes first: the floating video, or the fullscreen Space of the app that the user goes to (#4111).

The other app goes fullscreen after different delays, so that its Space is made before or after the video opens.
The last cases have the Space in front before the video opens, and Stage Manager on. `space_order` has the rule.

In 0.3.4 only Shaar's transparent controls reach that Space, so the video is never drawn there.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from functools import partial

from browser import Browser
from evidence import Evidence
from scenarios.departures import VIDEO, Departure, repeat_rounds, space_on_the_right, start_beside_open_app
from scenarios.floating_video_cases import stage_manager
from steps import Case, run_cases, with_new_profile


DELAYS = (0, 100, 200, 300, 500)  # Milliseconds. The other scenarios always have 500.
ROUNDS = 10
RECORDED = "the order of Space and video is recorded"


@contextlib.contextmanager
def fullscreen_after(delay: int, browser: Browser) -> Iterator[Callable]:
    """Another app comes to the front and goes fullscreen after the delay. It quits for the way back."""
    with browser.desktop.other_app("space", delay) as app:
        yield app.terminate


class OrderedDeparture(Departure):
    """A departure that says in the report what came first."""

    def record(self, label: str, since: float) -> dict:
        times = super().record(label, since)
        name = f"{RECORDED} ({label})"
        if times["Space exists"] is None or times["video shown"] is None:
            self.view.not_tested(name, times)
        else:
            self.view.check(name, True, times)
        return times


def started(case: Case, start: Callable[[Departure], None] = Departure.start) -> OrderedDeparture:
    departure = OrderedDeparture(case.browser, case.evidence, case.name.removeprefix("departure "), VIDEO, False)
    start(departure)
    return departure


def ten_rounds(delay: int, case: Case) -> None:
    repeat_rounds(case.browser, case.evidence, partial(started, case), ROUNDS, partial(fullscreen_after, delay))


def already_fullscreen(case: Case) -> None:
    with case.desktop.other_app("space"):
        repeat_rounds(case.browser, case.evidence, partial(started, case, start_beside_open_app), ROUNDS,
                      space_on_the_right)


def with_stage_manager(case: Case) -> None:
    """A new profile for each round, because the first video after a start opens latest."""
    with stage_manager(case) as is_on:
        if not is_on:
            case.not_tested(RECORDED, "macOS showed no Stage Manager windows")
            return
        for number in range(1, ROUNDS + 1):
            case.browser.start_clean()
            started(case).round(number, partial(fullscreen_after, DELAYS[-1]))


def run(browser: Browser, evidence: Evidence) -> None:
    cases = {f"departure to an app that goes fullscreen after {delay} ms": with_new_profile(partial(ten_rounds, delay))
             for delay in DELAYS}
    cases["departure to an app that is already fullscreen, recorded"] = with_new_profile(already_fullscreen)
    cases["departure to an app that goes fullscreen, with Stage Manager"] = with_stage_manager
    run_cases(browser, evidence, cases)
