# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A window closes while a page in it asks whether to leave.

The window is closed with Shift-Command-W, with its red button, and with Command-W on its last tab. After Stay the
window must still work and the page must have its text. After Leave the window and its pages must be gone. A Mini
window has only the red button. The window leaves the screen as soon as the page in front has ended, and comes back when
one behind asks later. The question may not take the keyboard from another window: Return would answer it with Leave.
A page that hangs must not keep its window open. When no question comes, the case goes
on and says what is left of the window and its pages.
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios import open_from_other_apps
from scenarios.dialogs import QUIET_SECONDS, PromptCase
from scenarios.links_and_mini_windows import open_link
from steps import run_cases, with_new_profile
from tabs import click_tabs, open_page, titles, window_of_tab


QUESTION, STAY, LEAVE = "Leave this page?", "Cancel", "Leave"
TEXT, LATER = "typed text", "later"
SHORTCUT, RED_BUTTON, LAST_TAB = "Shift-Command-W", "red button", "Command-W on the last tab"
MINI_WINDOW = "red button of a Mini window"
HANGS = "hangs"
IN_USE, SECOND = "in-use", "second"
THINKS_MS = 700  # After a second Chromium takes a page for one that hangs.
# The pages in the order in which they open, so the last one is in front, and whether each one holds text.
LAYOUTS = {"one page": {"first": True}, "page behind": {"first": True, "front": False},
           "two pages": {"first": True, "second": True}, "no text": {"first": False},
           "no text, two pages": {"first": False, "front": False}}


def press_red_button(case: PromptCase) -> None:
    window = window_of_tab(case.browser, "Page ")
    button = next((node for node in walk(window) if node.get("subrole") == "AXCloseButton" and "frame" in node), None)
    if not button:
        raise BrowserError("The window has no close button")
    case.desktop.click(*center(button["frame"]))


WAYS: dict[str, Callable[[PromptCase], None]] = {
    SHORTCUT: lambda case: case.desktop.key("w", "cmd+shift"), RED_BUTTON: press_red_button,
    LAST_TAB: lambda case: case.desktop.key("w", "cmd")}


def asking(layout: str) -> list[str]:
    return [name for name, writes in LAYOUTS[layout].items() if writes]


def write(case: PromptCase, page: str) -> None:
    started = case.click_page(page, "draft")
    time.sleep(0.3)
    case.desktop.type(TEXT)
    if not wait_until(lambda: any(item["data"]["value"] == TEXT
                                  for item in case.site.events(page, "draft", since=started)), 5):
        raise BrowserError(f"The page {page} did not receive the typed text")


def open_window(case: PromptCase, layout: str, *, delay_ms: int = 0) -> int:
    """Opens the pages in the only window of a new profile, and drives this window from now on."""
    for number, (page, writes) in enumerate(LAYOUTS[layout].items()):
        address = f"/leave.html?name={page}&title=Page%20{page}&wait={delay_ms}"
        open_page(case, address, page, "t" if number else "l")
        if writes:
            write(case, page)
    case.refuse_system_prompts()
    case.look("before")
    case.browser.window_id = case.browser.window()["id"]
    return case.browser.window_id


def open_mini_window(case: PromptCase, layout: str) -> int:
    """A link from another app opens its page in one, in front of the browser window."""
    [(page, writes)] = LAYOUTS[layout].items()
    case.browser.open("/titled.html?name=main", "main", "l")
    started = open_link(case, page, "leave.html")
    if not case.site.wait(page, "load", since=started, timeout=20) or not wait_until(
            lambda: open_from_other_apps.mini_windows(case), 10):
        raise BrowserError("The link opened no Mini window")
    case.browser.window_id = open_from_other_apps.mini_windows(case)[0]["id"]
    if writes:
        write(case, page)
    case.look("before")
    return case.browser.window_id


def is_open(case: PromptCase, window: int) -> bool:
    return any(item["id"] == window for item in case.browser.windows())


def close(case: PromptCase, way: str, window: int) -> None:
    if not case.browser.bring_window_forward(window):
        raise BrowserError("The window did not come forward, so it was not closed")
    WAYS[way](case)


def answer(case: PromptCase, buttons: list[str], when: str = "") -> bool:
    """Answers one question after the other. False when one does not come."""
    for number, button in enumerate(buttons, 1):
        sheet = case.wait_sheet(QUESTION)
        case.look(f"question-{number}")
        if not case.check(f"question {number}{when} is on screen", sheet, titles(case.browser)):
            return False
        time.sleep(0.6)  # The sheet takes no yes in its first half second.
        case.press(button)
        time.sleep(1)
    return True


def refuse_other_questions(case: PromptCase, most: int) -> int:
    """Stay for one page may end the closing at once, or the other pages may still ask."""
    for number in range(most):
        if not case.wait_sheet(QUESTION, QUIET_SECONDS):
            return number
        case.press(STAY)
        time.sleep(1)
    return most


def has_text(case: PromptCase, page: str, *, behind_a_tab: bool = True) -> str | None:
    """What the field of the page holds, read after real clicks on its tab and into the field."""
    try:
        if behind_a_tab:
            click_tabs(case, page)
        found = case.site.wait(page, "text", since=case.click_page(page, "draft"), timeout=5)
    except BrowserError as error:
        case.look(f"no-{page}")
        return str(error)
    return found and found["data"]["value"]


def check_works(case: PromptCase) -> None:
    """The window still opens a tab and closes it."""
    try:
        open_page(case, f"/titled.html?name={LATER}", LATER)
        opened: object = True
    except BrowserError as error:
        opened = str(error)
    case.look("new-tab")
    if not case.check("a new tab opens in the window", opened is True, opened):
        case.recover()
        return
    case.desktop.key("w", "cmd")
    gone = wait_until(lambda: not any(f"Page {LATER}" in title for title in titles(case.browser)), 6)
    case.look("new-tab-closed")
    case.check("the new tab closes again", gone, titles(case.browser))


def check_pages_end(case: PromptCase, layout: str) -> None:
    """The window can be gone a little before its last page."""
    def alive() -> list[str]:
        return [page for page in LAYOUTS[layout] if case.site.state(page, timeout=2.5)]

    time.sleep(1)
    case.check("no page runs on without its window", wait_until(lambda: not alive(), 10), alive())


def check_closed(case: PromptCase, layout: str, window: int) -> None:
    """An app that ended has no windows either, so it must still run."""
    gone = wait_until(lambda: not is_open(case, window), 10)
    case.look("closed")
    if case.check("the window closes", gone and case.browser.running(),
                  {"window gone": bool(gone), "app runs": bool(case.browser.running())}):
        check_pages_end(case, layout)


def leave_all(case: PromptCase, way: str, layout: str, window: int, when: str = "") -> None:
    close(case, way, window)
    answer(case, [LEAVE] * len(asking(layout)), when)
    if way == LAST_TAB:  # The first Command-W closes only the tab.
        case.check("the tab closes", wait_until(lambda: not titles(case.browser), 8), titles(case.browser))
        if is_open(case, window):
            case.browser.close_window(window)
    check_closed(case, layout, window)


def leave(way: str, layout: str) -> Callable[[PromptCase], None]:
    return lambda case: leave_all(case, way, layout, open_window(case, layout))


def stay(way: str, layout: str, first: tuple[str, ...] = ()) -> Callable[[PromptCase], None]:
    """Answers Stay, after these first answers. Then uses the window, and closes it once more with Leave."""
    def action(case: PromptCase) -> None:
        window, pages = open_window(case, layout), asking(layout)
        close(case, way, window)
        if answer(case, [*first, STAY]):
            case.save("further-questions.json", refuse_other_questions(case, len(pages) - len(first) - 1))
        time.sleep(QUIET_SECONDS)
        case.look("stayed")
        if not case.check("the window stays", is_open(case, window)):
            check_pages_end(case, layout)
            return
        found = {page: has_text(case, page) for page in pages}
        kept = [page for page in pages if found[page] == TEXT]
        # A page whose own answer was Leave may be gone.
        case.check("the page that stays has its text", len(kept) >= len(pages) - len(first), found)
        check_works(case)
        if not first:
            click_tabs(case, list(LAYOUTS[layout])[-1])  # The page in front is the same as at the first try.
            leave_all(case, way, layout, window, " of the second try")
    return action


def comes_back(case: PromptCase) -> None:
    """The page behind asks when the window is gone already. After Stay everything is as before."""
    window = open_window(case, "page behind", delay_ms=THINKS_MS)
    close(case, SHORTCUT, window)
    left = wait_until(lambda: not is_open(case, window), 5, 0.01)
    case.check("the window leaves the screen before the page behind asks", left)
    if answer(case, [STAY]):
        case.check("the window is back", wait_until(lambda: is_open(case, window), 5))
        found = has_text(case, "first")
        case.check("the page that stays has its text", found == TEXT, found)
        check_works(case)


def types_on(case: PromptCase, page: str) -> str | None:
    """Types a letter and Return into whatever has the keyboard, and says what the field of this page got."""
    started = time.monotonic()
    case.desktop.type("x")
    case.desktop.key("return")
    found = case.site.wait(page, "draft", since=started, timeout=5)
    return found and found["data"]["value"]


def asks_beside_a_window_in_use(case: PromptCase) -> None:
    """The user closes a window and types in the other one when a page of the first asks. A question would take
    the keyboard, and Return would answer it with Leave. So it waits until the user goes to its window."""
    open_page(case, f"/leave.html?name={IN_USE}&title=Page%20{IN_USE}", IN_USE, "l")
    write(case, IN_USE)
    case.browser.open_window("cmd")
    window = open_window(case, "page behind", delay_ms=THINKS_MS)
    close(case, SHORTCUT, window)
    left = wait_until(lambda: not is_open(case, window), 5, 0.01)
    case.check("the window leaves the screen before the page behind asks", left)
    if not case.check("the window is back", wait_until(lambda: is_open(case, window), 20), titles(case.browser)):
        return
    time.sleep(1)
    case.look("back")
    typed = types_on(case, IN_USE)
    time.sleep(1)
    case.look("typed")
    case.check("a typed letter goes to the window in use", typed == f"{TEXT}x", typed)
    # The page waits for the answer and says nothing, not even where it is. Its window lies on top.
    if there := [item for item in case.browser.windows() if item["id"] == window]:
        case.desktop.click(*center(there[0]["frame"]))
    sheet = case.wait_sheet(QUESTION)
    case.look("question")
    if case.check("the question comes with the keyboard", sheet, titles(case.browser)):
        time.sleep(0.6)  # As in answer().
        case.press(STAY)


def comes_back_in_order(case: PromptCase) -> None:
    """The window that was closed first ends last. Shift-Command-T brings back the other one."""
    first = open_window(case, "no text, two pages", delay_ms=THINKS_MS)
    case.browser.open_window("cmd")
    open_page(case, f"/titled.html?name={SECOND}", SECOND, "l")
    second = case.browser.window()["id"]
    for window in (first, second):
        close(case, SHORTCUT, window)
        if not wait_until(lambda: not is_open(case, window), 10, 0.01):
            raise BrowserError("A window did not close")
    time.sleep(3)
    case.browser.window_id = None
    case.desktop.key("t", "cmd+shift")
    wait_until(lambda: titles(case.browser), 10)
    case.look("reopened")
    shown = titles(case.browser)
    case.check("the window that was closed last comes back", len(shown) == 1 and f"Page {SECOND}" in shown[0], shown)


def close_without_text(way: str) -> Callable[[PromptCase], None]:
    """The control: a window whose page has no reason to ask closes at once."""
    def action(case: PromptCase) -> None:
        window = open_window(case, "no text")
        close(case, way, window)
        check_closed(case, "no text", window)
    return action


def stays_with_its_text(case: PromptCase, window: int) -> bool:
    time.sleep(QUIET_SECONDS)
    case.look("stayed")
    if not case.check("the window stays", is_open(case, window)):
        check_pages_end(case, "one page")
        return False
    found = has_text(case, "first", behind_a_tab=False)
    return case.check("the page that stays has its text", found == TEXT, found)


def close_mini_window(layout: str, answers: tuple[str, ...]) -> Callable[[PromptCase], None]:
    """Presses the red button once for each answer. Without text no question comes."""
    def action(case: PromptCase) -> None:
        window = open_mini_window(case, layout)
        for button in answers or (None,):
            open_from_other_apps.press_red_button(case, window)
            if button:
                answer(case, [button], f" for {button}")
            if button == STAY and not stays_with_its_text(case, window):
                return
        check_closed(case, layout, window)
    return action


def click_from_corner(case: PromptCase, page: str, name: str, corner: tuple[float, float] | None) -> float:
    """A click on the left end of the element. Developer tools stand over the middle of the window and over the right
    end of the page, but its top left corner stays where it was."""
    state = case.site.state(page)
    if not corner or not state:
        raise BrowserError(f"{page} did not say where it is")
    place = state["boxes"][name]
    started = time.monotonic()
    case.desktop.click(corner[0] + place["x"] + 40, corner[1] + place["y"] + place["height"] / 2)
    return started


def open_developer_tools(case: PromptCase) -> None:
    case.desktop.key("i", "cmd+alt")
    if not wait_until(lambda: case.browser.element("Console"), 15, 0.5):
        raise BrowserError("The developer tools did not open")


def late_question(case: PromptCase) -> None:
    """Keep Chromium's own hang timeout out of the way while the handler works for four seconds."""
    window = open_window(case, "one page", delay_ms=4000)
    open_developer_tools(case)
    started = time.monotonic()
    close(case, RED_BUTTON, window)
    if not case.site.wait("first", "beforeunload", since=started, timeout=6):
        raise BrowserError("The page did not start its beforeunload handler")
    if not answer(case, [STAY], " after four seconds"):
        return
    case.desktop.key("i", "cmd+alt")
    if stays_with_its_text(case, window):
        case.desktop.key("a", "cmd")
        case.desktop.key("backspace")
        check_works(case)


def close_with_a_page_that_hangs(developer_tools: bool) -> Callable[[PromptCase], None]:
    """The page cannot answer. Chromium waits for it without end when the developer tools are open."""
    def action(case: PromptCase) -> None:
        open_page(case, f"/hang.html?name={HANGS}", HANGS, "l")
        window = case.browser.window()
        corner = case.browser.origin(HANGS, center(window["frame"]))
        if developer_tools:
            open_developer_tools(case)
        if not case.site.wait(HANGS, "hanging", since=click_from_corner(case, HANGS, "hang", corner), timeout=5):
            raise BrowserError("The page did not get the click")
        time.sleep(1)
        if case.site.state(HANGS, timeout=3):
            raise BrowserError("The page does not hang")
        case.look("before")
        close(case, RED_BUTTON, window["id"])
        # Chromium may leave the page waiting even without an open developer tools window.
        if case.wait_sheet("This page may have unsaved changes.", 12):
            case.look("unresponsive")
            case.press("Close window")
        gone = wait_until(lambda: not is_open(case, window["id"]), 20)
        case.look("closed")
        case.check("the window closes", gone and case.browser.running())
    return action


def cases() -> dict[str, Callable[[PromptCase], None]]:
    found = {}
    for way in (SHORTCUT, RED_BUTTON):
        found[f"{way}, no text"] = close_without_text(way)
        for layout in ("one page", "page behind", "two pages"):
            found[f"{way}, {layout}, Stay"] = stay(way, layout)
            found[f"{way}, {layout}, Leave"] = leave(way, layout)
        found[f"{way}, two pages, Leave and then Stay"] = stay(way, "two pages", (LEAVE,))
    found["a page behind asks after its window is gone"] = comes_back
    found["a page behind asks beside a window in use"] = asks_beside_a_window_in_use
    found["two windows closed one after the other"] = comes_back_in_order
    found[f"{MINI_WINDOW}, no text"] = close_mini_window("no text", ())
    found[f"{MINI_WINDOW}, Stay and then Leave"] = close_mini_window("one page", (STAY, LEAVE))
    found["red button, a page that hangs"] = close_with_a_page_that_hangs(False)
    found["red button, a page that hangs with developer tools"] = close_with_a_page_that_hangs(True)
    found["red button, late question"] = late_question
    # Last, because the app has to quit after the scenario and no page may ask then.
    return found | {f"{LAST_TAB}, Stay": stay(LAST_TAB, "one page"),
                    f"{LAST_TAB}, Leave": leave(LAST_TAB, "one page")}


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases().items()}, PromptCase)
