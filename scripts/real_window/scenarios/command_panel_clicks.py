# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The click that closes the command panel also reaches what is under it (#4097).

0.3.4 uses up the first click: the panel closes and the button, link, page menu, selection and other
pane do nothing. A click inside the panel and a click behind a sheet behave the same in 0.3.4.
The first click in the other pane presses nothing in 0.3.4 without the panel either (#4114).
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.finder_drops import pane_address
from steps import Case, app_nodes, run_cases, with_new_profile


PAGE = "controls"
ROUNDS = 50
PANES = ("pane-one", "pane-two")
PANE_ROUNDS = 6  # Even, so that the last pane is clicked last.
POPUP_MENU_LAYER = 101


def open_page(case: Case, name: str = PAGE, shortcut: str = "l") -> None:
    case.browser.open(f"/controls.html?name={name}", name, shortcut)


def panel_is_open(case: Case) -> bool:
    return bool(case.browser.element("command-search"))


def open_panel(case: Case, shortcut: str = "l") -> None:
    case.desktop.key(shortcut, "cmd")
    if not wait_until(lambda: panel_is_open(case), 6):
        raise BrowserError("The command panel did not open")
    time.sleep(0.4)  # The panel grows for a moment.


def close_panel(case: Case) -> None:
    if panel_is_open(case):
        case.desktop.key("escape")
        wait_until(lambda: not panel_is_open(case), 4)


def click_with_panel(case: Case, place: tuple[float, float], event: str, shortcut: str) -> bool:
    """One click with the panel open. True when the page got it once and the panel closed."""
    open_panel(case, shortcut)
    clicked = time.monotonic()
    case.desktop.click(*place)
    case.site.wait(PAGE, event, since=clicked, timeout=2)
    closed = bool(wait_until(lambda: not panel_is_open(case), 3))
    return closed and len(case.site.events(PAGE, event, since=clicked)) == 1


def one_click(case: Case) -> None:
    open_page(case)
    button, link = (center(case.browser.box(PAGE, name)) for name in ("press", "link"))
    failed = []
    for number in range(1, ROUNDS + 1):
        shortcut = "l" if number % 2 else "t"
        if not click_with_panel(case, button, "pressed", shortcut):
            failed.append(number)
            case.shoot(f"round-{number}")
            close_panel(case)
    case.check(f"one click closes the panel and presses the button, {ROUNDS} times", not failed,
               {"failed rounds": failed})
    case.check("one click closes the panel and follows the link", click_with_panel(case, link, "followed", "l"))
    case.look("after-the-link")
    close_panel(case)


def inside_panel(case: Case) -> None:
    open_page(case)
    open_panel(case)
    case.desktop.click(*center(case.browser.element("command-search")["frame"]))
    time.sleep(1)
    case.check("a click inside the panel leaves it open", panel_is_open(case))
    close_panel(case)


def other_input(case: Case) -> None:
    open_page(case)
    sentence = case.browser.box(PAGE, "sentence")
    middle = sentence["y"] + sentence["height"] / 2

    open_panel(case)
    started = time.monotonic()
    case.desktop.scroll(sentence["x"] + 20, middle, -400)
    scrolled = wait_until(lambda: case.site.events(PAGE, "scroll", since=started), 4)
    case.check("scrolling moves the page and leaves the panel open", bool(scrolled) and panel_is_open(case),
               {"scrolled": bool(scrolled), "panel open": panel_is_open(case)})
    close_panel(case)

    open_panel(case)
    started = time.monotonic()
    case.desktop.drag((sentence["x"] + 2, middle), (sentence["x"] + sentence["width"] - 2, middle))
    selections = [item["data"]["text"] for item in case.site.events(PAGE, "selection", since=started)]
    case.check("dragging selects the text", bool(selections) and "heron waits" in selections[-1], selections[-1:])
    close_panel(case)

    open_panel(case)
    started = time.monotonic()
    case.desktop.right_click(*center(sentence))
    menu = wait_until(lambda: [item for item in case.desktop.windows(case.browser.pid)
                               if item["layer"] == POPUP_MENU_LAYER], 4)
    case.shoot("page-menu")
    asked = bool(case.site.events(PAGE, "contextmenu", since=started))
    case.check("a right-click shows the page's menu", bool(menu) and asked, {"menu": bool(menu), "page asked": asked})
    case.desktop.key("escape")
    time.sleep(0.5)
    close_panel(case)


def address_in_panel(case: Case) -> str:
    open_panel(case)
    text = (case.browser.element("command-search") or {}).get("value", "")
    close_panel(case)
    return text


def open_split_view(case: Case) -> None:
    for page in PANES:
        open_page(case, page, "t")

    def both_shown() -> bool:
        return all(pane_address(case, page) for page in PANES)

    case.desktop.key("=", "ctrl+shift")
    if not case.check("Control-Shift-= opens Split View", bool(wait_until(both_shown, 8))):
        case.look("no-split-view")
        case.desktop.key("=", "ctrl+shift")
        if not wait_until(both_shown, 8):
            raise BrowserError("Split View does not show both pages")
    time.sleep(1)


def button_in_pane(case: Case, page: str) -> tuple[float, float]:
    x, y = center(pane_address(case, page)["frame"])
    origin, state = case.browser.origin(page, (x, y + 150)), case.site.state(page)
    if not origin or not state:
        raise BrowserError(f"{page} does not answer")
    local = center(state["boxes"]["press"])
    return origin[0] + local[0], origin[1] + local[1]


def click_in_pane(case: Case, page: str, place: tuple[float, float]) -> dict[str, list]:
    """One click, and what the page noticed of each part of it: the element that was hit."""
    clicked = time.monotonic()
    case.desktop.click(*place)
    case.site.wait(page, "pressed", since=clicked, timeout=2)
    time.sleep(0.6)
    return {event: [item["data"].get("target") for item in case.site.events(page, event, since=clicked)]
            for event in ("mousedown", "mouseup", "click", "pressed")}


def click_other_panes(case: Case, when: str, before: Callable[[], None]) -> None:
    """Goes from pane to pane, with two clicks in each. The last pane is in use at the start and at the end."""
    places = {page: button_in_pane(case, page) for page in PANES}
    first, second = [], []
    for number in range(PANE_ROUNDS):
        page = PANES[number % len(PANES)]
        before()
        first.append(click_in_pane(case, page, places[page]))
        if not number:
            case.look(f"other-pane-{when}")
        close_panel(case)
        second.append(click_in_pane(case, page, places[page]))
    def always(clicks: list[dict[str, list]]) -> bool:
        return all(len(item["pressed"]) == 1 for item in clicks)

    name = "one click works on a button in the other pane"
    case.check(f"{when}, {name}, {PANE_ROUNDS} times", always(first), first)
    case.check(f"{when}, the next click works too, {PANE_ROUNDS} times", always(second), second)
    address = address_in_panel(case)
    case.check(f"{when}, the clicked pane is selected", PANES[-1] in address, address)


def split_view(case: Case) -> None:
    """Without the panel first. Only the difference between the two says something about the panel."""
    open_split_view(case)
    last = button_in_pane(case, PANES[-1])
    for _ in range(2):
        click_in_pane(case, PANES[-1], last)
    click_other_panes(case, "without the panel", lambda: None)
    click_other_panes(case, "with the panel open", lambda: open_panel(case))


def console_prompt(case: Case) -> dict | None:
    return next((node for node in app_nodes(case) if "Console prompt" in (node.get("label"), node.get("title"))
                 and node.get("frame", {}).get("width", 0) > 0), None)


def developer_tools(case: Case) -> None:
    name = "after one click on the docked console, typing goes there"
    open_page(case)
    case.desktop.key("i", "cmd+alt")
    try:
        tab = wait_until(lambda: case.browser.element("Console"), 15, 0.5)
        if tab:
            case.desktop.click(*center(tab["frame"]))
        prompt = wait_until(lambda: console_prompt(case), 10, 0.5)
        case.look("developer-tools")
        if not prompt:
            case.not_tested(name, "the console of the docked developer tools was not found")
            return
        open_panel(case)
        started = time.monotonic()
        case.desktop.click(*center(prompt["frame"]))
        time.sleep(0.8)
        case.desktop.type("report('from the console')")
        case.desktop.key("return")
        case.check(name, bool(case.site.wait(PAGE, "from the console", since=started, timeout=5)))
        case.look("typed")
        close_panel(case)
    finally:
        case.desktop.key("i", "cmd+alt")
        time.sleep(1)


def behind_a_sheet(case: Case) -> None:
    open_page(case)
    button = center(case.browser.box(PAGE, "press"))
    case.desktop.key("s", "cmd+shift")
    if not wait_until(lambda: case.browser.element("Space name"), 8):
        raise BrowserError("The sheet for a new Space did not open")
    time.sleep(0.5)
    started = time.monotonic()
    case.desktop.click(*button)
    time.sleep(1.5)
    pressed = case.site.events(PAGE, "pressed", since=started)
    case.check("a click behind an open sheet does nothing", not pressed and bool(case.browser.element("Space name")))
    case.desktop.key("escape")
    wait_until(lambda: not case.browser.element("Space name"), 5)
    case.desktop.click(*button)
    case.check("control: the same click works without the sheet",
               bool(case.site.wait(PAGE, "pressed", since=started, timeout=3)))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "one click with the panel open": one_click,
        "click inside the panel": inside_panel,
        "scroll, drag and right-click with the panel open": other_input,
        "click behind a sheet": behind_a_sheet,
        "docked developer tools with the panel open": developer_tools,
        "other pane with the panel open": with_new_profile(split_view)})
