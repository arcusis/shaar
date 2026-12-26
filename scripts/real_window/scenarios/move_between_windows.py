# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A tab behind the page in front is dragged to a second window. The page in front stays on screen.

Only its colour tells: the element tree can lack the page of a window that is not in use, also when it is drawn. The
engine lets a page run its leave handlers before the tab ends, so both kinds of page are moved. When the page is gone,
the case also measures what brings it back.

A page with unsaved text asks before it leaves its window. The person takes longer to answer than the two seconds that
Shaar waits before it says that the tab could not be moved. After Leave the tab opens in the new window, after Stay it
is where it was, with its text. When no question comes, the case goes on and says whether the tab shows it later and
whether the app still quits: a page that nobody can answer would keep the app open. The same two questions for a page
whose Space is deleted, which needs no question, and for one whose Space gets another profile.
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser, BrowserError
from desktop import center, near_colour, wait_until
from evidence import Evidence
from scenarios.close_window_question import LEAVE, QUESTION, STAY, TEXT, has_text, write
from scenarios.dialogs import PromptCase, texts
from scenarios.profiles import HEADER
from scenarios.session import press, text_of
from scenarios.temporary_pages import LEFT, SETTLE_SECONDS, drag_to_window, is_beside, side_by_side
from steps import Case, run_cases, with_new_profile
from tabs import check_on_screen, row
from two_spaces import FIRST as PROFILE, SECOND as OTHER_PROFILE, with_two_spaces


MOVED, FRONT, OTHER, TARGET = "moved", "front", "other", "target"
PAGE_COLOUR = (224, 96, 16)
LATER_SECONDS = 8
LOOKS = (1, 3, 6)  # Seconds after the drop. The answer comes after the last look.
LETTER = "1"  # Not in the text of the page.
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


def open_target(case: Case) -> int:
    """Opens the window that gets the tab beside the first one, and gives the first one."""
    first = case.browser.window()["id"]
    case.browser.open_window("cmd")
    case.browser.open(f"/titled.html?name={TARGET}", TARGET, "l")
    if not side_by_side(case, first, case.browser.window_id):
        raise BrowserError("The two windows did not go side by side")
    time.sleep(1)
    return first


def move(page: str) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        case.browser.open(f"/titled.html?name={OTHER}", OTHER, "l")
        case.browser.open(f"/{page}?name={MOVED}", MOVED)
        case.browser.open(f"/titled.html?name={FRONT}", FRONT)
        open_target(case)
        if not case.check("control: the page in front is on screen before the move", is_drawn(case, "before")):
            return
        started = time.monotonic()
        drag_to_window(case, MOVED, TARGET)
        dropped = time.monotonic() - SETTLE_SECONDS
        loaded = case.site.wait(MOVED, "load", since=started, timeout=10)
        case.save("time.json", {"seconds from the drop to the page": loaded and round(loaded["received"] - dropped, 2)})
        case.look("moved")
        if not is_beside(case, MOVED, TARGET):
            raise BrowserError("The tab did not move to the other window")
        stays = is_drawn(case, "after")
        case.check("the page in front stays on screen", stays, "" if stays else what_brings_it_back(case))
    return action


def drop_page_that_asks(case: PromptCase, *, behind: bool = False) -> tuple[int, bool]:
    """Gives the window that the tab leaves, and whether the question is on screen after the last look."""
    case.browser.open(f"/titled.html?name={OTHER}", OTHER, "l")
    case.browser.open(f"/leave.html?name={MOVED}&title=Page%20{MOVED}", MOVED)
    write(case, MOVED)
    if behind:
        case.browser.open(f"/titled.html?name={FRONT}", FRONT)
    first = open_target(case)
    drag_to_window(case, MOVED, TARGET)
    dropped = time.monotonic()
    for seconds in LOOKS:
        time.sleep(max(0, dropped + seconds - time.monotonic()))
        case.look(f"after-{seconds}-seconds")
    asks = case.check("the page asks whether to leave", case.wait_sheet(QUESTION, 2),
                      {"notice": bool(case.browser.element(NOTICE))})
    if not asks:
        without_question(case)
    return first, asks


def app_can_quit(case: PromptCase, picture: str = "command-q") -> bool:
    case.browser.bring_to_front()
    case.desktop.key("q", "cmd")
    ended = wait_until(lambda: not case.browser.running() or case.sheet(), 15)
    case.look(picture)
    return case.check("Command-Q quits or asks", ended)


def without_question(case: PromptCase) -> None:
    """Whether the person can still get at the question, and whether the app quits."""
    case.desktop.click(*center(row(case, MOVED)["frame"]))
    later = bool(case.wait_sheet(QUESTION, 3))
    case.look("selected")
    case.save("selected.json", {"question": later})
    app_can_quit(case)
    if case.browser.running():
        case.browser.start_clean()


def late_answer(behind: bool) -> Callable[[PromptCase], None]:
    def action(case: PromptCase) -> None:
        _, asks = drop_page_that_asks(case, behind=behind)
        if not asks:
            return
        answered = case.press(LEAVE)
        loaded = bool(case.site.wait(MOVED, "load", since=answered, timeout=15))
        case.check("after a late answer the tab opens in its new window", loaded and is_beside(case, MOVED, TARGET),
                   {"loaded": loaded})
        case.desktop.click(*center(row(case, MOVED)["frame"]))
        check_on_screen(case, "a click on the tab shows its page", MOVED, [MOVED, TARGET, OTHER, FRONT])
        case.look("after-the-answer")
        case.check("nothing says any more that the tab could not be moved", not case.browser.element(NOTICE))
    return action


def after_a_letter(case: PromptCase, page: str) -> str:
    """What the field of the page holds after one more key."""
    started = time.monotonic()
    case.desktop.type(LETTER)
    found = case.site.wait(page, "draft", since=started, timeout=5)
    return found["data"]["value"] if found else "the page did not notice the key"


def page_stays(case: PromptCase) -> None:
    first, asks = drop_page_that_asks(case)
    if not asks:
        return
    case.press(STAY)
    time.sleep(2)
    case.look("after-the-answer")
    case.check("after Stay the tab is in its old window",
               is_beside(case, MOVED, OTHER) and not is_beside(case, MOVED, TARGET))
    case.browser.window_id = first  # Until now it is the new one, where the page is not.
    case.browser.bring_window_forward(first)
    found = has_text(case, MOVED)
    case.check("after Stay the page has its text", found == TEXT, found)
    typed = after_a_letter(case, MOVED)
    case.check("after Stay the page takes a key", LETTER in typed, typed)
    case.desktop.key("q", "cmd")
    asks_again = case.wait_sheet(QUESTION, 10)
    case.look("command-q")
    if case.check("Command-Q asks again", asks_again, texts(case.sheet() or {})):
        time.sleep(0.6)  # The sheet takes no yes in its first half second.
        case.press(LEAVE)
    case.check("the app quits after Leave", wait_until(lambda: not case.browser.running(), 20))


def deleted_space(case: PromptCase) -> None:
    case.browser.open(f"/leave.html?name={MOVED}&title=Page%20{MOVED}", MOVED, "l")
    write(case, MOVED)
    press(case.browser, HEADER)
    press(case.browser, "Delete Space", "AXMenuItem")
    case.look("confirm")
    press(case.browser, "Delete Space", "AXButton")
    case.check("nobody is asked about the page of a deleted Space", not case.wait_sheet(QUESTION, 4))
    gone = wait_until(lambda: not space_header(case).startswith(PROFILE), 5)
    case.look("deleted")
    case.check("the Space is gone", gone, space_header(case))
    case.check("its page ended", not case.site.state(MOVED, timeout=3))
    app_can_quit(case)
    if case.browser.running():
        case.browser.start_clean()


def space_header(case: Case) -> str:
    return text_of(case.browser.element(HEADER) or {})


def choose_profile(case: PromptCase) -> bool:
    """Gives the Space the other profile, and says whether its page asks."""
    press(case.browser, HEADER)
    press(case.browser, "Set Profile", "AXMenuItem")
    press(case.browser, OTHER_PROFILE, "AXMenuItem", prefix=True)
    asks = case.wait_sheet(QUESTION, 6)
    case.look("profile-chosen")
    return bool(asks)


def other_profile(case: PromptCase) -> None:
    case.browser.open(f"/leave.html?name={MOVED}&title=Page%20{MOVED}", MOVED, "l")
    write(case, MOVED)
    if not case.check("the page asks before its Space gets another profile", choose_profile(case)):
        app_can_quit(case)
        if case.browser.running():
            case.browser.start_clean()
        return
    case.press(STAY)
    time.sleep(2)
    case.look("after-stay")
    case.check("after Stay the Space has its profile", f"Profile: {PROFILE}" in space_header(case), space_header(case))
    found = has_text(case, MOVED)
    case.check("after Stay the page has its text", found == TEXT, found)
    if not case.check("the page asks again", choose_profile(case)):
        return
    answered = case.press(LEAVE)
    loaded = bool(case.site.wait(MOVED, "load", since=answered, timeout=15))
    case.look("after-leave")
    case.check("after Leave the page opens in the other profile",
               loaded and f"Profile: {OTHER_PROFILE}" in space_header(case), [loaded, space_header(case)])


def run(browser: Browser, evidence: Evidence) -> None:
    cases = {"a page with a leave handler moves": move("titled.html"),
             "a page without a leave handler moves": move("quiet.html")}
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases.items()})
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in {
        "a page that asks moves": late_answer(behind=False),
        "a page that asks moves from behind": late_answer(behind=True),
        "a page that asks stays": page_stays}.items()}, PromptCase)
    run_cases(browser, evidence, {
        "the Space of a page that asks is deleted": with_two_spaces(deleted_space),
        "the Space of a page that asks gets another profile": with_two_spaces(other_profile)}, PromptCase)
