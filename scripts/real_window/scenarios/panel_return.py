# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A click that only brings the window forward leaves its command panel open (#4097, #4101).

The click lands on the title bar or on a text field of the page. That field would take the typing if
the panel lost the keyboard. In 0.3.4 the typing stays in the panel after every return, but a click on
the title bar of the window in use closes the panel. The space beside a short address is title bar too.
"""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
import time

from browser import Browser, BrowserError
from desktop import center, same_frame, wait_until
from evidence import Evidence
from scenarios.panel_typing import FIRST, SEARCH, field_text, next_window, open_field, open_page, second_window, \
    window_nodes
from steps import Case, another_app_active, run_cases, with_new_profile


Place = tuple[float, float]
TYPED = "abc"
# Leaves the title bar and the controls at the bottom of the first window in view.
SMALL = {"x": 264, "y": 91, "width": 760, "height": 520}
MOVE = (60, 40)
BESIDE = 20  # Points from the drawn control to the place of the click.


def page_field(case: Case) -> Place:
    """Opens the page and puts the cursor in its field, so that lost typing would arrive there."""
    open_page(case, FIRST)
    place = center(case.browser.box(FIRST, "field"))
    case.desktop.click(*place)
    return place


def around_title_bar(case: Case) -> tuple[dict, dict]:
    """The frames of the Reload button and the address, with the empty part of the title bar between them."""
    frames = {node.get("identifier"): node["frame"] for node in window_nodes(case, FIRST) if "frame" in node}
    return frames["browser.chrome.reload"], frames["browser.chrome.address"]


def title_bar(case: Case) -> Place:
    """The empty part between the Reload button and the address."""
    reload, address = around_title_bar(case)
    return (reload["x"] + reload["width"] + address["x"]) / 2, center(reload)[1]


def type_in_panel(case: Case) -> None:
    open_field(case, FIRST, "l", SEARCH)
    case.desktop.type(TYPED)
    if not wait_until(lambda: field_text(case, FIRST, SEARCH) == TYPED, 3, 0.2):
        raise BrowserError("The panel did not take the first letters")


@contextlib.contextmanager
def panel_behind_a_window(case: Case) -> Iterator[int]:
    """The first window has an open panel, and a smaller second window is in front of it."""
    with second_window(case) as (first, second):
        case.desktop.place_window(case.browser.pid, case.browser.window()["frame"], SMALL)
        if not wait_until(lambda: same_frame(case.browser.window()["frame"], SMALL), 5):
            raise BrowserError("The second window did not become smaller")
        next_window(case, first)
        type_in_panel(case)
        next_window(case, second)
        yield first


def typed_in_page(case: Case, since: float) -> str:
    events = case.site.events(FIRST, "typed", since=since)
    return events[-1]["data"]["value"] if events else ""


def check_return(case: Case, first: int, place: Place) -> None:
    """Comes back with one click, goes on typing, and records where the letters went."""
    case.look("before-the-click")
    clicked = time.monotonic()
    case.desktop.click(*place)
    if not wait_until(lambda: case.browser.window_is_front(first), 5):
        raise BrowserError("The click did not bring the first window forward")
    time.sleep(0.5)
    case.look("after-the-click")
    text = field_text(case, FIRST, SEARCH)
    case.check("the panel is still open with its text", text == TYPED, text)
    case.desktop.type("def")
    wait_until(lambda: field_text(case, FIRST, SEARCH) == TYPED + "def", 3, 0.2)
    letters = {"panel": field_text(case, FIRST, SEARCH), "page": typed_in_page(case, clicked)}
    case.look("after-typing")
    case.check("more typing goes into the panel", letters["panel"] == TYPED + "def", letters)
    case.check("the page's field stays empty", not letters["page"], letters)


def check_field_works(case: Case, place: Place) -> None:
    case.desktop.key("escape")
    if not wait_until(lambda: field_text(case, FIRST, SEARCH) is None, 4):
        raise BrowserError("Escape did not close the panel")
    clicked = time.monotonic()
    case.desktop.click(*place)
    case.desktop.type("z")
    case.check("control: without the panel, typing goes into the page's field",
               bool(case.site.wait(FIRST, "typed", since=clicked, timeout=3)))


def by_the_title_bar(case: Case) -> None:
    page_field(case)
    place = title_bar(case)
    with panel_behind_a_window(case) as first:
        check_return(case, first, place)


def by_the_page(case: Case) -> None:
    place = page_field(case)
    with panel_behind_a_window(case) as first:
        check_return(case, first, place)
        check_field_works(case, place)


def from_another_app(case: Case) -> None:
    """The second window was the one in use before the other app."""
    place = page_field(case)
    with panel_behind_a_window(case) as first, another_app_active(case, "corner"):
        check_return(case, first, place)


def from_another_app_with_one_window(case: Case) -> None:
    """The window with the panel was in use, so it can get the keyboard before its click arrives."""
    place = page_field(case)
    type_in_panel(case)
    with another_app_active(case, "corner"):
        check_return(case, case.browser.window()["id"], place)
    case.desktop.key("escape")


def escape_after_return(case: Case, first: int, place: Place) -> None:
    """Escape right after the click that brought the window back, with nothing typed in between."""
    case.desktop.click(*place)
    if not wait_until(lambda: case.browser.window_is_front(first), 5):
        raise BrowserError("The click did not bring the first window forward")
    time.sleep(0.5)
    text = field_text(case, FIRST, SEARCH)
    case.check("control: the panel is open after the return", text == TYPED, text)
    case.desktop.key("escape")
    closed = bool(wait_until(lambda: field_text(case, FIRST, SEARCH) is None, 4))
    case.look("after-escape")
    case.check("Escape closes the panel", closed)


def escape_after_the_page(case: Case) -> None:
    place = page_field(case)
    with panel_behind_a_window(case) as first:
        escape_after_return(case, first, place)


def escape_after_another_app(case: Case) -> None:
    place = page_field(case)
    type_in_panel(case)
    with another_app_active(case, "corner"):
        escape_after_return(case, case.browser.window()["id"], place)


def drag_moves_window(case: Case, place: Place) -> tuple[bool, dict]:
    """Drags from this place, and puts the window back."""
    before = case.browser.window()["frame"]
    wanted = {**before, "x": before["x"] + MOVE[0], "y": before["y"] + MOVE[1]}
    case.desktop.drag(place, (place[0] + MOVE[0], place[1] + MOVE[1]))
    moved = bool(wait_until(lambda: same_frame(case.browser.window()["frame"], wanted, 8), 3))
    after = case.browser.window()["frame"]
    case.look("after-the-drag")
    case.desktop.place_window(case.browser.pid, after, before)
    if not wait_until(lambda: same_frame(case.browser.window()["frame"], before), 5):
        raise BrowserError("The window did not go back to its place")
    return moved, {"from": place, "before": before, "after": after}


def right_title_bar_edge(nodes: list[dict], address: dict, row: float, height: float) -> float | None:
    """The left edge of the first toolbar control to the right of the address on the same row."""
    address_right = address["x"] + address["width"]
    edges = [
        node["frame"]["x"] for node in nodes
        if "frame" in node
        and node.get("role") == "AXButton"
        and node["frame"]["x"] >= address_right
        and abs(center(node["frame"])[1] - row) < height
    ]
    return min(edges) if edges else None


def moving_the_window(case: Case) -> None:
    """Drags right beside the Reload button, which is title bar in every build, and right beside the address."""
    open_page(case, FIRST)
    nodes = window_nodes(case, FIRST)
    frames = {node.get("identifier"): node["frame"] for node in nodes if "frame" in node}
    reload, address = frames["browser.chrome.reload"], frames["browser.chrome.address"]
    row, right = center(reload)[1], reload["x"] + reload["width"]
    # Share (#4613) moved into the right toolbar group and the Dev Mode label (#4614) widened,
    # leaving ~99pt of draggable title bar beside the address on a 1024pt window.
    if address["x"] - right < 3 * BESIDE:
        raise BrowserError("The address is too long to have empty space beside it")
    address_right = address["x"] + address["width"]
    right_edge = right_title_bar_edge(nodes, address, row, reload["height"])
    if right_edge is not None and right_edge - address_right < 2 * BESIDE:
        raise BrowserError("The right side of the address has no empty space beside it")
    case.check("control: the empty title bar moves the window",
               *drag_moves_window(case, (right + BESIDE, row)))
    for side, x in (("left", address["x"] - BESIDE), ("right", address_right + BESIDE)):
        case.check(f"the space {side} of a short address moves the window", *drag_moves_window(case, (x, row)))


def in_the_window_in_use(case: Case) -> None:
    open_page(case, FIRST)
    button = center(case.browser.box(FIRST, "press"))
    place = title_bar(case)
    type_in_panel(case)
    case.desktop.click(*place)
    time.sleep(1)
    case.look("after-the-title-bar")
    text = field_text(case, FIRST, SEARCH)
    case.check("a click on the title bar leaves the panel open", text == TYPED, text)
    if text is None:
        type_in_panel(case)
    clicked = time.monotonic()
    case.desktop.click(*button)
    pressed = bool(case.site.wait(FIRST, "pressed", since=clicked, timeout=3))
    closed = bool(wait_until(lambda: field_text(case, FIRST, SEARCH) is None, 3))
    case.look("after-the-page")
    case.check("a click on the page closes the panel", closed)
    case.check("the same click presses the button", pressed)
    if not closed:
        case.desktop.key("escape")


def run(browser: Browser, evidence: Evidence) -> None:
    cases = {
        "panel after a return by the title bar": by_the_title_bar,
        "panel after a return by the page": by_the_page,
        "panel after another app, with two windows": from_another_app,
        "panel after another app, with one window": from_another_app_with_one_window,
        "Escape after a return by the page": escape_after_the_page,
        "Escape after another app": escape_after_another_app,
        "moving the window beside the address": moving_the_window,
        "panel in the window in use": in_the_window_in_use}
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases.items()})
