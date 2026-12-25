# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How often letters get lost that are typed right after Command-T while a page leaves fullscreen. Runs only when named.

The page is in the macOS web engine, which has a window of its own for fullscreen. A letter can be on its way to that
window in the moment in which the address panel opens. In 0.3.6 this happened about once in ten times.
"""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from page_engine import open_player, takes_player_sites, with_player_site
from scenarios.early_keys import SETTLE_SECONDS, address_at_once
from steps import Case, run_cases
from tabs import tab_count


ROUNDS, PAGE = 40, "fullscreen"


def one_round(case: Case, number: int) -> dict:
    """Every round begins with the player in front, also after one that failed."""
    tabs = tab_count(case.browser)
    clicked = case.browser.click_page(PAGE, "toggle")
    if not wait_until(lambda: (case.site.state(PAGE) or {}).get("fullscreen"), 8):
        raise BrowserError(f"The page did not go into fullscreen in round {number}")
    time.sleep(SETTLE_SECONDS)
    opened, keys = address_at_once(case, PAGE, f"round-{number}", clicked)
    if tab_count(case.browser) > tabs:
        case.browser.close_tab()
    return {"round": number, "opened": opened, "keys of the page": keys}


def rounds(case: Case) -> None:
    open_player(case, PAGE, "player.html")
    done = []
    try:
        for number in range(1, ROUNDS + 1):
            done.append(one_round(case, number))
    finally:
        case.save("rounds.json", done)
    lost = [item["round"] for item in done if not item["opened"]]
    print(f"MEASURED {len(lost)} of {ROUNDS} addresses lost letters", flush=True)
    case.check(f"an address typed with Command-T opens, {ROUNDS} times", not lost, {"lost in rounds": lost})
    heard = {item["round"]: item["keys of the page"] for item in done if item["keys of the page"]}
    case.check("the page in fullscreen gets no letter of it", not heard, heard)


def run(browser: Browser, evidence: Evidence) -> None:
    if takes_player_sites(browser, evidence):
        run_cases(browser, evidence, {"typing while fullscreen ends": with_player_site(rounds)})
