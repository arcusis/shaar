# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Whether a page is laid out for the pane that shows it.

A page can keep the size of the whole window after a change of the pane. It still looks right then, but a click goes to
something else. So the size that the page reports is compared with the size of its pane on the screen.
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.command_panel_clicks import PANES, PRESS_PAGE, open_split_view
from steps import Case, run_cases, with_new_profile


CHANGES, MOVES, CLOSINGS = 40, 10, 5
DIVIDER_STEP = 60
FOCUS_SECONDS = 5


def panes_on_screen(tree: dict) -> dict[str, dict]:
    """The area of the window that shows each test page. It does not depend on what the page says."""
    areas = {}
    for node in walk(tree):
        for child in node.get("children", []):
            page = child.get("title", "").removeprefix("Page ")
            if child.get("role") == "AXWebArea" and page in PANES:
                areas[page] = node["frame"]
    return areas


def show(case: Case, pages: tuple[str, ...] = PANES) -> dict[str, dict]:
    panes = panes_on_screen(case.desktop.tree(case.browser.pid))
    if set(panes) != set(pages):
        raise BrowserError(f"The window shows {sorted(panes)} instead of {sorted(pages)}")
    return panes


def sizes(case: Case, pages: tuple[str, ...] = PANES) -> dict[str, dict]:
    """What each page reports now, next to its pane."""
    panes, result = show(case, pages), {}
    for page, frame in panes.items():
        state = case.site.state(page)
        if not state:
            raise BrowserError(f"{page} does not answer")
        result[page] = {"page": [state["innerWidth"], state["innerHeight"]],
                        "pane": [round(frame["width"]), round(frame["height"])]}
    return result


def fits(size: dict) -> bool:
    return all(abs(inside - outside) <= 1 for inside, outside in zip(size["page"], size["pane"], strict=True))


def size_rounds(case: Case, what: str, count: int, change: Callable[[int], tuple[str, ...] | None]) -> None:
    """Changes something and compares the sizes a second later, also after a round that failed.

    `change` returns the pages that are in view afterwards, or None for both.
    """
    rounds = []
    try:
        for number in range(1, count + 1):
            pages = change(number) or PANES
            time.sleep(1)
            seen = sizes(case, pages)
            rounds.append({"round": number, "right": all(map(fits, seen.values())), **seen})
            if not rounds[-1]["right"]:
                case.look(f"wrong-size-{number}")
    finally:
        case.save(f"{what}.json", rounds)
    wrong = [item for item in rounds if not item["right"]]
    case.check(f"every page is as large as its pane {what}, {count} times", not wrong, wrong)


def focused_page(case: Case) -> str | None:
    return next((page for page in PANES if case.site.state(page)["focused"]), None)


def in_use(case: Case) -> str:
    """The page that has the keyboard. The log says so when it has to be waited for."""
    started = time.monotonic()
    if page := focused_page(case):
        return page
    page = wait_until(lambda: focused_page(case), FOCUS_SECONDS)
    print(f"MEASURED {case.name}: no page had the keyboard, and {time.monotonic() - started:.1f} seconds later "
          f"{page or 'none'} had it", flush=True)
    if not page:
        case.look("no-page-has-the-keyboard")
        raise BrowserError(f"No page has the keyboard {FOCUS_SECONDS} seconds after the last step")
    return page


def changes_pane(case: Case) -> None:
    """The last page that was opened is in use, so every step goes to the other pane."""
    open_split_view(case, PRESS_PAGE)
    places = {page: center(frame) for page, frame in show(case).items()}

    def click(number: int) -> None:
        case.desktop.click(*places[PANES[(number + 1) % 2]])

    size_rounds(case, "after a click in the other pane", CHANGES, click)
    used = []

    def control_tab(_: int) -> None:
        used.append(in_use(case))
        case.desktop.key("tab", "ctrl")

    size_rounds(case, "after Control-Tab", CHANGES, control_tab)
    used.append(in_use(case))
    case.check("control: Control-Tab went to the other pane every time",
               all(before != after for before, after in zip(used, used[1:])), used)


def moves_divider(case: Case) -> None:
    open_split_view(case, PRESS_PAGE)
    widths = []

    def move(number: int) -> None:
        left, right = sorted(show(case).values(), key=lambda frame: frame["x"])
        widths.append(left["width"])
        x, y = (left["x"] + left["width"] + right["x"]) / 2, center(left)[1]
        case.desktop.drag((x, y), (x + (DIVIDER_STEP if number % 2 else -DIVIDER_STEP), y))

    def move_and_click(number: int) -> None:
        move(number)
        time.sleep(0.5)
        case.desktop.click(*center(show(case)[PANES[number % 2]]))

    size_rounds(case, "after the divider moved", MOVES, move)
    size_rounds(case, "after the divider moved and a click in a pane", MOVES, move_and_click)
    case.check("control: the divider moved every time",
               all(abs(before - after) > 1 for before, after in zip(widths, widths[1:])), widths)


def closes_split(case: Case) -> None:
    open_split_view(case, PRESS_PAGE)

    def close_one_pane(number: int) -> tuple[str, ...]:
        closed, kept = PANES[number % 2], PANES[(number + 1) % 2]
        if number > 1:
            open_split_view(case, PRESS_PAGE, missing=(kept,))  # The round before closed it.
        case.desktop.click(*center(show(case)[closed]))
        time.sleep(1)
        case.browser.close_tab()
        return (kept,)

    size_rounds(case, "after its Split View closed", CLOSINGS, close_one_pane)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "change the pane": with_new_profile(changes_pane),
        "move the divider": with_new_profile(moves_divider),
        "close Split View": with_new_profile(closes_split)})
