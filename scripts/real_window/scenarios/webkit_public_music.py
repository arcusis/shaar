# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A public set on a music service goes on to its next tracks in a background tab, without an account (#4096).

These tracks are free and not protected: other sets are not offered everywhere without an account. The next protected
title is in webkit_protected_video. The service's own words for people who hear the page tell the track and its time.
The scenario opens a real service, so it runs only when it is named.
"""

from __future__ import annotations

import re
import time

from browser import Browser
from desktop import center, wait_until, walk
from evidence import Evidence
from page_engine import notice, open_ordinary, with_player_site
from scenarios.webkit_public_sites import loaded_page
from steps import Case, run_cases


SITE = "soundcloud.com"
SET = "https://soundcloud.com/nasa/sets/translating-webb-data-into"  # Eight tracks of half a minute to a minute.
REFUSALS = ("Reject All", "Reject all", "Decline")  # The question about cookies covers the page.
PAUSE = ("Pause", "Pause current")  # The set, or the track in the bar below. The set can start by itself.
UNAVAILABLE = "Unavailable"  # The name of the Play button when the service does not offer the set here.
TRACK, TIME = "Current track: ", "Current time: "
AWAY_SECONDS = 150  # Several tracks, and less than the whole set.
LOADED_IN_BACKGROUND = 5  # Seconds. A track that starts only on return has not come this far.


def page_nodes(case: Case) -> list[dict]:
    return list(walk(loaded_page(case) or {}))


def button(case: Case, *names: str) -> dict | None:
    """The first button of the page with one of these names. The sidebar has a Play button too."""
    return next((node for node in page_nodes(case) if node.get("role") == "AXButton" and node.get("frame")
                 and {node.get("label"), node.get("title")} & set(names)), None)


def close_offer(case: Case) -> None:
    """The service offers an account in a panel over the page. The test closes it and never signs in."""
    # The buttons of the panel are larger than the small ones with the same name elsewhere on the page.
    offer = wait_until(lambda: next((node for node in page_nodes(case) if node.get("role") == "AXButton"
                                     and "Close" in (node.get("label"), node.get("title"))
                                     and (node.get("frame") or {}).get("height", 0) >= 30), None), 6, 0.5)
    if offer:
        case.look("offer-of-an-account")
        case.desktop.click(*center(offer["frame"]))
        time.sleep(2)


def seconds(text: str) -> int:
    """'1 minute 5 seconds' as a number."""
    units = {"second": 1, "minute": 60, "hour": 3600}
    return sum(int(number) * units[unit] for number, unit in re.findall(r"(\d+) (second|minute|hour)", text))


def now_playing(case: Case) -> dict | None:
    """The track and its time in seconds, as the page tells them, or None when it tells neither."""
    said = [str(node.get(key) or "") for node in page_nodes(case) for key in ("value", "label", "title")]
    found = {start: next((text.removeprefix(start) for text in said if text.startswith(start)), None)
             for start in (TRACK, TIME)}
    return {"track": found[TRACK], "time": seconds(found[TIME])} if all(found.values()) else None


def runs(case: Case) -> bool:
    first = now_playing(case)
    time.sleep(3)
    second = now_playing(case)
    return bool(first and second) and first != second


def tracks_in_background(case: Case) -> None:
    case.browser.enter_address(SET, "l")
    wait_until(lambda: button(case, "Play", *PAUSE, UNAVAILABLE) or button(case, *REFUSALS), 40, 1)
    case.check("the service opens in the macOS web engine", notice(case))
    if refusal := button(case, *REFUSALS):
        case.desktop.click(*center(refusal["frame"]))
        time.sleep(2)
    close_offer(case)
    wait_until(lambda: button(case, "Play", *PAUSE), 5, 0.5)
    plays_already, play = button(case, *PAUSE), button(case, "Play")
    case.look("set")
    if not (plays_already or play):
        reason = UNAVAILABLE if button(case, UNAVAILABLE) else "no Play button"
        return case.not_tested("the set plays", f"{SET}: {reason}")
    if not plays_already:
        case.desktop.click(*center(play["frame"]))
        close_offer(case)
    playing = wait_until(lambda: runs(case), 30, 1)
    before = now_playing(case)
    case.look("playing")
    if not case.check("the set plays", playing, before):
        return

    open_ordinary(case, "beside-the-music", "plain.html")
    left = time.monotonic()
    while time.monotonic() - left < AWAY_SECONDS:
        time.sleep(AWAY_SECONDS / 4)
        case.look("away")  # The sidebar player shows whether the page still plays.
    case.browser.close_tab()
    after = now_playing(case)
    case.look("back")
    case.check("another track plays after the time in the background", after and after["track"] != before["track"],
               {"before": before, "after": after})
    check = "it did not wait for the return"
    if after and after["time"] < LOADED_IN_BACKGROUND:
        case.not_tested(check, f"the track had only begun: {after}")
    else:
        case.check(check, after, after)
    case.check("the music goes on", runs(case), now_playing(case))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"next tracks in a background tab": with_player_site(tracks_in_background, SITE)})
