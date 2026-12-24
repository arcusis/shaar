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
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.agent_tabs import SPACE_HEADER, favorite_tile
from scenarios.long_sidebar import LAST_OF_MIXED, List, look_at, name_of, start_with, switch_to, turn_until
from steps import Case, run_cases
from tabs import CLOSE_BUTTON


HOME, FAR = "Personal", "Garden"
COUNT, SELECTED = 30, 10
LAST_PINNED, FIRST_TODAY = 4, 9  # Tabs 1 to 8 are pinned, and 5 to 8 of them stand in a folder.
LOOSE = [*range(FIRST_TODAY, 20), *range(LAST_OF_MIXED + 1, COUNT + 1)]  # The list shows them in this order.
NEEDED = 8  # Loose tabs in view. The middle ones stay in view when the list moves down for a drag.
# Points below the upper edge of a row: a line above it, both tabs together, and a line below it.
ABOVE, MIDDLE = 4, 17


def page(number: int) -> str:
    return f"Page {name_of(number)}"


def order(case: Case) -> list[str]:
    """The tabs in view, from top to bottom. A label can say more than the name of the page."""
    return [match[0] for label in look_at(case).visible() if (match := re.search(r"Page [a-z]+-\d+", label))]


def place(case: Case, number: int) -> tuple[float, float]:
    shown = look_at(case)
    row = shown.row(number)
    if not shown.shows(row):
        raise BrowserError(f"The sidebar does not show {page(number)}")
    return center(row)


def bring(case: Case, *numbers: int, pixels: int = -120) -> None:
    """Turns the wheel until these tabs are in full view together. Rows below the edge are not in the tree."""
    shown = turn_until(case, pixels, lambda now: all(now.shows(now.row(number)) for number in numbers))
    if not all(shown.shows(shown.row(number)) for number in numbers):
        raise BrowserError(f"The list does not show {[page(number) for number in numbers]} together")


def loose_in_view(shown: List) -> list[int]:
    """These tabs stand right under each other: no folder or heading is between them."""
    return [number for number in LOOSE if shown.shows(shown.row(number))]


def bring_loose(case: Case) -> list[int]:
    """Turns the wheel until enough loose tabs are in full view. How many fit depends on the screen."""
    found = loose_in_view(turn_until(case, -120, lambda now: len(loose_in_view(now)) >= NEEDED))
    if len(found) < NEEDED:
        raise BrowserError(f"The list shows only {[page(number) for number in found]} of the loose tabs together")
    return found


def to_the_top(case: Case) -> None:
    turn_until(case, 400, lambda shown: False)


def first_row(shown: List) -> dict:
    return min(shown.rows.values(), key=lambda frame: frame["y"])


def aim(case: Case, go: Callable[[float, float], None], row: Callable[[List], dict | None], below: float) -> None:
    """Takes the held tab to a row. The list moves down when a drag begins, so the place is read only then."""
    place = None
    for _ in range(4):
        shown = look_at(case)
        frame = row(shown)
        if not shown.shows(frame):
            raise BrowserError("The row to drop on is not in view while a tab is held")
        wanted = center(frame)[0], frame["y"] + below
        if wanted == place:
            return
        go(*wanted)
        place = wanted
        time.sleep(0.5)
    raise BrowserError("The list does not come to rest while a tab is held")


def push(case: Case, row: Callable[[List], dict | None]) -> float:
    """How far the list moves down while this tab is held. It should not move at all.

    The tab is let go on itself, which changes nothing. If the list moved, another row stands where the tab was
    taken, and a drop there would make a split.
    """
    names, before, held = order(case), row(look_at(case)), []

    def hold(go: Callable[[float, float], None]) -> None:
        held.append(row(look_at(case)))
        aim(case, go, row, MIDDLE)

    case.desktop.drag_on(center(before), center(before), hold)
    time.sleep(1)
    case.check("control: a tab let go in its place stays there", order(case) == names,
               {"before": names, "after": order(case)})
    if not held[0]:
        raise BrowserError("The tab list cannot be read while a tab is held")
    down = held[0]["y"] - before["y"]
    case.check("the list stays in place when a drag begins", down == 0, {"points": down})
    return down


def drop(case: Case, name: str, number: int, target: tuple[float, float],
         during: Callable[[], None] = lambda: None) -> None:
    def hold() -> None:
        during()
        case.shoot(f"held-{name}")

    case.desktop.drag(place(case, number), target, hold)
    time.sleep(1.5)
    case.look(f"after-{name}")


def drop_on_row(case: Case, name: str, number: int, other: int, below: float, rest: float = 0) -> None:
    def hold(go: Callable[[float, float], None]) -> None:
        aim(case, go, lambda shown: shown.row(other), below)
        time.sleep(rest)
        case.shoot(f"held-{name}")

    start = place(case, number)
    case.desktop.drag_on(start, start, hold)
    time.sleep(1.5)
    case.look(f"after-{name}")


def splits(case: Case) -> list[list[str]]:
    """The pages of each split. Its tabs are not rows of their own."""
    return [re.findall(r"Page [a-z]+-\d+", " ".join(node.get("label", "") for node in walk(split)))
            for split in walk(case.desktop.tree(case.browser.pid)) if split.get("label", "").startswith("Split View")]


def drops_on_loose_tabs(case: Case) -> None:
    found = bring_loose(case)
    middle = len(found) // 2
    first, second, third, fourth = found[middle - 2:middle + 2]
    push(case, lambda shown: shown.row(first))
    drop_on_row(case, "above", third, first, ABOVE)
    bring(case, first, second, third)
    now = order(case)
    places = [now.index(page(number)) if page(number) in now else -1 for number in (third, first, second)]
    case.check("a tab dropped on the upper edge of a row stands above it",
               places[0] >= 0 and places == list(range(places[0], places[0] + 3)), now)

    bring(case, second, fourth)
    drop_on_row(case, "split", fourth, second, MIDDLE)
    found = splits(case)
    case.check("a tab dropped on the middle of a row makes a split of both",
               {page(second), page(fourth)} in map(set, found), {"splits": found, "rows": order(case)})


def drops_on_rows(case: Case) -> None:
    start_with(case, COUNT, SELECTED, mixed=True)
    drops_on_loose_tabs(case)

    to_the_top(case)
    bring(case, LAST_PINNED, FIRST_TODAY)
    push(case, lambda shown: shown.row(LAST_PINNED))
    drop_on_row(case, "folder", FIRST_TODAY, LAST_PINNED, MIDDLE, rest=1)
    case.desktop.type("Held")
    case.desktop.key("return")
    time.sleep(1)
    case.look("folder-named")
    names = labels_with(case, "Held")
    case.check("a tab held over a pinned one makes a folder, and typing names it", names, names)
    check_field_is_closed(case, "after a tab was held")


def labels_with(case: Case, text: str) -> list[str]:
    return [str(node.get(key)) for node in case.browser.elements("") for key in ("label", "value", "title")
            if text in str(node.get(key))]


def check_field_is_closed(case: Case, when: str) -> None:
    """A field that stays open would make a second folder with the next Return."""
    fields = labels_with(case, "Folder name")
    case.check(f"Return closes the name field of a folder ({when})", not fields, fields)


def name_new_folders(case: Case) -> None:
    """Types right after the click, in the first Space and in another one."""
    start_with(case, COUNT, SELECTED, mixed=True)
    for name, space in (("Alpha", HOME), ("Beta", FAR)):
        switch_to(case, space)
        to_the_top(case)
        case.browser.click_control("sidebar-pinned-new-folder")
        time.sleep(0.5)
        case.desktop.type(name)
        case.desktop.key("return")
        time.sleep(1)
        case.look(f"folder-{name}")
        names = labels_with(case, name)
        case.check(f"the name of a new folder can be typed at once ({space})", names, names)
        check_field_is_closed(case, space)


def moved(case: Case, check: str, number: int) -> None:
    """The tab is in the far Space and not in the first one, however far down it stands."""
    found = {}
    for space in (FAR, HOME):
        switch_to(case, space)
        to_the_top(case)
        found[space] = bool(turn_until(case, -400, lambda shown: shown.row(number)).row(number))
    case.check(check, found == {FAR: True, HOME: False}, found)


def drop_on_a_far_dot(case: Case) -> None:
    start_with(case, COUNT, SELECTED, mixed=True)
    bring(case, FIRST_TODAY)
    drop(case, "dot", FIRST_TODAY, center(case.browser.control(f"Switch to {FAR}")["frame"]))
    moved(case, "a tab dropped on the button of a far Space moves there", FIRST_TODAY)


def drops_on_the_first_places(case: Case) -> None:
    """The far Space has no pinned tab and its profile no favorite. Both places lie over a title during a drag."""
    start_with(case, COUNT, SELECTED, mixed=True)
    switch_to(case, FAR)
    titles, rows = ("sidebar-pinned-new-folder", SPACE_HEADER), order(case)
    start = center(first_row(look_at(case)))
    covered = []

    def cancel() -> None:
        covered.append(not any(map(case.browser.element, titles)))
        case.desktop.key("escape")

    case.desktop.drag(start, (start[0], start[1] + 60), cancel)
    # macOS does not report the end of the drag before the button is up.
    back = wait_until(lambda: all(map(case.browser.element, titles)), 2)
    case.check("both titles are back after a drag that Escape ends", covered == [True] and back, covered)
    time.sleep(1)
    case.look("cancelled")
    case.check("a drag that Escape ends changes nothing", order(case) == rows, order(case))
    for name, title, arrived in (
            ("pinned", "sidebar-pinned-new-folder", lambda page: f"{page}, Pinned" in look_at(case).rows),
            ("favorite", SPACE_HEADER, lambda page: page not in order(case) and favorite_tile(case))):
        first = order(case)[0]
        start = center(first_row(look_at(case)))
        target = start[0], center(case.browser.control(title)["frame"])[1]
        case.desktop.drag(start, target, lambda: case.shoot(f"held-{name}"))
        time.sleep(1.5)
        case.look(f"after-{name}")
        case.check(f"a tab can be dropped on the place for the first {name} one", arrived(first), order(case))
        case.check(f"both titles are back after the drop on the {name} one", all(map(case.browser.element, titles)))


def far_is_in_front(case: Case) -> bool:
    return bool(wait_until(lambda: any(FAR.lower() in name for name in order(case)), 3, 0.3))


def with_two_fingers(case: Case, pointer: tuple[float, float]) -> None:
    for _ in range(2):
        case.desktop.trackpad(*pointer, ([(-30, 0)] * 10, []))
        time.sleep(1.5)


def drop_after_the_space_changed(case: Case) -> None:
    """The pointer rests where the first row of the far Space will be. A shortcut does nothing during a drag."""
    start_with(case, COUNT, SELECTED, mixed=True)
    switch_to(case, FAR)
    # The hints that come with a drag move each list by its own distance.
    down = push(case, first_row)
    first = first_row(look_at(case))
    target = center(first)[0], first["y"] + down + ABOVE
    switch_to(case, HOME)
    bring(case, FIRST_TODAY)
    changed = []

    def during() -> None:
        with_two_fingers(case, target)
        changed.append(far_is_in_front(case))

    drop(case, "far", FIRST_TODAY, target, during)
    check = "a held tab can be dropped in another Space after the list it came from is gone"
    if changed != [True]:
        case.not_tested(check, "The Space did not change while a tab was held")
        return
    case.check("the tab stands in the list of the far Space at once", page(FIRST_TODAY) in order(case), order(case))
    moved(case, check, FIRST_TODAY)


def pointed(case: Case) -> list[str]:
    """The rows in view that show their close button, which only a row under the pointer does."""
    area = look_at(case).frame
    return [node["identifier"] for node in case.browser.elements(CLOSE_BUTTON)
            if "frame" in node and area["x"] <= node["frame"]["x"] < area["x"] + area["width"]]


def pointer_over_moving_lists(case: Case) -> None:
    """The list moves away under a pointer that rests, and then the pointer goes to another row."""
    start_with(case, COUNT, SELECTED, mixed=True)
    found = bring_loose(case)
    row, other = place(case, found[-1]), place(case, found[0])
    case.browser.show_pointer()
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
    to_the_top(case)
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
        "drops on the first places": drops_on_the_first_places,
        "a swipe changes the Space while a tab is held": drop_after_the_space_changed,
        "the pointer over lists that move": pointer_over_moving_lists,
        "Tidy and Clear": tidy_and_clear})
