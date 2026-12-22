# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Two browser windows: separate tabs, shortcuts, switching, relaunch and closing (#3974).

Shaar draws both windows, so each question is answered from the element tree of the window it is about.
The cases follow each other and use the same two windows.
"""

from __future__ import annotations

import time
from urllib.parse import urlencode

from browser import Browser, BrowserError
from desktop import center, same_frame, wait_until, walk
from evidence import Evidence
from scenarios.finder_open_with import wait_for_colour
from scenarios.session import RESTORE, kill
from steps import Case, run_cases
from tabs import window_of_tab, window_titles


A, B = "WinA Tab1", "WinB Tab1"  # Each window keeps its first tab in every case.
COLOURS = {"a1": (28, 152, 112), "a2": (24, 128, 156), "a3": (80, 170, 90), "a4": (40, 140, 180),
           "b1": (54, 108, 210), "b2": (142, 64, 188), "b3": (190, 82, 110)}
RESTORED = {"A": (COLOURS["a1"], COLOURS["a2"]), "B": (COLOURS["b1"], COLOURS["b2"])}
# Empty places of the title bar, from the window's top left corner.
TITLE_BAR = ((235, 16), (815, 16))
SAVE_SECONDS = 3  # The app saves its open windows a moment after they change.


class TwoWindows(Case):
    def tabs(self, tab: str) -> list[str]:
        return window_titles(window_of_tab(self.browser, tab))

    def is_front(self, tab: str) -> bool:
        """The app calls the window its main one, and macOS lists a window of this size first."""
        window, front = window_of_tab(self.browser, tab), next(iter(self.browser.large_windows()), None)
        return bool(front and window.get("main") and same_frame(window["frame"], front["frame"], tolerance=6))

    def comes_forward(self, tab: str) -> bool:
        came = bool(wait_until(lambda: self.is_front(tab), 6))
        time.sleep(0.6)
        return came

    def open_tab(self, page: str, title: str, marker: str) -> None:
        colour = ",".join(map(str, COLOURS[page]))
        self.browser.open("/window-tab.html?" + urlencode(
            {"name": page, "title": title, "colour": colour, "marker": marker}), page)

    def click_page(self, page: str, name: str, tab: str) -> None:
        """Both windows can have the same size, so the page is looked for in the window with this tab."""
        x, y = center(window_of_tab(self.browser, tab)["frame"])
        origin, state = self.browser.origin(page, (x, y)), self.site.state(page)
        if not origin or not state:
            raise BrowserError(f"{page} does not answer the mouse")
        x, y = center(state["boxes"][name])
        self.desktop.click(origin[0] + x, origin[1] + y)
        time.sleep(0.3)

    def end(self) -> None:
        self.save("page-events.json", [item for item in self.site.reports
                                       if item["event"] not in ("mousemove", "state")])
        self.site.reports.clear()
        if not self.browser.running():
            self.browser.launch()


def has_both_sets(case: TwoWindows) -> bool:
    """One window has the tabs of A, the other those of B, and neither has one of the other's."""
    def holds(own: str, other: str) -> bool:
        shown = "\n".join(case.tabs(f"{own} Tab1"))
        return f"{own} Tab2" in shown and other not in shown

    return holds("WinA", "WinB") and holds("WinB", "WinA")


def drag_front_window(case: TwoWindows, tab: str, distance: float) -> bool:
    """Drags the window by an empty place of its title bar, so that the other one can be seen beside it."""
    before = window_of_tab(case.browser, tab)["frame"]
    for x, y in TITLE_BAR:
        start = before["x"] + x, before["y"] + y
        case.desktop.drag(start, (start[0] + distance, start[1]))
        time.sleep(0.3)
        if not same_frame(before, window_of_tab(case.browser, tab)["frame"], tolerance=6):
            return True
    return False


def create(case: TwoWindows) -> None:
    before = case.browser.large_windows()
    case.check("control: only one regular browser window exists before Command-N", len(before) == 1, len(before))
    case.open_tab("a1", "WinA Tab1", "albatross")
    case.open_tab("a2", "WinA Tab2", "anchovy")
    case.look("window-a")
    case.desktop.key("n", "cmd")
    if not wait_until(lambda: len(case.browser.large_windows()) == 2, 10):
        raise BrowserError("Command-N did not open a second window")
    time.sleep(1)
    case.open_tab("b1", "WinB Tab1", "barracuda")
    case.open_tab("b2", "WinB Tab2", "bergamot")
    if same_frame(window_of_tab(case.browser, A)["frame"], window_of_tab(case.browser, B)["frame"], tolerance=6):
        drag_front_window(case, B, 140)
    case.look("two-windows")
    windows = [item["id"] for item in case.browser.large_windows()]
    case.check("two regular browser windows exist with distinct window IDs", len(set(windows)) == 2, windows)
    case.check("Window B is in front after Command-N", case.is_front(B))
    case.check("each window has its own separate AX subtree and tab set", has_both_sets(case),
               {"A": case.tabs(A), "B": case.tabs(B)})


def check_new_tab(case: TwoWindows, name: str, used: str, other: str, page: tuple[str, str, str]) -> None:
    """Command-T adds a tab to the window in use only, and Command-W closes it again."""
    before, untouched = case.tabs(used), case.tabs(other)
    case.open_tab(*page)
    after = case.tabs(used)
    case.look("after-command-t")
    case.check(name, len(after) == len(before) + 1 and case.tabs(other) == untouched,
               {"before": before, "after": after, "other window": case.tabs(other)})
    case.desktop.key("w", "cmd")
    wait_until(lambda: case.tabs(used) == before, 6)
    time.sleep(0.6)


def shortcuts(case: TwoWindows) -> None:
    case.click_page("b2", "typing-box", B)
    started = time.monotonic()
    case.desktop.type("only-in-b")
    arrived = wait_until(lambda: any(item["data"].get("value") == "only-in-b"
                                     for item in case.site.events("b2", "typed", since=started)), 5)
    leaked = [event for event in ("typed", "keydown") if case.site.events("a2", event, since=started)]
    case.check("typing reaches the key window B", arrived)
    case.check("typing does not leak into background window A", not leaked, leaked)

    tabs = {"A": case.tabs(A), "B": case.tabs(B)}
    check_new_tab(case, "Command-T adds a tab strictly to key window B", B, A, ("b3", "WinB Extra", "bison"))
    now = {"A": case.tabs(A), "B": case.tabs(B)}
    case.check("Command-W closes a tab strictly in key window B", now == tabs, {"before": tabs, "after": now})

    case.click_page("b2", "heading", B)
    case.desktop.key("f", "cmd")
    time.sleep(1)
    case.desktop.type("bergamot")
    time.sleep(1.2)
    case.look("after-command-f")
    fields = {name: [node.get("value") for node in walk(window_of_tab(case.browser, tab))
                     if node.get("role") == "AXTextField" and node.get("label") == "Find in page"]
              for name, tab in (("A", A), ("B", B))}
    found = any("1 of 1" in (node.get("value"), node.get("title"), node.get("label"))
                for node in walk(window_of_tab(case.browser, B)))
    case.check("Command-F opens the find bar strictly in key window B", fields["B"] and not fields["A"], fields)
    case.check("Command-F finds text inside key window B", fields["B"] == ["bergamot"] and found,
               {"fields": fields, "1 of 1": found})
    case.desktop.key("escape")
    time.sleep(0.5)
    case.check("Window B remains frontmost after shortcuts", case.is_front(B))


def is_inside(frame: dict, x: float, y: float) -> bool:
    return frame["x"] <= x <= frame["x"] + frame["width"] and frame["y"] <= y <= frame["y"] + frame["height"]


def uncovered_place(case: TwoWindows, tab: str, other: str) -> tuple[float, float] | None:
    """A place of the window below its toolbar, on the visible screen and not under the other window."""
    frame, cover = (window_of_tab(case.browser, name)["frame"] for name in (tab, other))
    area = case.desktop.visible_area()
    left, right = max(frame["x"], area["x"]) + 20, min(frame["x"] + frame["width"], area["x"] + area["width"]) - 20
    top, bottom = max(frame["y"] + 80, area["y"]), min(frame["y"] + frame["height"], area["y"] + area["height"]) - 30
    if left >= right or top >= bottom:
        return None
    parts = (0, 0.25, 0.5, 0.75, 1)
    places = ((left + (right - left) * across, top + (bottom - top) * down) for down in parts for across in parts)
    return next((place for place in places if not is_inside(cover, *place)), None)


def switch_by_click(case: TwoWindows, letter: str, name: str, tab: str, other: str) -> bool:
    place = uncovered_place(case, tab, other)
    if not place:
        case.check(f"an uncovered region of Window {letter} is clickable", False, "no part of it is in view")
        return False
    case.desktop.click(*place)
    came = case.comes_forward(tab)
    case.look(f"clicked-{letter}")
    return case.check(name, came, place)


def address_field_window(case: TwoWindows) -> list[str]:
    """In which of the two windows Command-L opens the address field."""
    case.desktop.key("l", "cmd")
    if not wait_until(lambda: case.browser.element("command-search"), 4):
        return []
    found = [name for name, tab in (("A", A), ("B", B)) if any(
        node.get("identifier") == "command-search" for node in walk(window_of_tab(case.browser, tab)))]
    case.browser.close_address_field()
    return found


def switching(case: TwoWindows) -> None:
    case.desktop.key("`", "cmd")
    switched = case.comes_forward(A)
    case.look("after-command-backtick")
    case.check("Command-Backtick switches focus to Window A", switched)
    check_new_tab(case, "after Command-Backtick, Command-T adds a tab strictly to Window A", A, B,
                  ("a3", "WinA Extra", "avocado"))
    if not uncovered_place(case, B, A):
        moved = drag_front_window(case, A, -140)
        case.check("overlapping front window can be repositioned to expose Window B",
                   moved and uncovered_place(case, B, A))
    if not switch_by_click(case, "B", "a real mouse click on Window B brings Window B to front", B, A):
        return
    if switch_by_click(case, "A", "a real mouse click on Window A brings Window A back to front", A, B):
        shown = address_field_window(case)
        case.check("after clicking Window A, keyboard focus is in Window A", shown == ["A"] and case.is_front(A), shown)


def check_restored(case: TwoWindows, how: str, old: int) -> None:
    """Both windows return with their own tabs, and each one really draws its page."""
    wait_until(lambda: len(case.browser.large_windows()) >= 2, 15)
    time.sleep(3)
    case.look(f"after-{how}")
    windows = [item["id"] for item in case.browser.large_windows()]
    case.check(f"{how} relaunch restores two regular windows", len(windows) == 2 and case.browser.pid != old, windows)
    case.check(f"{how} relaunch preserves separate tab sets in Window A and Window B", has_both_sets(case),
               {"A": case.tabs(A), "B": case.tabs(B)})
    drawn = {}
    for _ in RESTORED:
        letter = next((letter for letter, tab in (("A", A), ("B", B)) if case.is_front(tab)), None)
        if letter:
            drawn[letter] = wait_for_colour(case, RESTORED[letter], f"{how}-window-{letter}", 8)
        case.desktop.key("`", "cmd")
        time.sleep(1)
    for letter in RESTORED:
        case.check(f"{how}: restored Window {letter} renders its tab colour", drawn.get(letter, (False, []))[0], drawn)


def relaunch(case: TwoWindows) -> None:
    time.sleep(SAVE_SECONDS)
    old = case.browser.pid
    stopped = case.browser.quit()
    if not stopped:
        case.browser.stop()
    case.check("Command-Q quits cleanly with two windows open", stopped)
    case.browser.launch()
    check_restored(case, "Command-Q", old)
    case.check("Command-Q relaunch shows no Restore Session offer", not case.browser.element(RESTORE))
    time.sleep(SAVE_SECONDS)
    old = kill(case.browser)
    case.check("SIGKILL ends the process with two windows open", not case.browser.running(), old)
    case.browser.launch()
    check_restored(case, "SIGKILL", old)


def close_one(case: TwoWindows) -> None:
    if not case.is_front(B):
        case.desktop.key("`", "cmd")
        if not case.comes_forward(B):
            raise BrowserError("Window B did not come forward")
    case.look("before-closing")
    case.desktop.key("w", "cmd+shift")
    left = wait_until(lambda: len(case.browser.large_windows()) == 1, 8)
    time.sleep(1)
    case.look("after-closing")
    tabs = case.tabs(A)
    case.check("Command-Shift-W closes Window B and leaves exactly one window", left, len(case.browser.large_windows()))
    case.check("Window A retains its tabs and none of Window B's tabs",
               any("WinA Tab2" in title for title in tabs) and not any("WinB" in title for title in tabs), tabs)
    case.check("Window A receives keyboard shortcuts without clicking after Window B closes",
               case.browser.address_field_opens())
    case.open_tab("a4", "WinA After Close", "almond")
    now = case.tabs(A)
    case.shoot("new-tab")
    case.check("Command-T opens a new tab in Window A after Window B closes",
               len(now) == len(tabs) + 1 and any("WinA After Close" in title for title in now), now)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "two browser windows with separate tabs": create,
        "shortcuts and typing route strictly to the key window": shortcuts,
        "switching windows with Command-Backtick and mouse click": switching,
        "relaunch restores both windows": relaunch,
        "closing one window preserves and focuses the other": close_one}, TwoWindows)
