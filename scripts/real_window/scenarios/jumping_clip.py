# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Leaving a video that has no picture data for the whole departure (#4135).

`loop_restart` leaves while a clip starts again. The clip has no data then for a few milliseconds only, so most
rounds miss that gap, and a round in which the video opens cannot show whether the browser asked inside it. Here
the gap is as long as the departure. When the clip starts again, the page lets it jump every 4 ms for two seconds,
and a jump takes longer than that. This runs before the user leaves, and until long after the browser has asked.

What the page's records show for "asked inside the gap":

- "jumping starts" comes before the departure, and "jumping ends" says when the clip had data in between. When it
  had none from the departure until the video opened, the browser asked inside the gap, whenever that was.
- If no video opens and "user activation" is reported, the browser asked in that moment and was refused.
- If no video opens and there is no "user activation", nobody asked. The app reads the state of the page now and
  then, and a reading inside the gap can say that there is no video. That is the second way in #4135.

A round with data in more than 5% of that time counts as not tested.

The jumps themselves cannot be the reason for either result:

- Not for a video that opens: while the user stays, the clip jumps in the same way and nothing opens.
- Not for a video that stays closed: a video without data can open. In the middle of the same jumps the page asks
  for its floating video itself, with a real key press, and it must open in every build.
- Without jumps, on the same page and with the same clip and way out, the video must open in every build.
"""

from __future__ import annotations

from functools import partial
import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from scenarios.fullscreen import FullscreenCase, Player
from scenarios.loop_restart import PATIENCE, SHORT_CLIP, TimedDeparture, another_app, first_time, timed_rounds
from steps import Case, run_cases, with_new_profile


ROUNDS, QUIET_ROUNDS = 4, 2
JUMPING_CLIP = Player("jumping-clip", options="keeps-jumping")
HAVE_CURRENT_DATA = 2  # The readyState of a video that has a picture to show.
MOST_WITH_DATA = 0.05  # The part of the time in which a clip that keeps jumping may have data.
SECONDS_LEFT = 8  # Of the ten seconds of the clip, when the user leaves and nothing jumps.
NO_DATA = "the clip has no data from leaving until the video floats"
QUIET = "the clip does not jump in the first two seconds after leaving"
STARTS, ENDS, FLOATS = "jumping starts", "jumping ends", "enterpictureinpicture"
OPENING_SECONDS = 5  # In which a video has to open that the page asked for.


def gap(reports: list[dict]) -> dict:
    """What the page reported about the time from the departure to the floating video, in ms after the departure."""
    start = next((item["ms"] for item in reversed(reports) if item["event"] == STARTS and item["ms"] <= 0), None)
    end = next((item["data"] for item in reports if item["event"] == ENDS and item["ms"] > 0), None)
    floats, active = first_time(reports, FLOATS), first_time(reports, "user activation")
    found = {"video floats": floats, "page became active": active, "request": request(floats, active)}
    if start is None or end is None:
        return {**found, "jumps from": start, "jumps until": None, "ms with data": None}
    until = start + end["ms"]
    last = until if floats is None else min(until, floats)
    with_data = sum(max(0, min(start + to, last) - max(start + since, 0)) for since, to in end["withData"])
    return {**found, "jumps from": start, "jumps until": until, "ms with data": with_data}


def request(floats: int | None, active: int | None) -> str:
    if floats is not None:
        return "accepted"
    return "none seen" if active is None else "refused"


def without_data(found: dict) -> bool:
    """Whether the clip had no data at any time when the browser can have asked."""
    if found["jumps until"] is None:
        return False
    last = found["jumps until"] if found["video floats"] is None else found["video floats"]
    return last <= found["jumps until"] and found["ms with data"] <= last * MOST_WITH_DATA


class JumpingDeparture(TimedDeparture):
    """Leaves as soon as the page says that the clip jumps."""

    def wait_for_the_moment(self, number: int) -> None:
        """Skips jumps that start while the last click still counts: the page must be able to show the browser's."""
        deadline = time.monotonic() + PATIENCE
        while time.monotonic() < deadline:
            report = self.browser.site.wait(self.player.page, STARTS, since=time.monotonic(), timeout=PATIENCE / 2)
            if report and not report["state"]["userActive"]:
                return
        raise BrowserError("The clip did not start to jump")

    def check_moment(self, label: str, reports: list[dict]) -> None:
        found = gap(reports)
        self.left_in_time(f"{NO_DATA} ({label})", without_data(found), found)


class QuietDeparture(TimedDeparture):
    """The same departure long before the clip starts again."""

    def wait_for_the_moment(self, number: int) -> None:
        self.wait_until_before_the_end(SECONDS_LEFT)

    def check_moment(self, label: str, reports: list[dict]) -> None:
        jumps, floats = first_time(reports, "seeking"), first_time(reports, FLOATS)
        self.left_in_time(f"{QUIET} ({label})", jumps is None or jumps > 2000,
                          {"clip jumps": jumps, "video floats": floats})


def jumps_while_the_user_stays(case: Case) -> None:
    """The server still has the reports of the earlier departures from a page with the same name."""
    browser, page, began = case.browser, JUMPING_CLIP.page, time.monotonic()
    view = FullscreenCase(browser, case.evidence, JUMPING_CLIP, case.name)
    browser.open(JUMPING_CLIP.path(browser), page)
    view.start_video()
    if not browser.site.wait(page, ENDS, since=began, timeout=PATIENCE):
        raise BrowserError("The clip did not start to jump")
    reports, windows = browser.site.events(page, since=began), browser.floating_windows()
    case.check("nothing floats when the clip only jumps",
               not windows and not any(item["event"] == FLOATS for item in reports),
               {"ms after the start of the case": [f"{round((item['received'] - began) * 1000)} {item['event']}"
                                                   for item in reports if item["event"] in (STARTS, ENDS, FLOATS)],
                "windows": windows})
    pressed = time.monotonic()
    case.desktop.key("p")
    opened = browser.site.wait(page, FLOATS, since=pressed, timeout=OPENING_SECONDS)
    asked = browser.site.events(page, "asks for its floating video", since=pressed)
    case.check("the page itself can open the video while it has no data",
               opened and asked and asked[0]["state"]["video"]["readyState"] < HAVE_CURRENT_DATA,
               {"asked": [item["state"]["video"] for item in asked],
                "refused": [item["data"] for item in browser.site.events(page, "floating video refused", since=pressed)]})
    if opened:
        case.look("floating")
        case.desktop.key("p")
        case.check("the page can close it again", wait_until(lambda: not browser.floating_windows(), 5),
                   browser.floating_windows())


def run(browser: Browser, evidence: Evidence) -> None:
    cases = {
        "departure another app, while the clip jumps":
            partial(timed_rounds, JumpingDeparture, JUMPING_CLIP, ROUNDS, another_app),
        "departure another app, while nothing jumps":
            partial(timed_rounds, QuietDeparture, SHORT_CLIP, QUIET_ROUNDS, another_app),
        "the clip jumps and the user stays": jumps_while_the_user_stays,
    }
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases.items()})
