# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The panel of the site controls. On a low screen it scrolls, and its frame ends above the entries that it hides.

macOS gives a place to an entry also where the panel does not show it. Something else, such as the Dock, lies there,
so a click goes only to what a person sees.
"""

from __future__ import annotations

from collections.abc import Iterator
import time

from browser import BrowserError
from desktop import center, overlap, wait_until
from steps import Case, app_nodes


BUTTON = "slider.horizontal.3"  # Its picture is its identifier in every language.
EDGE = 13  # macOS counts the arrow and the shadow around the panel as a part of its frame.
LEAST_SHOWN = 8  # Points of an entry that must be in view for a click.
TURN = 80  # Points for one turn of the wheel.
MAXIMUM_TURNS = 20


def inside(frame: dict, area: dict, tolerance: float = 1) -> bool:
    """Whether the whole frame lies in the area."""
    return (frame["x"] >= area["x"] - tolerance and frame["y"] >= area["y"] - tolerance
            and frame["x"] + frame["width"] <= area["x"] + area["width"] + tolerance
            and frame["y"] + frame["height"] <= area["y"] + area["height"] + tolerance)


def common_part(first: dict, second: dict) -> dict | None:
    if not overlap(first, second):
        return None
    x, y = max(first["x"], second["x"]), max(first["y"], second["y"])
    return {"x": x, "y": y, "width": min(first["x"] + first["width"], second["x"] + second["width"]) - x,
            "height": min(first["y"] + first["height"], second["y"] + second["height"]) - y}


def panel(case: Case) -> dict | None:
    return next((node for node in app_nodes(case) if node.get("role") == "AXPopover" and "frame" in node), None)


def open_panel(case: Case) -> dict:
    case.browser.click_control(BUTTON)
    if not wait_until(lambda: panel(case), 8):
        raise BrowserError("The button did not open the site controls")
    time.sleep(1.5)  # The permissions arrive, and the panel grows.
    return shown_panel(case)


def shown_panel(case: Case) -> dict:
    node = panel(case)
    if not node:
        raise BrowserError("The site controls are closed")
    return node


def body(node: dict) -> dict:
    """The part of the panel that a person sees."""
    frame = node["frame"]
    return {"x": frame["x"] + EDGE, "y": frame["y"] + EDGE,
            "width": frame["width"] - 2 * EDGE, "height": frame["height"] - 2 * EDGE}


def with_window(node: dict, window: dict) -> Iterator[tuple[dict, dict | None]]:
    """Every element with the part of the screen through which it can be seen: the panel, or a list that scrolls."""
    if node.get("role") == "AXScrollArea" and "frame" in node:
        window = common_part(window, node["frame"])
    yield node, window
    for child in node.get("children", []) if window else []:
        yield from with_window(child, window)


def entry(node: dict, text: str, *roles: str) -> tuple[dict, dict]:
    """The frame of an entry, and the area that shows it when it lies in there."""
    found = next(((item["frame"], window) for item, window in with_window(node, body(node)) if "frame" in item
                  and (not roles or item.get("role") in roles)
                  and text in (item.get("identifier"), item.get("label"), item.get("value"))), None)
    if not found or not found[1]:
        raise BrowserError(f"The site controls have no {text!r}")
    return found


def scroll_to(case: Case, text: str, *roles: str) -> tuple[dict, dict]:
    """Turns the wheel until the entry is in view, or until the panel does not move any more."""
    frame, window = entry(shown_panel(case), text, *roles)
    for _ in range(MAXIMUM_TURNS):
        if inside(frame, window):
            break
        case.desktop.scroll(*center(window), TURN if frame["y"] < window["y"] else -TURN)
        time.sleep(0.4)
        before = frame
        frame, window = entry(shown_panel(case), text, *roles)
        if frame == before:
            break
    return frame, window


def click_entry(case: Case, text: str, *roles: str) -> None:
    """Clicks the part of the entry that is in view. 0.3.4 does not scroll and cuts off some entries."""
    frame, window = scroll_to(case, text, *roles)
    shown = common_part(frame, window)
    if not shown or shown["height"] < min(LEAST_SHOWN, frame["height"]):
        case.look("entry-out-of-view")
        raise BrowserError(f"The site controls do not show {text!r}: it is at {frame}, and they show {window}")
    case.desktop.click(*center(shown))
