# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Tabs dropped in every way a long sidebar knows, also when the Space changes while the tab is held.

Only the Space in front and its neighbours have a list, so the row that a tab was taken from can be gone before
the drop. `sidebar_order` has the plain reordering in short lists.
"""

from __future__ import annotations

from collections.abc import Callable
import re
import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.long_sidebar import look_at, name_of, start_with, switch_to
from steps import Case, run_cases
from tabs import CLOSE_BUTTON


HOME, FAR = "Personal", "Garden"
COUNT, SELECTED = 30, 10
PINNED, FIRST_TODAY = 2, 9  # Tabs 1 to 8 are pinned, and 5 to 8 of them stand in a folder.
# Points below the upper edge of a row: a line above it, both tabs together, and a line below it.
ABOVE, MIDDLE = 4, 17


def page(number: int) -> str:
    return f"Page {name_of(number)}"


def order(case: Case) -> list[str]:
    """The tabs in view, from top to bottom. A label can say more than the name of the page."""
    return [match[0] for label in look_at(case).visible() if (match := re.search(r"Page [a-z]+-\d+", label))]


def place(case: Case, number: int) -> tuple[float, float]:
    row = look_at(case).row(number)
    if not row:
        raise BrowserError(f"The sidebar does not show {page(number)}")
    return center(row)


def push(case: Case) -> float:
    """How far the list moves down while a tab is held. The tab is let go where it was, which changes nothing."""
    names, before, held = order(case), look_at(case), []
    start = place(case, FIRST_TODAY)
    case.desktop.drag(start, start, lambda: held.append(look_at(case)))
    time.sleep(1)
    case.check("control: a tab let go in its place stays there", order(case) == names)
    if not held[0].row(FIRST_TODAY):
        raise BrowserError("The tab list cannot be read while a tab is held")
    return held[0].row(FIRST_TODAY)["y"] - before.row(FIRST_TODAY)["y"]


def drop(case: Case, name: str, number: int, target: tuple[float, float],
         during: Callable[[], None] = lambda: None) -> None:
    start = place(case, number)

    def hold() -> None:
        during()
        case.shoot(f"held-{name}")

    case.desktop.drag(start, target, hold)
    time.sleep(1.5)
    case.look(f"after-{name}")


def over(case: Case, number: int, below: float) -> tuple[float, float]:
    x, middle = place(case, number)
    return x, middle - MIDDLE + push(case) + below


def drops_on_rows(case: Case) -> None:
    start_with(case, COUNT, SELECTED, mixed=True)
    drop(case, "above", 12, over(case, 10, ABOVE))
    now = order(case)
    places = [now.index(page(number)) if page(number) in now else -1 for number in (12, 10, 11)]
    case.check("a tab dropped on the upper edge of a row stands above it",
               places[0] >= 0 and places == list(range(places[0], places[0] + 3)), now)

    drop(case, "split", 13, over(case, 11, MIDDLE))
    case.check("a tab dropped on the middle of a row makes a split of both",
               case.browser.element("Split View, 2 tabs"), order(case))

    drop(case, "folder", 14, over(case, PINNED, MIDDLE), lambda: time.sleep(1))
    case.desktop.type("Held")
    case.desktop.key("return")
    time.sleep(1)
    case.look("folder-named")
    names = labels_with(case, "Held")
    case.check("a tab held over a pinned one makes a folder, and typing names it", names, names)


def labels_with(case: Case, text: str) -> list[str]:
    return [str(node.get(key)) for node in case.browser.elements("") for key in ("label", "value", "title")
            if text in str(node.get(key))]


def name_new_folders(case: Case) -> None:
    """Types right after the click, in the first Space and in another one."""
    start_with(case, COUNT, SELECTED, mixed=True)
    for name, space in (("Alpha", HOME), ("Beta", FAR)):
        switch_to(case, space)
        case.browser.click_control("sidebar-pinned-new-folder")
        time.sleep(0.5)
        case.desktop.type(name)
        case.desktop.key("return")
        time.sleep(1)
        case.look(f"folder-{name}")
        names = labels_with(case, name)
        case.check(f"the name of a new folder can be typed at once ({space})", names, names)


def moved(case: Case, check: str, number: int) -> None:
    """The tab is in the far Space and not in the first one."""
    switch_to(case, FAR)
    far = order(case)
    switch_to(case, HOME)
    home = order(case)
    case.check(check, page(number) in far and page(number) not in home, {FAR: far, HOME: home})


def drop_on_a_far_dot(case: Case) -> None:
    start_with(case, COUNT, SELECTED, mixed=True)
    drop(case, "dot", FIRST_TODAY, center(case.browser.control(f"Switch to {FAR}")["frame"]))
    moved(case, "a tab dropped on the button of a far Space moves there", FIRST_TODAY)


def far_is_in_front(case: Case) -> bool:
    return bool(wait_until(lambda: any(FAR.lower() in name for name in order(case)), 3, 0.3))


def with_the_keyboard(case: Case, _: tuple[float, float]) -> None:
    for _ in range(2):
        case.desktop.key("]", "ctrl+alt")
        time.sleep(1)


def with_two_fingers(case: Case, pointer: tuple[float, float]) -> None:
    for _ in range(2):
        case.desktop.trackpad(*pointer, ([(-30, 0)] * 10, []))
        time.sleep(1.5)


def drop_after_the_space_changed(change: Callable[[Case, tuple[float, float]], None]) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        start_with(case, COUNT, SELECTED, mixed=True)
        down = push(case)
        switch_to(case, FAR)
        first = min(look_at(case).rows.values(), key=lambda frame: frame["y"])
        target = center(first)[0], first["y"] + down + ABOVE
        switch_to(case, HOME)
        changed = []

        def during() -> None:
            change(case, target)
            changed.append(far_is_in_front(case))

        drop(case, "far", FIRST_TODAY, target, during)
        check = "a held tab can be dropped in another Space after the list it came from is gone"
        if changed != [True]:
            case.not_tested(check, "The Space did not change while a tab was held")
            return
        case.check("the tab stands in the list of the far Space at once", page(FIRST_TODAY) in order(case), order(case))
        moved(case, check, FIRST_TODAY)
    return action


def pointed(case: Case) -> list[str]:
    """The rows in view that show their close button, which only a row under the pointer does."""
    area = look_at(case).frame
    return [node["identifier"] for node in case.browser.elements(CLOSE_BUTTON)
            if "frame" in node and area["x"] <= node["frame"]["x"] < area["x"] + area["width"]]


def pointer_over_moving_lists(case: Case) -> None:
    """The list moves away under a pointer that rests, and then the pointer goes to another row."""
    start_with(case, COUNT, SELECTED, mixed=True)
    row, other = place(case, 12), place(case, FIRST_TODAY)
    case.desktop.move(*row)
    time.sleep(0.5)
    if not pointed(case):
        raise BrowserError("The row under the pointer shows no close button")
    for step, action in {
            "after the Space changed": lambda: case.desktop.key("]", "ctrl+alt"),
            "back in the first Space": lambda: case.desktop.key("[", "ctrl+alt"),
            "after fast scrolling": lambda: case.desktop.scroll(*other, -2000)}.items():
        action()
        time.sleep(1)
        case.desktop.move(*other)
        time.sleep(0.5)
        case.look(step.replace(" ", "-"))
        found = pointed(case)
        case.check(f"at most one row looks pointed at {step}", len(found) <= 1, found)
        case.desktop.move(*row)
        time.sleep(0.5)


def tidy_and_clear(case: Case) -> None:
    """After the list was gone and built again, because its questions belong to it."""
    start_with(case, COUNT, SELECTED, mixed=True)
    switch_to(case, FAR)
    switch_to(case, HOME)
    before = order(case)
    case.browser.click_control("Tidy")
    time.sleep(5)
    case.look("tidy")
    pinned = [page(number) for number in range(1, 5)]
    case.check("Tidy leaves the pinned tabs in their place", order(case)[:4] == pinned,
               {"before": before, "after": order(case)})
    case.browser.click_control("Clear")
    case.browser.click_control("Close Tabs")
    time.sleep(2)
    case.look("clear")
    rows = look_at(case).rows
    left = [label for label in rows if not any(page(number) in label for number in range(1, FIRST_TODAY))]
    case.check("Clear closes the tabs of today and keeps the pinned ones", not left and order(case)[:4] == pinned,
               {"rows": list(rows)})


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "drops on rows": drops_on_rows,
        "names of new folders": name_new_folders,
        "a drop on a far dot": drop_on_a_far_dot,
        "the keyboard changes the Space while a tab is held": drop_after_the_space_changed(with_the_keyboard),
        "a swipe changes the Space while a tab is held": drop_after_the_space_changed(with_two_fingers),
        "the pointer over lists that move": pointer_over_moving_lists,
        "Tidy and Clear": tidy_and_clear})
