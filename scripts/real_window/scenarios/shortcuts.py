# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Every shortcut of the app as a real key press, from the page and from the address field, with a
US keyboard layout. Each action must happen exactly once. `shortcuts_hebrew` repeats it in Hebrew."""

from __future__ import annotations

from collections.abc import Callable
from dataclasses import dataclass
import re
import socket
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, wait_until, walk
from evidence import Evidence
from keyboard import US, input_source, pasteboard, press, write_pasteboard
from view import View, changes


PAGES = [f"p{number}" for number in range(1, 10)]
HOME = "p5"
PAGE, ADDRESS = "page", "address field"
FILE_PANEL = "CancelButton"  # macOS gives this identifier to Cancel in its open and save panels.
SETTLE_SECONDS = 0.7  # Long enough for a second, unwanted action to show.


@dataclass(frozen=True)
class Shortcut:
    """One key press and what it must change.

    `measure` reads the screen, and `once` compares the value from before with the one afterwards.
    `once` must be false for an unchanged value, so a press that does nothing can never pass.
    """

    name: str
    keys: str
    measure: Callable[[Bench, View], object]
    once: Callable[[object, object], bool]
    prepare: Callable[[Bench], None] | None = None
    # What the app is written to do while the address field is open: run the action, or ignore the key.
    ignored_in_address: bool = False
    # Why the case does not exist in the address field.
    no_address: str = ""
    # A second press must undo the first.
    toggles: bool = False


class Bench:
    """Nine tabs, with the fifth one in front and in the middle of its own history."""

    def __init__(self, browser: Browser, evidence: Evidence, case: str, place: str):
        self.browser, self.evidence, self.case, self.place = browser, evidence, case, place
        self.desktop, self.site = browser.desktop, browser.site
        self.count = 0
        self.origins: dict[tuple, tuple[float, float]] = {}
        self.silent = socket.create_server(("127.0.0.1", 0), backlog=64)  # Accepts and never answers.

    # Reading

    def view(self) -> View:
        return View.of(self.browser)

    def state(self, page: str) -> dict:
        return self.view().pages.get(page) or {}

    def loads(self, page: str) -> int:
        return len(self.site.events(page, "load"))

    def all_windows(self, owner: str) -> int:
        return sum(owner in item["owner"] for item in self.desktop.windows())

    def shoot(self, name: str) -> None:
        self.count += 1
        self.desktop.screenshot(self.evidence.path(self.case, f"{self.count:03} {re.sub('[^A-Za-z0-9 +-]', '', name)}.png"))

    # Acting

    def press(self, keys: str) -> None:
        press(self.desktop, keys)

    def click_page(self, name: str, page: str = "") -> None:
        """Clicks an element of the page in front. The page's place in its window does not move."""
        view = self.view()
        page = page or (HOME if HOME in view.visible else next(iter(view.visible), ""))
        if not view.windows or page not in view.pages:
            raise BrowserError("No test page is visible")
        window = view.windows[0]
        key = (*window["frame"].values(), view.pages[page]["innerWidth"])
        if key not in self.origins:
            origin = self.browser.origin(page, center(window["frame"]))
            if not origin:
                raise BrowserError(f"The mouse does not reach {page}")
            self.origins[key] = origin
        box, origin = view.pages[page]["boxes"][name], self.origins[key]
        self.desktop.click(origin[0] + box["x"] + box["width"] / 2, origin[1] + box["y"] + box["height"] / 2)
        time.sleep(0.15)

    def focus_page(self, page: str = "") -> None:
        self.click_page("field", page)
        if not wait_until(lambda: any(state.get("active") == "field" and state["focused"]
                                      for state in self.view().pages.values()), 3):
            raise BrowserError("The page did not take the keyboard")

    def focus_editor(self, name: str = "field") -> None:
        """An empty field with the keyboard, in the page or in the address field."""
        if self.place == ADDRESS:
            self.open_address()
        else:
            self.focus_page()
            self.click_page(name)
        self.press("cmd+a")
        self.press("delete")

    def open_address(self, keys: str = "cmd+l") -> None:
        self.press(keys)
        if not wait_until(lambda: self.view().address_field() is not None, 5):
            raise BrowserError("The address field did not open")
        time.sleep(0.3)

    def open_tab(self, page: str, extra: str = "") -> None:
        self.browser.enter_address(f"{self.site.origin}/keys.html?name={page}{extra}")
        if not wait_until(lambda: page in self.view().visible, 20):
            raise BrowserError(f"{page} did not open")
        time.sleep(0.4)

    def open_home(self) -> None:
        """The home page after step 2 of 4, so it can go back and forward."""
        self.open_tab(HOME, "&worker=1")
        for _ in range(4):
            self.click_page("next")
        for _ in range(2):
            self.browser.click_control("browser.chrome.back")
            time.sleep(0.3)
        if not wait_until(lambda: self.state(HOME).get("step") == 2, 3):
            raise BrowserError(f"The history is at step {self.state(HOME).get('step')}, not at 2")

    def open_window(self, page: str) -> None:
        count = len(self.view().windows)
        self.press("cmd+n")
        if not wait_until(lambda: len(self.view().windows) == count + 1, 8):
            raise BrowserError("No second window")
        time.sleep(0.8)
        self.open_tab(page)

    def close_window(self, frame: dict) -> None:
        """Clicks the red button of the window with this frame."""
        for window in self.view().tree.get("children", []):
            button = next((node for node in walk(window) if node.get("subrole") == "AXCloseButton"), None)
            if window.get("role") == "AXWindow" and window.get("frame") == frame and button:
                self.desktop.click(*center(button["frame"]))
                time.sleep(0.6)
                return

    def dismiss_alert(self) -> str:
        """Closes an alert of the app itself and returns its text."""
        for window in self.view().tree.get("children", []):
            nodes = list(walk(window))
            button = next((node for node in nodes if node.get("title") == "OK" and "frame" in node), None)
            if window.get("subrole") == "AXDialog" and button:
                self.desktop.click(*center(button["frame"]))
                time.sleep(0.8)
                return " ".join(node["value"] for node in nodes if node.get("role") == "AXStaticText" and "value" in node)
        return ""

    def stop_app(self) -> None:
        if not self.browser.running():
            return
        while self.dismiss_alert():
            pass
        self.browser.bring_to_front()
        if not self.browser.quit():
            raise BrowserError("The app did not quit")

    def build(self) -> None:
        """A new profile with the nine tabs."""
        self.stop_app()
        self.browser.reset_profile()
        self.browser.launch()
        self.browser.skip_first_run()
        self.site.reports.clear()
        for page in PAGES:
            self.open_home() if page == HOME else self.open_tab(page)
        self.browser.click_control(HOME)
        wait_until(lambda: self.view().visible == [HOME], 5)
        self.home = self.resting()

    def resting(self) -> dict:
        view = self.view()
        state = view.pages.get(HOME) or {}
        return {"windows": len(view.windows), "visible": view.visible, "open sheets": view.sheets(),
                "file panel": view.shows(FILE_PANEL), "tabs": view.tabs,
                "popover": any(node.get("role") == "AXPopover" for node in view.nodes), "address field": view.address_field() is not None, "find bar": view.shows("Find in page"),
                "size": [state.get("innerWidth"), state.get("innerHeight")], "step": state.get("step")}

    def rest(self) -> None:
        """Back to the state that `build` made, with ordinary clicks and the Escape key."""
        if not self.browser.running():
            self.browser.launch()
        self.desktop.dismiss_system_prompt()
        self.browser.bring_to_front()
        for _ in range(3):
            if self.resting() == self.home or self.put_back() == self.home:
                return
        print(f"REBUILD    {self.case}: {self.resting()} instead of {self.home}", flush=True)
        self.build()

    def put_back(self) -> dict:
        self.desktop.dismiss_system_prompt()
        self.dismiss_alert()
        view = self.view()
        if not view.windows:
            subprocess.run(["open", "-a", self.browser.app], check=True)
            wait_until(lambda: self.view().windows, 8)
            time.sleep(0.5)
            view = self.view()
        if view.address_field() is not None or view.sheets() or view.shows(FILE_PANEL) or len(view.windows) > 1 \
                or any(node.get("role") == "AXPopover" for node in view.nodes):
            self.press("escape")
            time.sleep(0.5)
            view = self.view()
        if view.shows("Find in page"):
            self.browser.click_control("Done")
        largest = self.browser.window()
        for item in view.windows:
            if largest and item["id"] != largest["id"]:
                self.close_window(item["frame"])
        if len(view.visible) > 1 and view.shows("Pane options"):
            self.browser.click_control("Pane options")
            self.browser.click_control("Separate from Split")
            time.sleep(0.5)
        if view.contains("Work, Profile"):
            self.browser.click_control("Switch to Personal")
            time.sleep(0.8)
        for extra in [name for name in self.view().tabs if name not in PAGES]:
            self.browser.click_control(extra)
            self.press("cmd+w")
            time.sleep(0.5)
        view = self.view()
        if HOME not in view.tabs:
            self.open_home()
        elif view.visible != [HOME]:
            self.browser.click_control(HOME)
            wait_until(lambda: self.view().visible == [HOME], 4)
        step = self.state(HOME).get("step", 2)
        if step != 2:
            self.browser.click_control("browser.chrome.forward" if step < 2 else "browser.chrome.back")
        if self.state(HOME).get("innerWidth") != self.home["size"][0]:
            self.press("cmd+0")
        time.sleep(0.4)
        return self.resting()


# Comparisons


def one_more(before, after) -> bool:
    return after == before + 1


def one_less(before, after) -> bool:
    return after == before - 1


def becomes(value) -> Callable[[object, object], bool]:
    return lambda before, after: before != value and after == value


def ratio(low: float, high: float) -> Callable[[float, float], bool]:
    return lambda before, after: bool(before and after and low < before / after < high)


# Measurements


def windows(bench: Bench, view: View) -> int:
    return len(view.windows)


def sheet(text: str) -> Callable[[Bench, View], int]:
    return lambda bench, view: view.sheets(text)


def visible(bench: Bench, view: View) -> str:
    return " ".join(view.visible)


def width(bench: Bench, view: View) -> int:
    return (view.pages.get(HOME) or {}).get("innerWidth", 0)


def page_size(bench: Bench, view: View) -> list:
    state = view.pages.get(HOME) or {}
    return [state.get("innerWidth"), state.get("innerHeight")]


def typed_text(bench: Bench, view: View) -> str:
    """What the field with the keyboard holds."""
    address = view.address_field()
    return address if address is not None else (view.pages.get(HOME) or {}).get("field", "")


def rich_text(bench: Bench, view: View) -> str:
    address = view.address_field()
    return address if address is not None else (view.pages.get(HOME) or {}).get("rich", "")


def find_status(bench: Bench, view: View) -> str:
    return next((text for text in sorted(view.words()) if re.fullmatch(r"\d+ of \d+", text)), "")


def front_window(bench: Bench, view: View) -> int:
    return view.windows[0]["id"] if view.windows else 0


def space(bench: Bench, view: View) -> str:
    return (view.contains(", Profile:") or "").split(",")[0]


def step(bench: Bench, view: View) -> int:
    return (view.pages.get(HOME) or {}).get("step", -1)


def copied(bench: Bench, view: View) -> list:
    state = pasteboard(bench.desktop)
    return [state["changeCount"], state["text"][:200]]


def copied_once(part: str) -> Callable[[list, list], bool]:
    return lambda before, after: after[0] > before[0] and part in after[1]


# Preparations. Each one ends with the keyboard in the page.


def with_text(bench: Bench) -> None:
    """Two separate edits, so that one undo and two undos leave different text."""
    bench.focus_editor()
    bench.desktop.type("one")
    write_pasteboard(bench.desktop, " two")
    bench.press("cmd+v")


def with_selection(bench: Bench) -> None:
    with_text(bench)
    bench.press("cmd+a")


def with_empty_field(bench: Bench) -> None:
    bench.focus_editor()
    write_pasteboard(bench.desktop, "Z9")


def with_empty_rich_field(bench: Bench) -> None:
    bench.focus_editor("rich")
    write_pasteboard(bench.desktop, "Z9", "<b>Z9</b>")


def with_find(bench: Bench) -> None:
    bench.press("cmd+f")
    if not wait_until(lambda: bench.view().shows("Find in page"), 5):
        raise BrowserError("The find bar did not open")
    time.sleep(0.4)
    # Whether Command-F moves the keyboard here is its own case; this one needs matches.
    bench.browser.click_control("Find in page")
    bench.desktop.type("needle")
    if not wait_until(lambda: find_status(bench, bench.view()), 5):
        raise BrowserError("The find bar shows no count")
    bench.focus_page()


def with_second_window(bench: Bench) -> None:
    bench.open_window("w2")
    bench.focus_page("w2")


def with_closed_tab(bench: Bench) -> None:
    bench.open_tab("gone")
    bench.press("cmd+w")
    if not wait_until(lambda: "gone" not in bench.view().tabs, 5):
        raise BrowserError("The tab did not close")
    bench.browser.click_control(HOME)
    time.sleep(0.4)
    bench.focus_page()


def with_spare_tab(bench: Bench) -> None:
    bench.open_tab(f"spare{bench.count}")
    bench.focus_page()


def with_loading_page(bench: Bench) -> None:
    bench.open_tab("hang", f"&hang={bench.silent.getsockname()[1]}")
    bench.focus_page()


def with_zoom(bench: Bench) -> None:
    for _ in range(2):
        bench.press("cmd+=")
        time.sleep(0.3)
    bench.focus_page()


def with_finder(bench: Bench) -> None:
    subprocess.run(["open", tempfile.mkdtemp()], check=True)
    wait_until(lambda: finder_windows(bench, bench.view())[0], 8)
    time.sleep(0.5)
    subprocess.run(["open", "-a", bench.browser.app], check=True)
    time.sleep(1)
    bench.focus_page()


def finder_windows(bench: Bench, view: View) -> list[int]:
    finder = sum(item["owner"] == "Finder" and item["layer"] == 0 and item["frame"]["y"] > 0
                 for item in bench.desktop.windows())
    return [finder, len(view.windows)]


def in_work(bench: Bench) -> None:
    bench.browser.click_control("Switch to Work")
    wait_until(lambda: space(bench, bench.view()) == "Work", 4)
    time.sleep(0.5)


def with_locked_element(bench: Bench) -> None:
    bench.press("cmd+alt+c")
    if not wait_until(lambda: bench.view().shows("Inspector"), 6):
        raise BrowserError("The inspector did not open")
    time.sleep(0.8)
    bench.click_page("words")
    time.sleep(1)


def at(page: str) -> Callable[[Bench], None]:
    def select(bench: Bench) -> None:
        bench.browser.click_control(page)
        wait_until(lambda: bench.view().visible == [page], 4)
        bench.focus_page()
    return select


NO_PAGE = "the case has no page in front"
CLOSES_FIND = "opening the address field closes the find bar"
EDITING = [
    Shortcut("Undo", "cmd+z", typed_text, lambda before, after: before == "one two" and after == "one", with_text),
    Shortcut("Cut", "cmd+x", lambda bench, view: [typed_text(bench, view), *copied(bench, view)],
             lambda before, after: after[0] == "" and after[2] == "one two", with_selection),
    Shortcut("Copy", "cmd+c", copied, lambda before, after: before[1] != after[1] == "one two", with_selection),
    Shortcut("Paste", "cmd+v", typed_text, becomes("Z9"), with_empty_field),
    Shortcut("Paste and Match Style", "cmd+alt+shift+v", rich_text, becomes("Z9"), with_empty_rich_field),
]
SHORTCUTS = [
    Shortcut("Settings…", "cmd+,", lambda bench, view: view.titled("Settings"), becomes(1)),
    Shortcut("Hide Shaar", "cmd+h", lambda bench, view: [view.running, len(view.windows)],
             lambda before, after: before[1] > 0 and after == [True, 0]),
    Shortcut("Hide Others", "cmd+alt+h", finder_windows,
             lambda before, after: before[0] > 0 and after == [0, before[1]], with_finder),
    Shortcut("New Private Window", "cmd+shift+n",
             lambda bench, view: [len(view.windows), view.shows("browser.private.marker")],
             lambda before, after: after == [before[0] + 1, True]),
    Shortcut("New Mini Window", "cmd+alt+n", lambda bench, view: view.titled("Mini window"), becomes(1)),
    Shortcut("New Window", "cmd+n", windows, one_more),
    Shortcut("Open File…", "cmd+o", lambda bench, view: view.shows(FILE_PANEL), becomes(True)),
    Shortcut("New tab", "cmd+t", lambda bench, view: view.address_field(), becomes("")),
    Shortcut("Search or enter address", "cmd+l", lambda bench, view: view.address_field() or "",
             lambda before, after: not before and f"name={HOME}" in after),
    Shortcut("Search or enter address (other keys)", "cmd+alt+f", lambda bench, view: view.address_field() or "",
             lambda before, after: not before and f"name={HOME}" in after),
    Shortcut("Save Page As…", "cmd+ctrl+s", lambda bench, view: view.sheets(), one_more, ignored_in_address=True),
    Shortcut("Print…", "cmd+p", lambda bench, view: len(view.windows) + view.sheets(),
             lambda before, after: after > before, ignored_in_address=True),
    Shortcut("Downloads", "cmd+shift+j", sheet("Downloads"), one_more),
    Shortcut("Close tab", "cmd+w", lambda bench, view: view.tabs,
             lambda before, after: after == [name for name in before if not name.startswith("spare")]
             and len(after) == len(before) - 1, with_spare_tab, ignored_in_address=True),
    Shortcut("Close window", "cmd+shift+w", windows, one_less, with_second_window),
    Shortcut("Find in Page…", "cmd+f",
             lambda bench, view: bool(view.node("Find in page") and view.node("Find in page").get("focused")),
             becomes(True)),
    Shortcut("Find Next", "cmd+g", find_status, lambda before, after: (before, after) == ("1 of 5", "2 of 5"),
             with_find, no_address=CLOSES_FIND),
    Shortcut("Find Previous", "cmd+shift+g", find_status,
             lambda before, after: (before, after) == ("1 of 5", "5 of 5"), with_find, no_address=CLOSES_FIND),
    Shortcut("Toggle sidebar", "cmd+s", width, ratio(0.7, 0.95), toggles=True),
    Shortcut("Reload", "cmd+r", lambda bench, view: bench.loads(HOME), one_more, ignored_in_address=True),
    Shortcut("Hard Reload", "cmd+shift+r",
             lambda bench, view: [bench.loads(HOME), (view.pages.get(HOME) or {}).get("worker")],
             lambda before, after: before[1] is True and after == [before[0] + 1, False], ignored_in_address=True),
    Shortcut("Stop Loading", "cmd+.", lambda bench, view: view.shows("browser.chrome.stop"), becomes(False),
             with_loading_page),
    Shortcut("Zoom In", "cmd+=", width, ratio(1.07, 1.13)),
    Shortcut("Zoom In (other keys)", "cmd+shift+=", width, ratio(1.07, 1.13)),
    Shortcut("Zoom Out", "cmd+-", width, ratio(0.87, 0.93)),
    Shortcut("Actual Size", "cmd+0", lambda bench, view: [width(bench, view), bench.home["size"][0]],
             lambda before, after: before[0] < before[1] == after[0], with_zoom),
    Shortcut("Developer Tools", "cmd+alt+i", page_size, lambda before, after: None not in after and after != before,
             ignored_in_address=True, toggles=True),
    Shortcut("Developer Tools (F12)", "f12", page_size, lambda before, after: None not in after and after != before,
             ignored_in_address=True, toggles=True),
    Shortcut("Developer Tools (Chromium keys)", "cmd+alt+shift+i", page_size,
             lambda before, after: None not in after and after != before, ignored_in_address=True, toggles=True),
    Shortcut("Inspect Element", "cmd+alt+c", lambda bench, view: view.shows("Inspector"), becomes(True),
             ignored_in_address=True, toggles=True),
    Shortcut("Open source", "cmd+alt+o",
             lambda bench, view: view.shows("Source location is not exposed for this element."), becomes(True),
             with_locked_element, no_address="the element is chosen in the page"),
    Shortcut("Copy for agent", "cmd+alt+shift+a", copied, copied_once("needle"), with_locked_element,
             no_address="the element is chosen in the page"),
    Shortcut("Copy for AI", "cmd+alt+shift+c", copied, copied_once("needle"), with_locked_element,
             no_address="the element is chosen in the page"),
    Shortcut("Enter Full Screen", "cmd+ctrl+f",
             lambda bench, view: any(item["frame"] == bench.desktop.screen() for item in view.windows), becomes(True),
             toggles=True),
    Shortcut("New space…", "cmd+shift+s", sheet("Create"), one_more),
    Shortcut("Edit current space…", "cmd+alt+s", sheet("Space name"), one_more),
    Shortcut("Next space", "ctrl+alt+]", space, becomes("Work")),
    Shortcut("Previous space", "ctrl+alt+[", space, becomes("Work")),
    Shortcut("Space 2", "ctrl+2", space, becomes("Work")),
    Shortcut("Space 1", "ctrl+1", space, becomes("Personal"), in_work, no_address=NO_PAGE),
    Shortcut("Copy URL", "cmd+shift+c", copied, copied_once(f"name={HOME}"), ignored_in_address=True),
    Shortcut("Split View", "ctrl+shift+=", lambda bench, view: len(view.visible), one_more),
    Shortcut("Add to Favorites", "cmd+alt+k", lambda bench, view: view.tabs,
             lambda before, after: len(after) == len(before) - 1 and not any(name.startswith("spare") for name in after),
             with_spare_tab, ignored_in_address=True),
    Shortcut("New Folder", "cmd+ctrl+n", sheet("Folder name"), one_more),
    Shortcut("Reopen last closed tab", "cmd+shift+t", lambda bench, view: view.tabs.count("gone"), one_more,
             with_closed_tab),
    Shortcut("Back", "cmd+[", step, one_less),
    Shortcut("Forward", "cmd+]", step, one_more),
    Shortcut("Recently closed…", "cmd+alt+y", sheet("Recently Closed"), one_more),
    Shortcut("Show All History", "cmd+y", sheet("History"), one_more),
    Shortcut("Clear History…", "cmd+shift+delete", lambda bench, view: view.titled("Settings"), becomes(1)),
    Shortcut("Bookmark this page", "cmd+d", sheet("Bookmark address"), one_more),
    Shortcut("Bookmarks…", "cmd+alt+b", sheet("Bookmarks"), one_more),
    Shortcut("Manage Extensions…", "cmd+shift+e", lambda bench, view: view.shows("Add Extensions…"), becomes(True)),
    Shortcut("Next Window", "cmd+`", front_window, lambda before, after: after not in (0, before), with_second_window),
    Shortcut("Previous Window", "cmd+shift+`", front_window, lambda before, after: after not in (0, before),
             with_second_window),
    Shortcut("Minimize", "cmd+m", windows, one_less),
    Shortcut("Zoom", "cmd+ctrl+m", lambda bench, view: [item["frame"] for item in view.windows],
             lambda before, after: len(after) == len(before) and after != before),
    Shortcut("Shaar Support", "cmd+shift+/", lambda bench, view: len(view.tabs), one_more),
    Shortcut("Next tab (Control-Tab)", "ctrl+tab", visible, becomes("p6")),
    Shortcut("Previous tab (Control-Shift-Tab)", "ctrl+shift+tab", visible, becomes("p4")),
    Shortcut("Next tab (arrow)", "cmd+alt+right", visible, becomes("p6")),
    Shortcut("Previous tab (arrow)", "cmd+alt+left", visible, becomes("p4")),
    Shortcut("Next tab (bracket)", "cmd+shift+]", visible, becomes("p6")),
    Shortcut("Previous tab (bracket)", "cmd+shift+[", visible, becomes("p4")),
    *[Shortcut(f"Tab {number}", f"cmd+{number}", visible, becomes(f"p{number}"), at("p8") if number == 5 else None)
      for number in range(1, 9)],
    Shortcut("Last tab", "cmd+9", lambda bench, view: view.visible == [view.tabs[-1]] if view.tabs else None,
             becomes(True)),
    Shortcut("Emoji & Symbols", "fn+e",
             lambda bench, view: sorted({item["owner"] for item in bench.desktop.windows()}),
             lambda before, after: len(after) > len(before)),
    Shortcut("Quit Shaar", "cmd+q", lambda bench, view: view.running, becomes(False)),
]
# Pressing one of these twice must be told apart from pressing it once.
TWICE = ("cmd+n", "cmd+[", "cmd+v", "cmd+z", "cmd+r", "cmd+g", "cmd+s", "cmd+=", "cmd+alt+right", "cmd+w")


def get_ready(bench: Bench, item: Shortcut) -> View:
    """The state right before the key press."""
    bench.rest()
    if item.prepare:
        item.prepare(bench)
    else:
        bench.focus_page()
    if bench.place == ADDRESS and item not in EDITING:
        bench.open_address("cmd+t" if item.name.startswith("Search or enter") else "cmd+l")
    return bench.view()


def run_shortcut(bench: Bench, item: Shortcut, name: str) -> None:
    def check(passed: bool, detail: str) -> bool:
        return bench.evidence.check(bench.case, name, passed, detail)

    before = get_ready(bench, item)
    value = item.measure(bench, before)
    started = time.time()
    if item.once(value, value):
        check(False, f"the check passes without the key press: {value}")
        return
    bench.press(item.keys)

    def happened() -> bool:
        return item.once(value, item.measure(bench, bench.view()))

    ignored = bench.place == ADDRESS and item.ignored_in_address
    if ignored:
        time.sleep(1.2)
    else:
        wait_until(happened, 6, 0.2)
        time.sleep(SETTLE_SECONDS)
    after = bench.view()
    bench.shoot(name)
    result = item.measure(bench, after)
    reached = [event["data"]["key"] for page in PAGES + ["w2"] for event in bench.site.events(page, "chord", started)
               if event["data"]["key"] not in ("Meta", "Alt", "Shift", "Control")]
    difference = changes(before, after)
    detail = f"{value} -> {result}"[:160]
    if ignored:
        passed = result == value and after.address_field() == before.address_field()
        detail = f"ignored while the address field is open; {detail}"
    else:
        passed = item.once(value, result)
        fields = [(view.pages.get(HOME) or {}).get("field") for view in (before, after)]
        if item not in EDITING and bench.place == PAGE and None not in fields and fields[0] != fields[1]:
            passed, detail = False, f"the key also typed into the page: {fields}; {detail}"
    check(passed, detail + (f"; the page also received {reached}" if reached else ""))
    bench.evidence.save(bench.case, f"{bench.count:03}.json", {"check": name, "passed": passed, "page keys": reached,
                                                              "changed": difference})
    if item.toggles and passed and not ignored:
        bench.press(item.keys)
        wait_until(lambda: item.measure(bench, bench.view()) == value, 6, 0.2)
        time.sleep(SETTLE_SECONDS)
        again = item.measure(bench, bench.view())
        bench.evidence.check(bench.case, f"{name}, pressed again", again == value, f"{result} -> {again}"[:160])


def press_twice(bench: Bench, item: Shortcut, name: str) -> None:
    value = item.measure(bench, get_ready(bench, item))
    for _ in range(2):
        bench.press(item.keys)
        time.sleep(0.4)
    time.sleep(1.5)
    result = item.measure(bench, bench.view())
    bench.evidence.check(bench.case, name, not item.once(value, result), f"{value} -> {result}"[:160])


def attempt(bench: Bench, action: Callable[[Bench, Shortcut, str], None], item: Shortcut, name: str) -> None:
    try:
        action(bench, item, name)
    except (BrowserError, DesktopError) as error:
        bench.shoot(f"{name} stopped")
        bench.evidence.check(bench.case, name, False, f"not reached: {error}")


def run_all(bench: Bench) -> None:
    for item in [*EDITING, *SHORTCUTS]:
        if bench.place == PAGE or not item.no_address:
            attempt(bench, run_shortcut, item, f"{item.name} ({item.keys})")


def run_controls(bench: Bench) -> None:
    for item in [*EDITING, *SHORTCUTS]:
        if item.keys in TWICE:
            attempt(bench, press_twice, item, f"control: {item.name} pressed twice is not taken for once")


def run_layout(browser: Browser, evidence: Evidence, layout: str, identifier: str, controls: bool = False) -> None:
    for place in (PAGE, ADDRESS):
        bench = Bench(browser, evidence, f"shortcuts {layout}, {place}", place)
        bench.build()
        if controls and place == PAGE:
            run_controls(bench)
        with input_source(browser.desktop, identifier) as current:
            evidence.check(bench.case, "the keyboard layout is selected", current == identifier, current)
            run_all(bench)


def run(browser: Browser, evidence: Evidence) -> None:
    evidence.save("shortcuts", "menus.json", browser.desktop.call("menu-shortcuts", browser.pid))
    run_layout(browser, evidence, "US", US, controls=True)
