# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A permission question from a tab in another Space with another profile (#4281).

The page asks only once it is hidden, so the question comes up while the first Space is in front. It closes itself
some seconds after it is seen again, because the sheet takes every click and key of its window. Chromium blocks a
site after three refusals, so three tabs close with their question before the site asks once more.
"""

from __future__ import annotations

import time

from browser import Browser
from desktop import wait_until
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases, texts
from scenarios.permissions import TITLES, decision
from scenarios.profiles import SECOND_PROFILE, SECOND_SPACE, create_profile, create_space, header, switch_space


QUESTION = TITLES["notifications"]
CLOSED_TABS = 3


def open_asking_page(case: PromptCase, page: str) -> None:
    case.open(f"{case.site.origin}/permissions.html?name={page}", page)


def close_with_question(case: PromptCase, page: str, first_space: str) -> dict:
    """One tab of the second Space that asks while it is behind, is visited, and closes."""
    open_asking_page(case, page)
    case.click_page(page, "away")
    switch_space(case, first_space)
    asked = case.site.wait(page, "asking", timeout=8)
    case.check(f"{page}: the page asks while its Space is behind", asked and asked["state"]["hidden"], asked)
    quiet = case.no_sheet()
    early = case.site.events(page, "outcome")
    case.shoot(f"{page}-behind")
    switch_space(case, SECOND_SPACE)
    sheet = case.wait_sheet(QUESTION)
    case.shoot(f"{page}-in-front")
    shown = bool(sheet) and case.names(sheet, case.site.origin)
    said = sheet and texts(sheet)
    closed = wait_until(lambda: not case.site.state(page, timeout=1.5), 15)
    gone = case.gone()
    case.shoot(f"{page}-closed")
    return {"quiet": quiet, "waits": not early, "shown": shown, "ended": shown and bool(closed) and gone,
            "answer": [item["data"] for item in case.site.events(page, "outcome")], "sheet": said}


def question_of_another_space(case: PromptCase) -> None:
    first_space = header(case.browser).partition(",")[0]
    create_profile(case)
    create_space(case, SECOND_SPACE, SECOND_PROFILE)
    rounds = [close_with_question(case, f"asking-{number}", first_space) for number in range(1, CLOSED_TABS + 1)]
    case.save("rounds.json", rounds)
    for key, name in (("quiet", "no question is on screen while the tab's Space is behind"),
                      ("waits", "the question waits: the page has no answer while its Space is behind"),
                      ("shown", "the question is on screen after going to its tab"),
                      ("ended", "the question ends when its tab closes")):
        case.check(name, all(item[key] for item in rounds), rounds)

    open_asking_page(case, "afterwards")
    state = decision(case, "afterwards", "notifications")
    case.check("closed questions are no refusal: the site may still ask", state == "prompt", state)
    started = case.click_page("afterwards", "notifications")
    sheet = case.wait_sheet(QUESTION)
    case.shoot("afterwards-asked")
    case.check("closed questions are no refusal: the next one is shown", sheet,
               case.site.events("afterwards", "outcome", since=started))
    if sheet:
        time.sleep(0.6)  # The sheet takes no answer in its first half second.
        case.press("Not now")
        case.gone()


def run(browser: Browser, evidence: Evidence) -> None:
    run_prompt_cases(browser, evidence, {"question of another Space": question_of_another_space})
