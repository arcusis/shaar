# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A sidebar with many tabs: the wheel reaches both ends, and the list does not move on its own (#4143).

In 0.3.4 a trackpad gesture whose first point goes to the side is lost. After a swipe to another Space and back the
list shows the selected tab and not the place where it was. The list also guesses its height. That stopped the wheel
above the last tabs in an offscreen test, but not in a real window. With Reduce Motion, closing a tab builds the list
again and takes it back to its start. Control-Tab does not always go to the last used tab there (#4086), so the checks
that need it can fail in 0.3.4 as well.
"""

from __future__ import annotations

from collections.abc import Callable
from itertools import groupby
import json
from operator import sub
from pathlib import Path
import time
import uuid

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from reduce_motion import reduce_motion
from steps import Case, run_cases
from tabs import (ROW, check_on_screen, click_tabs, close_with_mouse, comes_on_screen, in_order, open_tabs,
                  quit_app)


NEW_TAB = "New tab"
WHEEL = 400  # Points for one turn of the wheel.
MAXIMUM_TURNS = 60
LAST_OF_MIXED = 27  # Folders stand under the loose tabs.
FADE = 20  # The edge of the list that is faded while more tabs follow.
ROW_HEIGHT, ROW_STEP = 34, 38
DARK = 50  # The selected row differs that much from the empty list. A row under the pointer does not.


def name_of(number: int) -> str:
    return f"tab-{number:03}"


def new_id() -> str:
    return str(uuid.uuid4()).upper()


def copies(tab: dict, names: list[str]) -> list[dict]:
    return [{**tab, "id": new_id(), "title": f"Page {name}", "url": tab["url"].replace(name_of(1), name)}
            for name in names]


def with_tabs(session: dict, count: int, selected: int, mixed: bool) -> dict:
    """The saved session with this many tabs in the selected Space, made after its only tab.

    A mixed one also has pinned tabs, two open folders and tabs in the other Spaces.
    """
    space = next(item for item in session["spaces"] if item["id"] == session["selectedSpaceID"])
    first = space["tabs"][0]
    tabs = space["tabs"] = copies(first, [name_of(number) for number in range(1, count + 1)])
    space["selectedTabID"] = tabs[selected - 1]["id"]
    if mixed:
        folders = space["folders"] = [
            {"id": new_id(), "name": name, "isCollapsed": False, "isPinned": pinned}
            for name, pinned in (("Reading", True), ("Plans", False))]
        for tab in tabs[:8]:
            tab["isPinned"] = True
        for folder, members in zip(folders, (tabs[4:8], tabs[19:LAST_OF_MIXED])):
            for tab in members:
                tab["folderID"] = folder["id"]
        session["spaces"].append({**space, "id": new_id(), "name": "Garden", "folders": [], "tabs": []})
        for other in session["spaces"]:
            if other is not space:
                other["tabs"] = copies(first, [f"{other['name'].lower()}-{number}" for number in range(1, 41)])
                other["selectedTabID"] = other["tabs"][0]["id"]
    return session


def start_with(case: Case, count: int, selected: int, mixed: bool = False) -> None:
    start_saved(case, lambda session: with_tabs(session, count, selected, mixed), name_of(selected))


def replace_session(folder: Path, session: dict) -> None:
    """The app takes over session.json, the file of its first versions, when there is no newer one."""
    for file in folder.glob("workspace.json*"):
        file.unlink()
    (folder / "session.json").write_text(json.dumps(session))


def start_saved(case: Case, change: Callable[[dict], dict], shown: str) -> None:
    """Starts the app with a changed session, whose page `shown` is on screen. Opening many tabs takes minutes."""
    case.browser.start_clean()
    open_tabs(case, [name_of(1)])
    quit_app(case)
    folder = case.browser.data_directories()[0]
    session = json.loads((folder / "workspace.json").read_text())["windows"][0]["session"]
    replace_session(folder, change(session))
    case.browser.launch()
    if not comes_on_screen(case, shown, 20):
        raise BrowserError(f"The app did not start with Page {shown}")
    wait_until(case.browser.has_keyboard, 1.0, 0.1)


class List:
    """What the sidebar's list shows at one moment. The lists of other Spaces lie beside the window's edge."""

    def __init__(self, tree: dict, edge: float):
        area = next((node for node in walk(tree) if node.get("role") == "AXScrollArea"
                     and edge <= node.get("frame", {"x": -1})["x"] < edge + 40
                     and any(child.get("identifier", "").startswith(ROW) for child in walk(node))), None)
        if not area:
            raise BrowserError("The sidebar shows no list of tabs")
        self.frame = area["frame"]
        self.rows = {node.get("label", ""): node["frame"] for node in in_order(
            node for node in walk(area) if node.get("identifier", "").startswith(ROW))}
        self.new_tab = next((node["frame"] for node in walk(area)
                             if node.get("label") == NEW_TAB and "frame" in node), None)

    def row(self, number: int) -> dict | None:
        return next((frame for label, frame in self.rows.items() if f"Page {name_of(number)}" in label), None)

    def shows(self, frame: dict | None, margin: float = 0) -> bool:
        """Whether the frame is in full view. One point is left for rounding."""
        if not frame:
            return False
        top, bottom = self.frame["y"] + margin - 1, self.frame["y"] + self.frame["height"] - margin + 1
        return top <= frame["y"] and frame["y"] + frame["height"] <= bottom

    def visible(self) -> dict[str, float]:
        return {label: frame["y"] for label, frame in self.rows.items() if self.shows(frame)}


def look_at(case: Case) -> List:
    return List(case.desktop.tree(case.browser.pid), case.browser.window()["frame"]["x"])


def turn_until(case: Case, pixels: int, reached: Callable[[List], bool]) -> List:
    """Turns the wheel over the list until that is in view, or until two turns move nothing."""
    shown, still = look_at(case), 0
    for _ in range(MAXIMUM_TURNS):
        if reached(shown) or still == 2:
            break
        case.desktop.scroll(*center(shown.frame), pixels)
        time.sleep(0.3)
        after = look_at(case)
        still = still + 1 if after.visible() == shown.visible() else 0
        shown = after
    return shown


def check_both_ends(case: Case, state: str, last: int) -> None:
    down = turn_until(case, -WHEEL, lambda shown: shown.shows(shown.row(last)))
    case.shoot(f"end-{state}")
    case.check(f"the wheel brings the last tab into full view ({state})", down.shows(down.row(last)),
               {"list": down.frame, "rows": list(down.visible().items())[-3:]})
    up = turn_until(case, WHEEL, lambda shown: shown.shows(shown.new_tab))
    case.shoot(f"start-{state}")
    case.check(f"the wheel brings New tab back into full view ({state})", up.shows(up.new_tab),
               {"list": up.frame, "New tab": up.new_tab})


def check_unmoved(case: Case, check: str, before: List, after: List, closed: str = "") -> None:
    """Rows above the closed one, or all rows, stand where they stood."""
    above = {}
    for label, place in before.visible().items():
        if closed and closed in label:
            break
        above[label] = place
    now = after.visible()
    case.check(check, bool(above) and all(abs(now.get(label, -1e6) - place) <= 1 for label, place in above.items()),
               {"before": above, "after": now})


def moved(before: List, after: List) -> float:
    """How far the list went down. Without a common row it went further than its own height."""
    places = after.rows
    return next((frame["y"] - places[label]["y"] for label, frame in before.rows.items() if label in places),
                before.frame["height"])


def two_fingers(case: Case) -> None:
    """A finger rarely starts in a straight line, and a Space swipe must not take the next gesture along."""
    start_with(case, 120, 1, mixed=True)
    place = center(look_at(case).frame)
    down, glide = [(0, -12)] * 20, [(0, -8)] * 10
    swipe, back = ([(side * 30, 0)] * 10 for side in (-1, 1))
    gestures = {
        "that goes straight down": [(down, glide)],
        "whose first point goes a little to the side": [([(-2, -1), *down], glide)],
        "whose first point goes only to the side": [([(1, 0), *down], glide)],
        "right after a swipe to the next Space and back": [
            (swipe, [(-12, 0)] * 6), (back, [(12, 0)] * 6), (down, glide)],
    }
    for number, (name, moves) in enumerate(gestures.items(), 1):
        before = look_at(case)
        case.desktop.trackpad(*place, *moves)
        time.sleep(1.5)
        after = look_at(case)
        case.shoot(f"gesture-{number}")
        case.check(f"a trackpad gesture {name} moves the list", moved(before, after) >= 100,
                   {"moved": moved(before, after), "rows": list(after.visible().items())[:2]})
    check_place_after_swipes(case, swipe, back)
    check_place_after_far_jump(case)


def check_place_after_swipes(case: Case, *swipes: list[tuple[int, int]]) -> None:
    """The gesture above starts before the list can move on its own. Here nothing follows the swipe back."""
    place = center(look_at(case).frame)
    case.desktop.scroll(*place, -2 * WHEEL)  # The selected tab at the start is out of view.
    time.sleep(1)
    before = look_at(case)
    for swipe in swipes:
        left = look_at(case)
        case.desktop.trackpad(*place, (swipe, []))
        time.sleep(1.5)
        if look_at(case).visible().keys() & left.visible().keys():
            raise BrowserError("The swipe did not go to another Space")
    case.shoot("back-in-the-space")
    check_unmoved(case, "a swipe to the next Space and back leaves the list where it is", before, look_at(case))


def lists_in_tree(case: Case) -> set[str]:
    """The Spaces whose tabs VoiceOver and other programs find, by the names that `with_tabs` gives."""
    labels = [node.get("label", "") for node in walk(case.desktop.tree(case.browser.pid))
              if node.get("identifier", "").startswith(ROW)]
    return {label.split("Page ")[-1].split("-")[0] for label in labels if "Page " in label}


def switch_to(case: Case, space: str) -> None:
    button = case.desktop.find(case.browser.pid, label=f"Switch to {space}")
    if not button:
        raise BrowserError(f"The sidebar has no button for the Space {space}")
    case.desktop.click(*center(button["frame"]))
    time.sleep(1.5)


def check_place_after_far_jump(case: Case) -> None:
    """The list of a Space that is not next to the one in front is not kept, and is built again (twice here)."""
    first = next(node["label"] for node in walk(case.desktop.tree(case.browser.pid))
                 if node.get("label", "").startswith("Switch to "))
    home = first.removeprefix("Switch to ")
    before = look_at(case)
    case.check("only the tabs of the Space in front are in the accessibility tree",
               lists_in_tree(case) == {"tab"}, sorted(lists_in_tree(case)))
    for visit in ("first", "second"):
        switch_to(case, "Garden")
        case.shoot(f"far-space-{visit}")
        if not any("garden" in label for label in look_at(case).visible()):
            raise BrowserError("The click did not go to the far Space")
        switch_to(case, home)
        check_unmoved(case, f"a click on a far Space and back leaves the list where it is ({visit} visit)",
                      before, look_at(case))


def jump_and_turn(count: int, mixed: bool) -> Callable[[Case], None]:
    """Reads the list only at the end: looking at it makes the app build more rows, which can hide the fault."""
    def action(case: Case) -> None:
        far = name_of(count - 5)
        start_with(case, count, count - 5, mixed)
        case.desktop.key("2", "cmd")
        time.sleep(2)
        case.shoot("near-the-start")
        case.desktop.key("tab", "ctrl")
        if not comes_on_screen(case, far):
            raise BrowserError(f"Control-Tab did not show Page {far}")
        time.sleep(1)
        window = case.browser.window()["frame"]
        case.shoot("after-the-jump")
        case.desktop.scroll(window["x"] + 100, window["y"] + window["height"] / 2, -6 * WHEEL)
        time.sleep(1)
        case.shoot("after-the-wheel")
        shown = look_at(case)
        last = LAST_OF_MIXED if mixed else count
        case.check("the wheel brings the last tab into full view after a jump down the list",
                   shown.shows(shown.row(last)), {"list": shown.frame, "rows": list(shown.visible().items())[-3:]})
    return action


def selected_row(case: Case, image: Path, area: dict) -> tuple[float, float]:
    """Top and bottom of the selected tab in the picture: the longest dark stretch beside the icons of the rows.

    Letters are shorter and a row under the pointer is lighter. In the faded edge a part of the row can be missing.
    """
    colours = case.desktop.pixels(image, [(area["x"] + 7, area["y"] + step) for step in range(int(area["height"]))])
    plain = max(colours, key=colours.count)
    stretches, place = [], area["y"]
    for dark, group in groupby(sum(map(abs, map(sub, colour, plain))) > DARK for colour in colours):
        length = len(list(group))
        stretches += [(length, place)] * dark
        place += length
    length, top = max(stretches, default=(0, 0))
    if not ROW_HEIGHT / 2 <= length <= ROW_HEIGHT:
        raise BrowserError("The picture shows no selected tab in the list")
    return top, top + length


def jump(case: Case, area: dict, key: str, number: int) -> float:
    """Selects the first or the last tab with the keyboard. Returns where the picture shows the top of its row."""
    case.desktop.move(*center(case.browser.window()["frame"]))
    case.desktop.key(key, "cmd")
    if not comes_on_screen(case, name_of(number)):
        raise BrowserError(f"Command-{key} did not show Page {name_of(number)}")
    time.sleep(1)
    top, bottom = selected_row(case, case.shoot(f"jump-to-tab-{number}"), area)
    return bottom - ROW_HEIGHT if number == 1 else top


def click_after_jumps(case: Case) -> None:
    """After such a jump a row once reported the place where it stood before (#4143).

    The place of the click comes from the picture, and nothing reads the rows between the jump and the click.
    """
    count = 60
    names = [name_of(number) for number in range(1, count + 1)]
    start_with(case, count, 1)
    area = look_at(case).frame
    jump(case, area, "9", count)
    ends = (("first", "1", 1, 2), ("last", "9", count, -2))
    for end, key, number, rows_away in ends:
        middle = jump(case, area, key, number) + ROW_HEIGHT / 2
        case.desktop.click(area["x"] + area["width"] / 2, middle + rows_away * ROW_STEP)
        check_on_screen(case, f"a click after a jump to the {end} tab shows the page of the clicked row",
                        name_of(number + rows_away), names)
    for end, key, number, _ in ends:
        top = jump(case, area, key, number)
        row = look_at(case).row(number)
        case.check(f"VoiceOver finds the {end} tab where the picture shows it after a jump",
                   row and abs(row["y"] - top) <= 2, {"picture": top, "VoiceOver": row})


def many_tabs(count: int) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        start_with(case, count, count - 20)
        first = look_at(case)
        case.look("started")
        case.check("the selected tab is in full view after the launch, clear of the faded edges",
                   first.shows(first.row(count - 20), FADE), {"list": first.frame, "row": first.row(count - 20)})
        check_both_ends(case, "a tab far down is selected", count)

        end = turn_until(case, -WHEEL, lambda shown: shown.shows(shown.row(count)))
        if not end.shows(end.row(count)):
            raise BrowserError("The last tab cannot be reached, so the next steps cannot use it")
        # Let the list come to its real end first, so that the next picture differs only by the click.
        case.desktop.scroll(*center(end.frame), -WHEEL)
        time.sleep(1)
        end = look_at(case)
        click_tabs(case, name_of(count))
        time.sleep(1)
        check_unmoved(case, "a click on the last tab does not move the list", end, look_at(case))

        turn_until(case, WHEEL, lambda shown: shown.shows(shown.new_tab))
        click_tabs(case, name_of(2))
        case.desktop.key("tab", "ctrl")
        comes_on_screen(case, name_of(count))
        time.sleep(1)
        back = look_at(case)
        case.shoot("selected-with-the-keyboard")
        case.check("Control-Tab to the last tab brings it into full view", back.shows(back.row(count)),
                   {"list": back.frame, "row": back.row(count)})
        check_both_ends(case, "after Control-Tab", count)

        middle = turn_until(case, -WHEEL, lambda shown: shown.shows(shown.row(count // 2), 60))
        closed = name_of(count // 2)
        close_with_mouse(case, closed)
        time.sleep(1)
        case.shoot("closed-a-tab")
        check_unmoved(case, "closing a tab leaves the list where it is", middle, look_at(case), closed)
        check_both_ends(case, "after closing a tab", count)
    return action


def run(browser: Browser, evidence: Evidence) -> None:
    for enabled in (True, False):
        words = "with" if enabled else "without"
        with reduce_motion(browser.desktop, enabled) as changed:
            case = Case(browser, evidence, f"{words} Reduce Motion")
            if case.check("macOS reports the setting", changed):
                run_cases(browser, evidence, {
                    f"a jump down 200 tabs {words} Reduce Motion": jump_and_turn(200, mixed=False),
                    f"a jump down a mixed list {words} Reduce Motion": jump_and_turn(200, mixed=True),
                    f"clicks after a jump {words} Reduce Motion": click_after_jumps,
                    f"trackpad {words} Reduce Motion": two_fingers,
                    f"30 tabs {words} Reduce Motion": many_tabs(30),
                    f"200 tabs {words} Reduce Motion": many_tabs(200)})
            if browser.running():
                quit_app(case)
