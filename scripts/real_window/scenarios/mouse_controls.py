# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The toolbar, the sidebar, the find bar, Split View and the Settings window, used with the mouse."""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, wait_until, walk
from evidence import Evidence
from scenarios.shortcuts import Bench, HOME, PAGE, PAGES, find_status, space
from view import TAB, View, changes


SITE_CONTROLS = "Show site controls for this page"
SECTIONS = {
    "general": "Startup", "appearance": "Theme", "privacy": "Clear all history",
    "profiles": "settings.addProfile", "extensions": "settings.extensions.developerMode",
    "shortcuts": "Reload", "about": "Version",
}


class MouseCase(Bench):
    def __init__(self, browser: Browser, evidence: Evidence):
        super().__init__(browser, evidence, "mouse", PAGE)

    def check(self, name: str, passed: bool, detail: object = "") -> bool:
        return self.evidence.check(self.case, name, passed, detail)

    def click(self, text: str) -> None:
        self.browser.click_control(text)

    def choose(self, menu: str, item: str) -> None:
        """Opens a menu of the menu bar and clicks an item in it."""
        self.click_in_menu_bar("AXMenuBarItem", menu)
        time.sleep(0.6)
        self.shoot(f"menu {menu}")
        self.click_in_menu_bar("AXMenuItem", item, menu)

    def click_in_menu_bar(self, role: str, title: str, menu: str = "") -> None:
        bar = next((node for node in self.view().tree.get("children", []) if node.get("role") == "AXMenuBar"), {})
        below = next((node for node in bar.get("children", []) if node.get("title") == menu), bar)
        item = next((node for node in walk(below) if node.get("role") == role and node.get("title") == title
                     and "frame" in node), None)
        if not item:
            raise BrowserError(f"The menu bar has no {title!r}")
        self.desktop.click(*center(item["frame"]))

    def after(self, name: str, condition, timeout: float = 5) -> View:
        """Waits for the result, then long enough for an unwanted second one."""
        wait_until(lambda: condition(self.view()), timeout, 0.2)
        time.sleep(0.7)
        self.shoot(name)
        return self.view()


def history_buttons(case: MouseCase) -> None:
    case.click("browser.chrome.back")
    view = case.after("back", lambda view: view.pages[HOME]["step"] == 1)
    case.check("Back goes back one step", view.pages[HOME]["step"] == 1, view.pages[HOME]["step"])
    case.click("browser.chrome.forward")
    view = case.after("forward", lambda view: view.pages[HOME]["step"] == 2)
    case.check("Forward goes forward one step", view.pages[HOME]["step"] == 2, view.pages[HOME]["step"])
    case.click("p1")
    view = case.after("no history", lambda view: view.visible == ["p1"])
    states = [view.node(f"browser.chrome.{name}").get("enabled") for name in ("back", "forward")]
    case.check("Back and Forward are off without a history", states == [False, False], states)


def reload_button(case: MouseCase) -> None:
    before = case.loads(HOME)
    case.click("browser.chrome.reload")
    case.after("reload", lambda view: case.loads(HOME) == before + 1)
    case.check("Reload loads the page once", case.loads(HOME) == before + 1, [before, case.loads(HOME)])
    case.open_tab("hang", f"&hang={case.silent.getsockname()[1]}")
    shown = case.view().shows("browser.chrome.stop")
    case.shoot("loading")
    if case.check("a loading page shows Stop", shown):
        case.click("browser.chrome.stop")
        view = case.after("stopped", lambda view: view.shows("browser.chrome.reload"))
        case.check("Stop ends the loading", view.shows("browser.chrome.reload"))


def address_field(case: MouseCase) -> None:
    case.click("browser.chrome.address")
    view = case.after("address field", lambda view: view.address_field())
    case.check("a click on the address opens it for editing", f"name={HOME}" in (view.address_field() or ""),
               view.address_field())
    frame = case.browser.window()["frame"]
    case.desktop.click(frame["x"] + frame["width"] - 60, frame["y"] + frame["height"] - 30)
    view = case.after("address field closed", lambda view: view.address_field() is None)
    case.check("a click beside it closes it", view.address_field() is None and view.visible == [HOME])
    tabs = view.tabs
    case.click("browser.chrome.address")
    wait_until(lambda: case.view().address_field(), 5)
    time.sleep(0.4)
    case.desktop.type(f"{case.site.origin}/keys.html?name=typed")
    case.press("return")
    view = case.after("new address", lambda view: view.visible == ["typed"], 10)
    case.check("a typed address replaces the page in the same tab",
               view.visible == ["typed"] and len(view.tabs) == len(tabs), [view.visible, view.tabs])
    case.click("browser.chrome.back")
    view = case.after("back to the old address", lambda view: view.visible == [HOME], 10)
    case.check("Back returns to the page from before", view.visible == [HOME], view.visible)


def tabs(case: MouseCase) -> None:
    case.click("p3")
    view = case.after("tab selected", lambda view: view.visible == ["p3"])
    case.check("a click on a tab shows it", view.visible == ["p3"], view.visible)
    before = view.tabs
    close_tab(case, "p7")
    view = case.after("tab closed", lambda view: "p7" not in view.tabs)
    case.check("the close button of a tab behind closes only that tab",
               view.tabs == [name for name in before if name != "p7"] and view.visible == ["p3"],
               [view.tabs, view.visible])
    case.check("the page of the closed tab ends", bool(wait_until(lambda: "p7" not in case.view().pages, 5)))
    close_tab(case, "p3")
    view = case.after("selected tab closed", lambda view: "p3" not in view.tabs and view.visible)
    case.check("closing the tab in front shows another page", len(view.visible) == 1 and view.visible != ["p3"]
               and view.tabs == [name for name in before if name not in ("p7", "p3")], [view.tabs, view.visible])
    case.click("New tab")
    view = case.after("new tab button", lambda view: view.address_field() is not None)
    case.check("New tab opens an empty address field", view.address_field() == "", view.address_field())


def close_tab(case: MouseCase, name: str) -> None:
    """The button appears only while the mouse is over the row."""
    row = next(node for node in case.view().nodes
               if node.get("identifier", "").startswith(TAB) and node.get("label") == name)
    case.desktop.move(*center(row["frame"]))
    button = wait_until(lambda: case.view().node(f"Close {name}"), 3)
    case.shoot(f"hover {name}")
    if not button:
        raise BrowserError(f"No close button for {name}")
    case.desktop.click(*center(button["frame"]))


def sidebar(case: MouseCase) -> None:
    width = case.state(HOME)["innerWidth"]
    case.click("Hide sidebar (Command-S)")
    view = case.after("sidebar hidden", lambda view: view.pages[HOME]["innerWidth"] > width)
    case.check("the sidebar button hides the sidebar", view.pages[HOME]["innerWidth"] > width,
               [width, view.pages[HOME]["innerWidth"]])
    case.click("Toggle sidebar")
    view = case.after("sidebar back", lambda view: view.pages[HOME]["innerWidth"] == width)
    case.check("the sidebar button brings it back", view.pages[HOME]["innerWidth"] == width,
               [width, view.pages[HOME]["innerWidth"]])
    case.click("Switch to Work")
    view = case.after("space Work", lambda view: space(case, view) == "Work")
    case.check("a click on a space switches to it", space(case, view) == "Work", space(case, view))
    case.click("Switch to Personal")
    view = case.after("space Personal", lambda view: view.visible == [HOME])
    case.check("and back to the page from before", view.visible == [HOME], view.visible)


def panels(case: MouseCase) -> None:
    for name, control, sign in (("site controls", SITE_CONTROLS, "Permissions"),
                                ("extensions", "Extensions for Personal", "Add Extensions…"),
                                ("library", "Downloads", "Close Library")):
        case.click(control)
        view = case.after(name, lambda view: view.shows(sign))
        case.check(f"the {name} button opens its panel", view.shows(sign), sign)
        if name == "site controls":
            case.check("site controls say that the connection is not encrypted", view.shows("Not Secure"))
        if name == "library":
            case.click("Close Library")
        else:
            frame = case.browser.window()["frame"]
            case.desktop.click(frame["x"] + 400, frame["y"] + frame["height"] - 40)
        view = case.after(f"{name} closed", lambda view: not view.shows(sign))
        case.check(f"the {name} panel closes by mouse", not view.shows(sign))


def find_bar(case: MouseCase) -> None:
    case.choose("Edit", "Find in Page…")
    view = case.after("find bar", lambda view: view.shows("Find in page"))
    if not case.check("the menu opens the find bar", view.shows("Find in page")):
        return
    case.desktop.type("needle")
    view = case.after("found", lambda view: find_status(case, view))
    case.check("the find bar counts the matches", find_status(case, view) == "1 of 5", find_status(case, view))
    case.click("Next match")
    view = case.after("next match", lambda view: find_status(case, view) == "2 of 5")
    case.check("Next match goes one further", find_status(case, view) == "2 of 5", find_status(case, view))
    case.click("Previous match")
    view = case.after("previous match", lambda view: find_status(case, view) == "1 of 5")
    case.check("Previous match goes one back", find_status(case, view) == "1 of 5", find_status(case, view))
    case.click("Done")
    view = case.after("find closed", lambda view: not view.shows("Find in page"))
    case.check("Done closes the find bar", not view.shows("Find in page"))


def split_view(case: MouseCase) -> None:
    count = len(case.view().tabs)
    case.choose("Tabs", "Split View")
    view = case.after("split", lambda view: len(view.visible) == 2)
    if not case.check("the menu puts two pages side by side", len(view.visible) == 2 and HOME in view.visible,
                      view.visible):
        return
    other = next(name for name in view.visible if name != HOME)
    sizes = [view.pages[name]["innerWidth"] for name in (HOME, other)]
    case.check("both pages share the width", 0.8 < sizes[0] / sizes[1] < 1.25, sizes)
    for name in (other, HOME):
        address = next((node for node in view.nodes if node.get("identifier") == "browser.chrome.address"
                        and f"name={name}" in node.get("label", "")), None)
        if not case.check(f"the pane of {'the other page' if name == other else HOME} has its own address", bool(address)):
            continue
        x, y = center(address["frame"])
        started = time.time()
        case.desktop.click(x, y + 120)
        clicked = case.site.wait(name, "mousedown", since=started, timeout=3)
        case.check(f"a click reaches {'the other page' if name == other else HOME}", bool(clicked))
    case.click("Pane options")
    time.sleep(0.6)
    case.shoot("pane menu")
    case.click("Separate from Split")
    view = case.after("separated", lambda view: len(view.visible) == 1)
    case.check("Separate from Split shows one page again", len(view.visible) == 1 and len(view.tabs) == count,
               [view.visible, view.tabs])


def settings(case: MouseCase) -> None:
    case.choose("Shaar", "Settings…")
    view = case.after("settings", lambda view: view.titled("Settings"))
    if not case.check("the menu opens one Settings window", view.titled("Settings") == 1, view.titled("Settings")):
        return
    for section, sign in SECTIONS.items():
        case.click(f"settings.section.{section}")
        view = case.after(f"settings {section}", lambda view: view.contains(sign))
        case.check(f"Settings shows {section}", bool(view.contains(sign)), view.contains(sign) or f"no {sign!r}")
    frame = next(item["frame"] for item in view.windows if item["title"] == "Settings")
    case.close_window(frame)
    view = case.after("settings closed", lambda view: not view.titled("Settings"))
    case.check("the red button closes Settings and keeps the browser", not view.titled("Settings")
               and view.visible == [HOME], [item["title"] for item in view.windows])


def control(case: MouseCase) -> None:
    """A click on an empty part of the toolbar must not look like any of the results above."""
    before = case.view()
    loads = case.loads(HOME)
    frame = case.browser.window()["frame"]
    case.desktop.click(frame["x"] + 300, frame["y"] + 16)
    time.sleep(1.5)
    view = case.view()
    same = (view.tabs, view.visible, view.address_field(), view.sheets(), len(view.windows), case.loads(HOME),
            view.pages[HOME]["step"]) == (before.tabs, [HOME], None, 0, 1, loads, 2)
    case.shoot("control")
    case.check("control: a click beside the buttons does nothing", same, changes(before, view))


PARTS = (control, history_buttons, reload_button, address_field, sidebar, panels, find_bar, split_view, settings, tabs)


def run(browser: Browser, evidence: Evidence) -> None:
    case = MouseCase(browser, evidence)
    case.build()
    for part in PARTS:
        try:
            case.rest()
            part(case)
        except (BrowserError, DesktopError) as error:
            case.shoot(f"{part.__name__} stopped")
            case.check(f"{part.__name__} runs to its end", False, str(error))
