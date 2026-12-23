# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Moving tabs, folders and Spaces with the mouse in the overview of Spaces in the Library.

0.3.4 shows the overview, but nothing in it can be moved. The window shows about three cards, so a drag reaches the
others of a long strip only when the strip scrolls by itself.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from pathlib import Path
from statistics import median
import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, require_hosted_runner, wait_until
from evidence import Evidence
from scenarios.long_sidebar import copies, name_of, new_id, start_saved
from steps import Case, app_nodes, run_cases
from tabs import ROW, comes_on_screen, quit_app


HARBOUR, MEADOW, OFFICE = "Harbour", "Meadow", "Office"  # Office belongs to another profile.
FOLDER = "Reading"
IN_FRONT = name_of(5)  # The tab in front looks marked too, so it never moves.
FOOTER = "sidebar-space-footer"
CARD, MARGIN = 280, 16  # How wide a card is, and how far its title stands from its edges.
DROP = 260  # Where a drop goes, below the title of a card.
STRAIGHT = 70  # So far below its title a card has a straight edge, and nothing that is dragged covers it.
CHANGED = 60  # The sum of three colours. A line in the accent colour differs by more from the card.
RAIL, PAGE_SLIVER = 88, 24  # What stands left and right of the strip.
EDGE = 4  # The pointer rests that far inside the strip to make it scroll.
SCROLL_SECONDS = 12  # From one end to the other. It should take about five, and reading the cards takes time too.
MANY_SPACES, MANY_TABS = 30, 100
DIRECTION_MARKS = str.maketrans("", "", "\u2068\u2069")  # They stand around each name in Hebrew.
REFUSED = "Tabs can move only between spaces sharing a profile."
ENGLISH = {"library": "Downloads", "spaces": "Spaces", "title": "Select Space {}, "}
HEBREW = {"library": "הורדות", "spaces": "מרחבים", "title": "בחירת המרחב {}, "}


# The saved session

def space_of(like: dict, name: str, tabs: list[dict]) -> dict:
    return {**like, "id": new_id(), "name": name, "folders": [], "tabs": tabs, "selectedTabID": tabs[0]["id"]}


def three_spaces(session: dict) -> dict:
    """Two Spaces of one profile and one of another. The first has a folder with two tabs under its five others."""
    like = next(item for item in session["spaces"] if item["id"] == session["selectedSpaceID"])
    other = next(item for item in session["spaces"] if item["profileID"] != like["profileID"])
    first = like["tabs"][0]
    harbour = space_of(like, HARBOUR, copies(first, [name_of(number) for number in range(1, 8)]))
    folder = {"id": new_id(), "name": FOLDER, "isCollapsed": False, "isPinned": False}
    harbour["folders"] = [folder]
    for tab in harbour["tabs"][5:]:
        tab["folderID"] = folder["id"]
    harbour["selectedTabID"] = harbour["tabs"][4]["id"]
    session["spaces"] = [harbour, space_of(like, MEADOW, copies(first, ["meadow-1", "meadow-2"])),
                         space_of(other, OFFICE, copies(first, ["office-1"]))]
    session["selectedSpaceID"] = harbour["id"]
    return session


def numbered(number: int) -> str:
    return f"Space {number:02}"


def many_spaces(tabs_in_each: int) -> Callable[[dict], dict]:
    def change(session: dict) -> dict:
        like = next(item for item in session["spaces"] if item["id"] == session["selectedSpaceID"])
        first = like["tabs"][0]
        session["spaces"] = [
            space_of(like, numbered(space), copies(first, [name_of(tab) if space == 1 else f"s{space:02}-{tab}"
                                                           for tab in range(1, tabs_in_each + 1)]))
            for space in range(1, MANY_SPACES + 1)]
        session["selectedSpaceID"] = session["spaces"][0]["id"]
        return session
    return change


# What the overview shows

class Overview:
    """The cards and rows on screen at one moment. The element tree gives the rows no parent that has a name."""

    def __init__(self, nodes: list[dict], texts: dict[str, str] = ENGLISH):
        self.nodes = [node | {"label": node.get("label", "").translate(DIRECTION_MARKS)} for node in nodes
                      if node.get("frame", {}).get("width", 0) > 0
                      and node["frame"]["height"] > 0 and not node.get("identifier", "").startswith(ROW)]
        before, after = texts["title"].split("{}")
        self.titles = {}
        for node in self.nodes:
            label = node.get("label", "")
            if node.get("role") == "AXButton" and label.startswith(before) and after in label:
                self.titles[label.removeprefix(before).split(after)[0]] = node["frame"]

    def order(self) -> list[str]:
        """The Spaces from left to right."""
        return sorted(self.titles, key=lambda name: self.titles[name]["x"])

    def title(self, space: str) -> dict:
        if space not in self.titles:
            raise BrowserError(f"The overview shows no card for {space}")
        return self.titles[space]

    def rows(self, space: str) -> dict[str, dict]:
        """The tabs and folders of the card from top to bottom, with their place."""
        title = self.title(space)
        found = {}
        for node in self.nodes:
            label, (x, y) = node.get("label", ""), center(node["frame"])
            if node.get("role") == "AXButton" and title["x"] <= x <= title["x"] + title["width"] and y > title["y"]:
                if label.startswith("Page ") and "http" in label:
                    found[label.removeprefix("Page ").split(",")[0]] = node
                elif label.endswith(FOLDER):
                    found[FOLDER] = node
        return dict(sorted(found.items(), key=lambda item: item[1]["frame"]["y"]))

    def marked(self, space: str) -> list[str]:
        return [name for name, node in self.rows(space).items()
                if node.get("selected") and name != IN_FRONT]


def left_edge(title: dict, right_to_left: bool = False) -> float:
    """The pencil stands after the title, so the title begins at the margin of the card."""
    return title["x"] + title["width"] + MARGIN - CARD if right_to_left else title["x"] - MARGIN


class Cards(Case):
    """Reads the overview again for each step."""

    texts = ENGLISH
    patience = 10.0  # Seconds until the sidebar and the overview can be read.
    button: dict = {}  # What macOS counted of the last drag. A release that it counted and the app missed is a bug.

    def overview(self) -> Overview:
        return Overview(app_nodes(self), self.texts)

    def in_sight(self) -> list[str]:
        """The Spaces whose title is in the window. The element tree also has a few cards on either side of it."""
        left, right = strip_of(self)
        shown = self.overview()
        return [name for name in shown.order()
                if left <= shown.titles[name]["x"] and shown.titles[name]["x"] + shown.titles[name]["width"] <= right]

    def library_button(self) -> dict | None:
        with contextlib.suppress(subprocess.TimeoutExpired):
            return next((node for node in self.browser.elements(FOOTER)
                         if node.get("label") == self.texts["library"]), None)
        return None

    def open_overview(self) -> float:
        """Returns how many seconds it took until the sidebar could be read."""
        began = time.monotonic()
        footer = wait_until(self.library_button, self.patience, 0.3)
        seconds = round(time.monotonic() - began, 1)
        if not footer:
            raise BrowserError("The sidebar has no button for the Library")
        self.desktop.click(*center(footer["frame"]))
        time.sleep(1.5)
        self.browser.click_control(self.texts["spaces"], self.patience)
        if not wait_until(lambda: self.overview().titles, self.patience, 0.3):
            raise BrowserError("The Library does not show the Spaces")
        time.sleep(1)
        return seconds

    def row(self, space: str, name: str) -> tuple[float, float]:
        rows = self.overview().rows(space)
        if name not in rows:
            raise BrowserError(f"The card of {space} does not show {name}")
        return center(rows[name]["frame"])

    def drop_place(self, space: str, part: float = 0.5) -> tuple[float, float]:
        """A place in the lower part of the card, this far from its left edge to its right one."""
        title = self.overview().title(space)
        return left_edge(title, self.texts is HEBREW) + CARD * part, title["y"] + DROP

    def edges(self, picture: Path, space: str) -> list[list[int]]:
        """The colours just inside the left and the right edge of the card."""
        title = self.overview().title(space)
        left, y = left_edge(title, self.texts is HEBREW), title["y"] + STRAIGHT
        return self.desktop.pixels(picture, [(left + 1, y), (left + CARD - 1, y)])

    def drag_to(self, start: tuple[float, float], space: str, name: str, part: float = 0.5) -> tuple[bool, bool]:
        """Drops on the card. Gives whether its left and its right edge had a line while the button was down."""
        before = self.edges(self.shoot(f"{name}-before"), space)
        held: list[list[int]] = []
        self.button = self.desktop.drag(start, self.drop_place(space, part),
                                        lambda: held.extend(self.edges(self.shoot(f"{name}-held"), space)))
        self.settle()
        self.look(f"{name}-after")
        left, right = (sum(abs(one - other) for one, other in zip(old, new)) > CHANGED
                       for old, new in zip(before, held, strict=True))
        return left, right

    def settle(self) -> None:
        self.desktop.move(*self.outside())
        time.sleep(1.5)

    def outside(self) -> tuple[float, float]:
        """The title bar, where the pointer covers and lights nothing."""
        frame = self.browser.window()["frame"]
        return frame["x"] + frame["width"] / 2, frame["y"] + 6

    def choose(self, title: str) -> None:
        """Clicks an item of the open menu."""
        self.desktop.click(*center(self.menu_item(title)["frame"]))
        time.sleep(0.8)

    def menu_item(self, title: str) -> dict:
        found = wait_until(lambda: next((node for node in app_nodes(self) if node.get("role") == "AXMenuItem"
                                         and node.get("title") == title and "frame" in node), None), 5, 0.3)
        if not found:
            raise BrowserError(f"The menu has no item {title!r}")
        return found


def start_three(case: Cards) -> None:
    start_saved(case, three_spaces, IN_FRONT)
    case.open_overview()
    case.look("overview")
    shown = case.overview()
    case.check("control: the overview shows the three Spaces with their tabs",
               shown.order() == [HARBOUR, MEADOW, OFFICE] and len(shown.rows(HARBOUR)) == 8,
               {"order": shown.order(), "rows": list(shown.rows(HARBOUR))})


def check_moved(case: Cards, what: str, names: list[str], source: str, target: str) -> None:
    """The names have to stand together and in this order on the other card, and no longer on the first one."""
    shown = case.overview()
    left, arrived = list(shown.rows(source)), list(shown.rows(target))
    case.check(what, [name for name in arrived if name in names] == names and not set(names) & set(left),
               {source: left, target: arrived, "button": case.button})


# The cases

def tabs_and_folder(case: Cards) -> None:
    start_three(case)
    lines = case.drag_to(case.row(HARBOUR, name_of(1)), MEADOW, "tab")
    check_moved(case, "a tab goes to the card on which it is dropped", [name_of(1)], HARBOUR, MEADOW)
    case.check("the card under the pointer gets an outline", all(lines), lines)

    case.desktop.command_click(*case.row(HARBOUR, name_of(2)))
    time.sleep(0.5)
    case.look("command-click")
    case.check("Command-click marks a tab and leaves the overview open",
               case.overview().marked(HARBOUR) == [name_of(2)], case.overview().marked(HARBOUR))
    case.desktop.shift_click(*case.row(HARBOUR, name_of(4)))
    time.sleep(0.5)
    case.look("shift-click")
    group = [name_of(number) for number in (2, 3, 4)]
    case.check("Shift-click marks the tabs up to this one", case.overview().marked(HARBOUR) == group,
               case.overview().marked(HARBOUR))
    case.drag_to(case.row(HARBOUR, name_of(3)), MEADOW, "group")
    check_moved(case, "all marked tabs go together and keep their order", group, HARBOUR, MEADOW)

    case.drag_to(case.row(HARBOUR, FOLDER), MEADOW, "folder")
    check_moved(case, "a folder goes with its tabs", [FOLDER, name_of(6), name_of(7)], HARBOUR, MEADOW)


def refused(case: Cards) -> None:
    start_three(case)
    # The third card can end outside the window, and the middle of it can lie where the strip scrolls.
    case.drag_to(case.row(HARBOUR, name_of(1)), OFFICE, "other-profile", part=0.25)
    shown = case.overview()
    case.check("a tab does not go to a Space of another profile",
               name_of(1) in shown.rows(HARBOUR) and name_of(1) not in shown.rows(OFFICE),
               {HARBOUR: list(shown.rows(HARBOUR)), OFFICE: list(shown.rows(OFFICE))})
    case.check("the overview says why", case.browser.element(REFUSED))


def check_space_drag(case: Cards, start: tuple[float, float], how: str, part: float, expected: list[str]) -> None:
    left, right = case.drag_to(start, MEADOW, how, part)
    after = case.overview().order()
    case.check(f"the Space goes where it is dropped ({how})", after == expected, after)
    case.check(f"the line is only on that side of the card ({how})", (left, right) == (part < 0.5, part > 0.5),
               {"left": left, "right": right})


def spaces(case: Cards) -> None:
    start_three(case)
    title = case.overview().title(HARBOUR)
    check_space_drag(case, (title["x"] + 40, center(title)[1]), "by its title", 0.8, [MEADOW, HARBOUR, OFFICE])
    title = case.overview().title(HARBOUR)
    menu = center(case.browser.control(f"Space options for {HARBOUR}")["frame"])
    check_space_drag(case, (center(title)[0], menu[1]), "by its bottom bar", 0.2, [HARBOUR, MEADOW, OFFICE])


def menus(case: Cards) -> None:
    start_three(case)
    case.desktop.right_click(*case.row(HARBOUR, name_of(1)))
    case.shoot("tab-menu")
    case.choose("Move to Space")
    case.look("move-to-space")
    case.choose(MEADOW)
    case.settle()
    case.look("moved-by-menu")
    check_moved(case, "Move to Space in the menu of a tab moves it", [name_of(1)], HARBOUR, MEADOW)

    for item, expected in (("Move right", [MEADOW, HARBOUR, OFFICE]), ("Move left", [HARBOUR, MEADOW, OFFICE])):
        case.browser.click_control(f"Space options for {HARBOUR}")
        time.sleep(0.8)
        case.look(item.lower().replace(" ", "-"))
        ends = {name: case.menu_item(name).get("enabled") for name in ("Move left", "Move right")}
        case.choose(item)
        case.settle()
        shown = case.overview().order()
        case.check(f"{item} moves the Space one place", shown == expected, shown)
        if item == "Move right":
            case.check("the first Space has only the way to the right",
                       ends == {"Move left": False, "Move right": True}, ends)
    case.look("order-after-menus")


def strip_of(case: Cards) -> tuple[float, float]:
    """The left and the right end of the strip. It lies between the buttons of the Library and a little of the page."""
    window = case.browser.window()["frame"]
    return window["x"] + RAIL, window["x"] + window["width"] - PAGE_SLIVER


def drag_past_edge(case: Cards, source: str, name: str, side: str, wanted: str) -> None:
    """Holds a tab at the edge of the strip until the wanted card is in sight, and drops the tab on a card there."""
    before = case.in_sight()
    left, right = strip_of(case)
    edge = right - EDGE if side == "right" else left + EDGE
    start = case.row(source, name)
    seen: dict[str, object] = {}

    def follow(go: Callable[[float, float], None]) -> None:
        began = time.monotonic()
        case.shoot(f"{side}-edge")
        seen["wanted came"] = bool(wait_until(lambda: wanted in case.in_sight(), SCROLL_SECONDS, 0.2))
        seen["seconds"] = round(time.monotonic() - began, 1)
        case.shoot(f"{side}-scrolled")
        go((left + right) / 2, start[1])  # Away from the edge, so that the strip rests.
        time.sleep(0.7)
        cards = {space: left_edge(title) + CARD / 2 for space, title in case.overview().titles.items()}
        target = min(cards, key=lambda space: abs(cards[space] - (left + right) / 2))
        seen["target"] = target
        go(cards[target], start[1])
        case.shoot(f"{side}-held")

    case.desktop.drag_on(start, (edge, start[1]), follow)
    case.settle()
    case.look(f"{side}-dropped")
    case.check(f"the strip scrolls while a tab is held at its {side} edge", seen["wanted came"],
               {**seen, "at first": before, "now": case.in_sight()})
    target = str(seen["target"])
    if target in before:
        case.not_tested(f"the tab goes to a card that was out of sight ({side})", "the strip did not scroll far enough")
        return
    shown = case.overview()
    case.check(f"the tab goes to a card that was out of sight ({side})", name in shown.rows(target),
               {"target": target, "rows": list(shown.rows(target))})


def long_strip(case: Cards) -> None:
    start_saved(case, many_spaces(3), name_of(1))
    case.open_overview()
    case.look("overview")
    drag_past_edge(case, numbered(1), name_of(2), "right", numbered(MANY_SPACES))
    source = case.in_sight()[0]
    drag_past_edge(case, source, next(iter(case.overview().rows(source))), "left", numbered(1))


def summary(answers: list[float]) -> dict[str, float]:
    ordered = sorted(answers)
    return {"answers": len(ordered), "median ms": round(median(ordered), 1),
            "95% ms": round(ordered[int(len(ordered) * 0.95)], 1), "longest ms": round(ordered[-1], 1),
            "over 16 ms": sum(value > 16.7 for value in ordered)}


def many_tabs(case: Cards) -> None:
    """Has no limit: compare the numbers with those of another build in the same run.

    A build without drags in the overview gives a number for the moving pointer too. Its numbers with the button
    down say only what a pointer costs that drags nothing.
    """
    start_saved(case, many_spaces(MANY_TABS), name_of(1))
    case.patience = 90
    seconds = case.open_overview()
    case.check("measured: how long it takes until the sidebar can be read", True, {"seconds": seconds})
    case.look("overview")
    start = case.row(numbered(1), name_of(3))
    places = [case.drop_place(numbered(number)) for number in (1, 2)]
    for how, held in (("the pointer moves over the cards", False), ("a tab is dragged over the cards", True)):
        answers = case.desktop.time_answers(case.browser.pid, start, *places, 10, held)
        case.save(f"{'drag' if held else 'move'}-answers.json", answers)
        case.check(f"measured: how long the app takes to answer while {how}", len(answers) > 100,
                   summary(answers) if answers else "no answers")
    case.settle()
    case.look("afterwards")
    case.check("a tab that is let go on its own card stays there and the overview stays open",
               name_of(3) in case.overview().rows(numbered(1)))


@contextlib.contextmanager
def in_language(case: Cards, language: str, texts: dict[str, str]) -> Iterator[None]:
    """Starts the app again in a language, as the setting of macOS for one app does, and takes the setting back."""
    require_hosted_runner()
    setting = [case.browser.info["CFBundleIdentifier"], "AppleLanguages"]
    quit_app(case)
    subprocess.run(["defaults", "write", *setting, "-array", language], check=True)
    try:
        case.browser.launch()
        if not comes_on_screen(case, IN_FRONT, 20):
            raise BrowserError(f"The app did not start again in the language {language}")
        time.sleep(1)
        case.texts = texts
        yield
    finally:
        subprocess.run(["defaults", "delete", *setting], check=True)


def move_three(case: Cards) -> None:
    """One tab after the other. The first drag after a start and the later ones have to work alike."""
    for number in (1, 2, 3):
        case.drag_to(case.row(HARBOUR, name_of(number)), MEADOW, f"tab-{number}")
        check_moved(case, f"tab {number} of 3 goes to the card on which it is dropped", [name_of(number)],
                    HARBOUR, MEADOW)


def new_start(case: Cards) -> None:
    """The control for Hebrew: the same start and the same drags in English."""
    start_saved(case, three_spaces, IN_FRONT)
    with in_language(case, "en", ENGLISH):
        case.open_overview()
        case.look("overview")
        move_three(case)


def hebrew(case: Cards) -> None:
    start_saved(case, three_spaces, IN_FRONT)
    with in_language(case, "he", HEBREW):
        case.open_overview()
        case.look("overview")
        shown = case.overview().order()
        case.check("the first Space is on the right", shown == [OFFICE, MEADOW, HARBOUR], shown)
        move_three(case)
        title = case.overview().title(HARBOUR)
        start = title["x"] + title["width"] - 40, center(title)[1]
        check_space_drag(case, start, "by its title", 0.2, [OFFICE, HARBOUR, MEADOW])


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "move tabs and a folder": tabs_and_folder,
        "move to another profile": refused,
        "change the order of Spaces": spaces,
        "move with the menus": menus,
        "drag along 30 Spaces": long_strip,
        "move among 3000 tabs": many_tabs,
        "move after a new start": new_start,
        "move in Hebrew": hebrew,
    }, Cards)
