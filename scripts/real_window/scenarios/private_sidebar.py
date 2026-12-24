# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The sidebar of a private window: tabs, folders and Spaces, without pinned tabs and Favorites (#4315).

An ordinary window stands beside it. It shows that the same search finds the Pinned section, and that a tab can
still be pinned there.
"""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.private_windows import open_private_window, open_privately, target_window
from scenarios.session import press, press_key, text_of
from steps import Case, run_cases, with_new_profile
from tabs import ROW, open_tabs, window_rows


ORDINARY = ["ordinary-1", "ordinary-2"]
PRIVATE = ["private-1", "private-2", "private-3"]
HEADER, ADD = "sidebar-space-header-menu", "Add Folder or Space"
PINNED_PARTS = ("Pinned", "Favorite pages", "sidebar-pinned-new-folder")
NEW_TAB = "New tab"
CLEAR_TEXT = "This closes all tabs in this Space."


def says(node: dict, text: str) -> bool:
    return text in (node.get("label"), node.get("title"), node.get("value"), node.get("identifier"))


def in_window(case: Case, private: bool) -> list[dict]:
    window = target_window(case.browser, private=private)
    if not window:
        raise BrowserError(f"There is no {'private' if private else 'ordinary'} window")
    return [node for node in walk(window) if "frame" in node]


def part(case: Case, text: str, private: bool = True, start: bool = False) -> dict | None:
    """An element of one of the two windows. The other one has the same buttons."""
    return next((node for node in in_window(case, private)
                 if (text_of(node).startswith(text) if start else says(node, text))), None)


def click(case: Case, text: str, private: bool = True) -> None:
    found = wait_until(lambda: part(case, text, private), 8, 0.3)
    if not found:
        raise BrowserError(f"The window has no {text!r}")
    case.desktop.click(*center(found["frame"]))
    time.sleep(0.6)


def rows(case: Case, private: bool = True) -> dict[str, dict]:
    """The name of each page with the frame of its row, from top to bottom."""
    window = target_window(case.browser, private=private) or {}
    names = {}
    for row in window_rows(window):
        name = next((name for name in ORDINARY + PRIVATE if f"Page {name}" in row.get("label", "")), None)
        if name:
            names[name] = row["frame"]
    return names


def menu_items(case: Case) -> list[str]:
    """What the open menu offers. The menus of the menu bar are not open, so they have no size."""
    return [text_of(node) for node in walk(case.browser.desktop.tree(case.browser.pid))
            if node.get("role") == "AXMenuItem" and node.get("frame", {}).get("height", 0) > 0 and text_of(node)]


def open_menu(case: Case, name: str, private: bool = True) -> list[str]:
    case.desktop.right_click(*center(rows(case, private)[name]))
    items = wait_until(lambda: menu_items(case), 5, 0.3) or []
    case.look(f"menu-of-{name}")
    return items


def header(case: Case) -> str:
    found = part(case, HEADER)
    return text_of(found) if found else ""


def name_it(case: Case, name: str) -> None:
    case.desktop.type(name)
    case.desktop.key("return")
    time.sleep(1)


def prepare(case: Case) -> None:
    open_tabs(case, ORDINARY)
    open_private_window(case)
    for number, name in enumerate(PRIVATE):
        open_privately(case, f"/titled.html?name={name}", name, "t" if number else "l")
    if list(rows(case)) != PRIVATE:
        raise BrowserError(f"The private window shows {list(rows(case))}")


def nothing_is_pinned(case: Case) -> None:
    case.look("both-windows")
    ordinary = [name for name in PINNED_PARTS if part(case, name, private=False)]
    case.check("control: the ordinary window has the Pinned section", "Pinned" in ordinary, ordinary)
    private = [name for name in PINNED_PARTS if part(case, name)]
    case.check("the private window has no Pinned section and no Favorites", not private, private)

    items = open_menu(case, PRIVATE[0])
    case.desktop.key("escape")
    time.sleep(0.6)
    case.check("control: the menu of a private tab opens", "Keep tab alive" in items, items)
    case.check("the menu of a private tab offers no pin and no Favorite",
               bool(items) and not {"Pin tab", "Add to Favorites"} & set(items), items)
    before = list(rows(case))
    press_key(case.browser, "k", "cmd+alt")
    case.look("after-the-shortcut")
    left = [name for name in PINNED_PARTS if part(case, name)]
    case.check("the shortcut for a Favorite does nothing in a private window",
               not left and list(rows(case)) == before, {"found": left, "tabs": list(rows(case))})


def folders(case: Case) -> None:
    click(case, ADD)
    press(case.browser, "New Folder", "AXMenuItem")
    name_it(case, "Alpha")
    case.look("new-folder")
    folder, new_tab = part(case, "Alpha,", start=True), part(case, NEW_TAB)
    case.check("a new folder stands among the tabs",
               folder and new_tab and folder["frame"]["y"] > new_tab["frame"]["y"],
               {"folder": folder and folder["frame"], NEW_TAB: new_tab and new_tab["frame"]})

    held, target = PRIVATE[2], PRIVATE[0]

    def hold_over_the_other(go) -> None:
        """The list may move when the drag begins, so the place is read again while the tab is held."""
        for _ in range(3):
            go(*center(rows(case)[target]))
            time.sleep(0.5)
        time.sleep(1)
        case.look("held")

    shown = rows(case)
    if held not in shown:  # The shortcut for a Favorite has taken it out of the list.
        raise BrowserError(f"{held} is not in the list any more, so it cannot be dragged")
    case.desktop.drag_on(center(shown[held]), center(shown[target]), hold_over_the_other)
    time.sleep(0.5)
    name_it(case, "Beta")
    case.look("folder-of-two")
    now, folder = rows(case), part(case, "Beta,", start=True)
    if not case.check("a tab held over another one makes a folder", folder, list(now)):
        return
    outside, inside = now[PRIVATE[1]], [now.get(name) for name in (target, held)]
    case.check("both tabs stand in the folder, further in than the others",
               all(frame and frame["y"] > folder["frame"]["y"] and frame["x"] > outside["x"] for frame in inside),
               {"folder": folder["frame"], "in it": inside, "outside": outside})


def spaces(case: Case) -> None:
    first = header(case).partition(",")[0]
    click(case, ADD)
    press(case.browser, "New Space", "AXMenuItem")
    press(case.browser, "Space name", "AXTextField")
    case.desktop.key("a", "cmd")
    case.desktop.type("Second")
    press(case.browser, "Create", "AXButton")
    time.sleep(1.5)
    case.look("new-space")
    case.check("New Space makes a Space in the private window", header(case).startswith("Second"), header(case))

    click(case, HEADER)
    items = menu_items(case)
    case.look("menu-of-the-space")
    wanted = {"Change Space Icon…", "Rename Space…", "New Folder", "Move left", "Move right", "Delete Space"}
    case.check("the menu of a private Space has its entries, and no profile to choose",
               wanted <= set(items) and "Set Profile" not in items, items)
    press(case.browser, "Rename Space…", "AXMenuItem")
    case.desktop.key("a", "cmd")
    case.desktop.type("Renamed")
    press(case.browser, "Done", "AXButton")
    time.sleep(1.5)
    case.look("renamed-space")
    case.check("a private Space takes another name", header(case).startswith("Renamed"), header(case))

    def dots() -> list[str]:
        found = [node for node in in_window(case, True) if text_of(node).startswith("Switch to ")]
        return [text_of(node).removeprefix("Switch to ") for node in sorted(found, key=lambda node: node["frame"]["x"])]

    before = dots()
    click(case, HEADER)
    press(case.browser, "Move left", "AXMenuItem")
    time.sleep(1)
    case.check("a private Space moves to the left", before == [first, "Renamed"] and dots() == ["Renamed", first],
               {"before": before, "after": dots()})

    click(case, HEADER)
    press(case.browser, "Delete Space", "AXMenuItem")
    time.sleep(1)
    case.look("delete-question")
    confirm(case, "Delete")
    case.check("a private Space can be deleted, and the tabs of the other one stay",
               header(case).startswith(first) and set(rows(case)) == set(PRIVATE),
               {"space": header(case), "tabs": list(rows(case))})


def confirm(case: Case, word: str) -> None:
    """Presses the button of the open question whose name begins with this word."""
    sheet = case.desktop.sheet(case.browser.pid)
    button = next((node for node in walk(sheet or {}) if node.get("role") == "AXButton"
                   and text_of(node).startswith(word)), None)
    if not button:
        raise BrowserError(f"The question has no button {word!r}")
    case.desktop.click(*center(button["frame"]))
    time.sleep(1.5)


def clear(case: Case) -> None:
    click(case, "Clear")
    case.look("clear-question")
    said = [text_of(node) for node in walk(case.desktop.sheet(case.browser.pid) or {}) if text_of(node)]
    case.check("Clear says that it closes all tabs in this Space", CLEAR_TEXT in said, said)
    confirm(case, "Close Tabs")
    case.look("cleared")
    case.check("Clear closes the tabs of the private Space", not rows(case), list(rows(case)))


def the_ordinary_window(case: Case) -> None:
    window = target_window(case.browser, private=False)
    case.desktop.raise_window(case.browser.pid, window["frame"])
    time.sleep(1)
    items = open_menu(case, ORDINARY[0], private=False)
    case.check("the menu of an ordinary tab offers the pin and the Favorite",
               {"Pin tab", "Add to Favorites"} <= set(items), items)
    press(case.browser, "Pin tab", "AXMenuItem")
    time.sleep(1)
    case.look("ordinary-pinned")
    label = next((text_of(node) for node in in_window(case, False) if node.get("identifier", "").startswith(ROW)
                  and f"Page {ORDINARY[0]}" in text_of(node)), "")
    case.check("an ordinary tab can still be pinned", "Pinned" in label, label)


def sidebar(case: Case) -> None:
    prepare(case)
    nothing_is_pinned(case)
    folders(case)
    spaces(case)
    clear(case)
    the_ordinary_window(case)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"the sidebar of a private window": with_new_profile(sidebar)})
