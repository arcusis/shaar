# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Tabs dragged to another place in the sidebar, also right after the Space was switched."""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from steps import Case, run_cases
from tabs import ROW
from two_spaces import with_two_spaces


HOME, WORK = ["home-1", "home-2", "home-3"], ["work-1", "work-2", "work-3"]


def rows(case: Case) -> dict[str, dict]:
    """The tab rows of the Space on screen, from top to bottom. The other Space's rows lie beside the sidebar."""
    edge = case.browser.window()["frame"]["x"]
    shown = [node for node in case.browser.elements(ROW)
             if "frame" in node and edge <= node["frame"]["x"] < edge + 40]
    return {node["label"]: node["frame"] for node in sorted(shown, key=lambda node: node["frame"]["y"])}


def switch_to(case: Case, space: str, pages: list[str]) -> None:
    """Returns as soon as the sidebar shows the Space's own tabs in their place."""
    case.browser.click_control(f"Switch to {space}")
    if not wait_until(lambda: set(rows(case)) == set(pages), 5, 0.1):
        raise BrowserError(f"The sidebar does not show {space}")


def rehearse(case: Case) -> float:
    """Returns how far the list moves down while a tab is held, because places to drop on appear above it."""
    before, held = rows(case), {}

    def look() -> None:
        case.shoot("rehearsal")
        held.update(rows(case))

    first = next(iter(before))
    frame = before[first]
    window = case.browser.window()["frame"]
    x, y = center(frame)
    # Empty sidebar space well below the tab list's footer drop target and clear of the web Split View drop zone.
    outside = (x, window["y"] + window["height"] - 100)
    case.desktop.drag((x, y), outside, look)
    time.sleep(1.5)
    case.check("control: a tab let go outside the list stays in its place", list(rows(case)) == list(before),
               list(before))
    if set(held) != set(before):
        raise BrowserError("The tab list cannot be read while a tab is held")
    return min(frame["y"] for frame in held.values()) - before[first]["y"]


def move_last_to_top(case: Case, shift: float, name: str) -> None:
    """Drops on the upper edge of the first row. Its middle would make a folder or a split."""
    before, held, split_hint = rows(case), {}, []

    def look() -> None:
        case.shoot(f"held-{name}")
        held.update(rows(case))
        hint = case.browser.element("Split with") or case.browser.element("Add to Split")
        if hint:
            split_hint.append(hint.get("label") or hint.get("value") or hint.get("title") or "Split with")

    order = list(before)
    first, last = before[order[0]], before[order[-1]]
    target = center(first)[0], first["y"] + shift + 4
    case.desktop.drag(center(last), target, look)
    time.sleep(1.5)
    case.look(f"after-{name}")
    place = target[1] - held.get(order[0], {"y": target[1] + 1})["y"]
    if not 0 <= place <= 8:
        case.not_tested(f"the last tab moves to the top ({name})", f"the pointer was {place} points below the edge")
        return
    case.check(f"the drop hint does not say Split with ({name})", not split_hint,
               {"points below the edge": place, "hint": split_hint})
    now = list(rows(case))
    case.check(f"the last tab moves to the top ({name})", len(order) == 3 and now == [order[-1], *order[:-1]],
               {"before": order, "after": now, "points below the edge": place})


def reorder(case: Case) -> None:
    for page in HOME:
        case.browser.open(f"/note.html?name={page}", page)
    switch_to(case, "Work", [])
    time.sleep(1.5)
    for page in WORK:
        case.browser.open(f"/note.html?name={page}", page)
    switch_to(case, "Personal", HOME)
    time.sleep(2)
    shift = rehearse(case)
    move_last_to_top(case, shift, "at rest")
    switch_to(case, "Work", WORK)
    move_last_to_top(case, shift, "right after switching to Work")
    expected_work = [WORK[-1], *WORK[:-1]]
    work = list(rows(case))
    switch_to(case, "Personal", HOME)
    move_last_to_top(case, shift, "right after switching back")
    switch_to(case, "Work", WORK)
    time.sleep(1)
    now = list(rows(case))
    case.check("the order in the other Space stays", work == expected_work and now == expected_work,
               {"expected": expected_work, "before": work, "after": now})


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"drag a tab in the sidebar": with_two_spaces(reorder)})
