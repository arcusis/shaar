# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How often letters get lost that are typed right after Command-T while a page leaves fullscreen. Runs only when named.

The page is in the macOS web engine, which has a window of its own for fullscreen. It leaves that window a moment
before the browser window gets the keyboard. Before #4411 a key of that moment was lost: 36 of 80 addresses did not
open when they were typed fast, and 8 of 40 at the pace of a person. In 0.3.5 the first letters are lost every time.
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from page_engine import open_player, takes_player_sites, with_player_site
from scenarios.early_keys import SETTLE_SECONDS, address_at_once
from steps import Case, run_cases
from tabs import tab_count


ROUNDS, PAGE = 40, "fullscreen"
Pace = Callable[[int], float]  # Milliseconds from key to key in this round.


def fast(_: int) -> float:
    return 10


def like_a_person(number: int) -> float:
    """Another pace in every round, so that a key comes in every moment."""
    return 100 + 50 * (number - 1) / (ROUNDS - 1)


def one_round(case: Case, number: int, milliseconds: float) -> dict:
    """Every round begins with the player in front, also after one that failed."""
    tabs = tab_count(case.browser)
    clicked = case.browser.click_page(PAGE, "toggle")
    if not wait_until(lambda: (case.site.state(PAGE) or {}).get("fullscreen"), 8):
        raise BrowserError(f"The page did not go into fullscreen in round {number}")
    time.sleep(SETTLE_SECONDS)
    opened, keys = address_at_once(case, PAGE, f"round-{number}", clicked, milliseconds)
    if tab_count(case.browser) > tabs:
        case.browser.close_tab()
    return {"round": number, "milliseconds": milliseconds, "opened": opened, "keys of the page": keys}


def rounds(pace: Pace) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        open_player(case, PAGE, "player.html")
        done = []
        try:
            for number in range(1, ROUNDS + 1):
                done.append(one_round(case, number, pace(number)))
        finally:
            case.save("rounds.json", done)
        lost = [item["round"] for item in done if not item["opened"]]
        print(f"MEASURED {len(lost)} of {ROUNDS} addresses lost letters", flush=True)
        case.check(f"an address typed with Command-T opens, {ROUNDS} times", not lost, {"lost in rounds": lost})
        heard = {item["round"]: item["keys of the page"] for item in done if item["keys of the page"]}
        case.check("the page in fullscreen gets no letter of it", not heard, heard)
    return action


def run(browser: Browser, evidence: Evidence) -> None:
    if takes_player_sites(browser, evidence):
        run_cases(browser, evidence, {
            "typing fast while fullscreen ends": with_player_site(rounds(fast)),
            "typing like a person while fullscreen ends": with_player_site(rounds(like_a_person))})
