# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A tab behind the page in front is dragged to a second window. The page in front stays on screen.

Only its colour tells: the element tree can lack the page of a window that is not in use, also when it is drawn. The
engine lets a page run its leave handlers before the tab ends, so both kinds of page are moved. When the page is gone,
the case also measures what brings it back.

A page with unsaved text asks before it leaves its window. The person takes longer to answer than the two seconds that
Shaar waits before it says that the tab could not be moved.
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser, BrowserError
from desktop import center, near_colour, wait_until
from evidence import Evidence
from scenarios.close_window_question import LEAVE, QUESTION, write
from scenarios.dialogs import PromptCase
from scenarios.temporary_pages import LEFT, drag_to_window, is_beside, side_by_side
from steps import Case, run_cases, with_new_profile
from tabs import check_on_screen, row


MOVED, FRONT, OTHER, TARGET = "moved", "front", "other", "target"
PAGE_COLOUR = (224, 96, 16)
LATER_SECONDS = 8
ANSWER_SECONDS = 5  # After the drop.
NOTICE = "This tab could not be moved to this window."


def is_drawn(case: Case, name: str) -> bool:
    """Whether the left window shows a page. Every page here has the same colour."""
    place = LEFT["x"] + LEFT["width"] - 60, center(LEFT)[1]
    return near_colour(case.desktop.pixels(case.shoot(name), [place])[0], PAGE_COLOUR, 30)


def drawn_after_click(case: Case, tab: str) -> bool:
    case.desktop.click(*center(row(case, tab)["frame"]))
    return bool(wait_until(lambda: is_drawn(case, f"clicked-{tab}"), 4, 1))


def what_brings_it_back(case: Case) -> dict[str, bool]:
    """Stops at the first thing that helps."""
    helped = {}
    for name, action in {
            f"{LATER_SECONDS} seconds": lambda: time.sleep(LATER_SECONDS) or is_drawn(case, "later"),
            "a click on its tab": lambda: drawn_after_click(case, FRONT),
            "another tab and back": lambda: drawn_after_click(case, OTHER) and drawn_after_click(case, FRONT)}.items():
        helped[name] = action()
        if helped[name]:
            break
    return helped


def move(page: str) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        case.browser.open(f"/titled.html?name={OTHER}", OTHER, "l")
        case.browser.open(f"/{page}?name={MOVED}", MOVED)
        case.browser.open(f"/titled.html?name={FRONT}", FRONT)
        first = case.browser.window()["id"]
        case.browser.open_window("cmd")
        case.browser.open(f"/titled.html?name={TARGET}", TARGET, "l")
        if not side_by_side(case, first, case.browser.window_id):
            raise BrowserError("The two windows did not go side by side")
        time.sleep(1)
        if not case.check("control: the page in front is on screen before the move", is_drawn(case, "before")):
            return
        drag_to_window(case, MOVED, TARGET)
        case.look("moved")
        if not is_beside(case, MOVED, TARGET):
            raise BrowserError("The tab did not move to the other window")
        stays = is_drawn(case, "after")
        case.check("the page in front stays on screen", stays, "" if stays else what_brings_it_back(case))
    return action


def late_answer(case: PromptCase) -> None:
    case.browser.open(f"/titled.html?name={OTHER}", OTHER, "l")
    case.browser.open(f"/leave.html?name={MOVED}&title=Page%20{MOVED}", MOVED)
    write(case, MOVED)
    first = case.browser.window()["id"]
    case.browser.open_window("cmd")
    case.browser.open(f"/titled.html?name={TARGET}", TARGET, "l")
    if not side_by_side(case, first, case.browser.window_id):
        raise BrowserError("The two windows did not go side by side")
    time.sleep(1)
    drag_to_window(case, MOVED, TARGET)
    dropped = time.monotonic()
    asked = case.wait_sheet(QUESTION, ANSWER_SECONDS)
    if not case.check("control: the page asks whether to leave", asked):
        return
    time.sleep(max(0, dropped + ANSWER_SECONDS - time.monotonic()))
    case.look("before-the-answer")
    case.save("before-the-answer.json", {"notice": bool(case.browser.element(NOTICE)),
                                         "seconds": round(time.monotonic() - dropped, 1)})
    answered = case.press(LEAVE)
    loaded = bool(case.site.wait(MOVED, "load", since=answered, timeout=15))
    case.check("after a late answer the tab opens in its new window", loaded and is_beside(case, MOVED, TARGET),
               {"loaded": loaded})
    case.desktop.click(*center(row(case, MOVED)["frame"]))
    check_on_screen(case, "a click on the tab shows its page", MOVED, [MOVED, TARGET, OTHER])
    case.look("after-the-answer")
    case.check("nothing says any more that the tab could not be moved", not case.browser.element(NOTICE))


def run(browser: Browser, evidence: Evidence) -> None:
    cases = {"a page with a leave handler moves": move("titled.html"),
             "a page without a leave handler moves": move("quiet.html")}
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases.items()})
    run_cases(browser, evidence, {"a page that asks moves": with_new_profile(late_answer)}, PromptCase)
