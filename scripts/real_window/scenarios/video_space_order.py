# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Which comes first: the floating video, or the fullscreen Space of the app that the user goes to (#4111).

macOS seems to give a window its Spaces when it is shown, so a video that opens after the other app's Space
exists is missing there. The other app therefore goes fullscreen after different delays, from "the Space comes
first" to "the video comes first". The last cases have the Space before the departure, and Stage Manager on.

In 0.3.4 only Shaar's transparent controls reach that Space, so the video is never drawn there.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from functools import partial
import json
import time

from browser import Browser
from evidence import Evidence
from scenarios.departures import VIDEO, Departure, repeat_rounds, space_on_the_right, start_beside_open_app
from scenarios.floating_video_cases import stage_manager
from steps import Case, run_cases, with_new_profile


DELAYS = (0, 100, 200, 300, 500)  # Milliseconds. The other scenarios always have 500.
ROUNDS = 10
VIDEO_TITLE = "Picture in Picture"
RECORDED = "the order of Space and video is recorded"


@contextlib.contextmanager
def fullscreen_after(delay: int, browser: Browser) -> Iterator[Callable]:
    """Another app comes to the front and goes fullscreen after the delay. It quits for the way back."""
    with browser.desktop.other_app("space", delay) as app:
        yield app.terminate


def read_log(text: str) -> list[dict]:
    """The watcher still writes, so the last line can be incomplete."""
    return [json.loads(line) for line in text[:text.rfind("\n") + 1].splitlines()]


def fullscreen_spaces(item: dict) -> set[int]:
    return {space["id"] for space in item["spaces"] if space["fullscreen"]}


def space_in_front(item: dict) -> int | None:
    return next((space["id"] for space in item["spaces"] if space["inFront"]), None)


def space_times(log: list[dict], after: Callable[[dict], int]) -> dict:
    """When a fullscreen Space came into being, and when another Space came to the front."""
    reports = [item for item in log if item["event"] == "Spaces"]
    if not reports:
        return {"Space exists": None, "Space in front": None, "front Space": None}
    before, last = reports[0], reports[-1]
    created = next((after(item) for item in reports if fullscreen_spaces(item) - fullscreen_spaces(before)), None)
    if created is None and fullscreen_spaces(before):
        created = "before"
    changed = next((after(item) for item in reports if space_in_front(item) != space_in_front(before)), None)
    return {"Space exists": created, "Space in front": changed, "front Space": space_in_front(last)}


def video_times(log: list[dict], after: Callable[[dict], int]) -> dict:
    """When the video's window came into being, got its Spaces, and was on the screen."""
    windows = {item["id"] for item in log if item.get("title") == VIDEO_TITLE}
    states = [item for item in log if item.get("id") in windows and "onScreen" in item]
    on_screen = [[after(item), item["onScreen"]] for index, item in enumerate(states)
                 if index == 0 or item["onScreen"] != states[index - 1]["onScreen"]]
    return {"video exists": next(map(after, states), None),
            "video shown": next((after(item) for item in states if item.get("spaces")), None),
            "video on screen": on_screen, "video Spaces": states[-1].get("spaces", []) if states else []}


def order(log: list[dict], left: float) -> dict:
    """What macOS did in one round, in milliseconds after the departure at the time `left`."""
    def after(item: dict) -> int:
        return round((item["time"] - left) * 1000)

    return {**space_times(log, after), **video_times(log, after)}


def off_screen(log: list[dict]) -> list[dict]:
    """The app's windows that exist at the end of the log and are not on the screen."""
    last: dict[int, dict] = {}
    for item in log:
        if item["event"] == "window closed":
            last.pop(item["id"], None)
        elif "onScreen" in item:
            last[item["id"]] = item
    return [item for item in last.values() if not item["onScreen"]]


class RecordedDeparture(Departure):
    """A departure that also records the Spaces and all windows of the app, on the screen or not."""

    def round(self, number: int, leave: Callable) -> None:
        self.log = self.view.path(f"round {number}-macos.jsonl")
        with self.browser.desktop.watch(self.browser.pid, self.log, everywhere=True):
            super().round(number, leave)

    def check_away(self, label: str, since: float, leaving: str = "leaving") -> None:
        super().check_away(label, since, leaving)
        log = read_log(self.log.read_text(encoding="utf-8"))
        times = order(log, time.time() - (time.monotonic() - since))  # The watcher has the time of day.
        found = {**times, "page": self.events(since)}
        self.view.save(f"{label}-order.json", {**found, "off screen": off_screen(log)})
        name = f"{RECORDED} ({label})"
        if times["Space exists"] is None or times["video shown"] is None:
            self.view.not_tested(name, found)
        else:
            self.view.check(name, True, found)


def started(case: Case, start: Callable[[Departure], None] = Departure.start) -> RecordedDeparture:
    departure = RecordedDeparture(case.browser, case.evidence, case.name.removeprefix("departure "), VIDEO, False)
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
