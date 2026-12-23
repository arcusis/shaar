# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How often a drag inside a page does not start, and what macOS and the page noticed then. Runs only when it is named.

The same drag is made in the Split View pane that is in use, in the other pane, and in a page without Split View. If it
gets lost without Split View too, the panes are not the cause.
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser
from desktop import center
from evidence import Evidence
from scenarios.command_panel_clicks import (PANES, PRESS_PAGE, all_worked, box_in_pane, drag_card, drag_ends, open_page,
                                            open_split_view)
from steps import Case, run_cases, with_new_profile


ROUNDS = 40


def drag_rounds(case: Case, where: str, prepare: Callable[[int], tuple[str, list[tuple[float, float]]]]) -> None:
    """Every round goes on after one that failed. The file keeps what macOS said about each."""
    rounds = []
    try:
        for number in range(1, ROUNDS + 1):
            page, ends = prepare(number)
            seen, mac = drag_card(case, page, ends)
            rounds.append({"round": number, "page": page, "seen": seen, "macOS": mac})
    finally:
        case.save("rounds.json", rounds)
    case.check(f"a drag starts {where}, {ROUNDS} times", all_worked([item["seen"] for item in rounds]),
               {"lost in rounds": [item["round"] for item in rounds if not all_worked([item["seen"]])]})


def in_panes(where: str, click_other: bool) -> Callable[[Case], None]:
    """Clicks on one of the panes, and then drags in the same or in the other one."""
    def action(case: Case) -> None:
        open_split_view(case, PRESS_PAGE)

        def prepare(number: int) -> tuple[str, list[tuple[float, float]]]:
            page, other = PANES[number % 2], PANES[(number + 1) % 2]
            case.desktop.click(*center(box_in_pane(case, other if click_other else page, "heading")))
            time.sleep(1)
            return page, drag_ends(case, page)

        drag_rounds(case, where, prepare)
    return action


def in_one_page(case: Case) -> None:
    page = PANES[0]
    open_page(case, page, file=PRESS_PAGE)
    ends = [center(case.browser.box(page, name)) for name in ("card", "basket")]
    drag_rounds(case, "without Split View", lambda _: (page, ends))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "one page": with_new_profile(in_one_page),
        "pane in use": with_new_profile(in_panes("in the pane in use", click_other=False)),
        "other pane": with_new_profile(in_panes("in the other pane", click_other=True))})
