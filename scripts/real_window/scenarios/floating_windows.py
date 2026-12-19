# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The keyboard while a floating window has it (#3986).

Every step opens a new floating window, clicks into it and presses one shortcut. The command must
reach the window whose page opened it, and nothing else may change.
"""

from __future__ import annotations

from collections.abc import Callable
import contextlib
from dataclasses import dataclass
from pathlib import Path
import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, same_frame, wait_until, walk
from evidence import Evidence


ROUNDS = 1
TAB = "sidebar-tab-select-"
PANEL = "command-search"
TYPED = "abc"


@dataclass(frozen=True)
class Kind:
    """A kind of window. modifiers open it together with Command-N."""

    name: str
    modifiers: str = ""

    @property
    def is_mini(self) -> bool:
        return "alt" in self.modifiers

    @property
    def is_private(self) -> bool:
        return "shift" in self.modifiers


WINDOW, PRIVATE, MINI = Kind("window"), Kind("private window", "cmd+shift"), Kind("Mini window", "cmd+alt")


class Case:
    def __init__(self, browser: Browser, evidence: Evidence, kind: Kind, number: int):
        self.browser, self.evidence, self.kind, self.number = browser, evidence, kind, number
        self.desktop, self.site = browser.desktop, browser.site
        self.case = f"floating, {kind.name}, round {number}"
        self.owner = 0
        self.page = self.step = ""

    # Evidence

    def check(self, name: str, passed: object, detail: object = "") -> bool:
        return self.evidence.check(self.case, f"{self.step}: {name}", bool(passed), detail)

    def shoot(self, name: str) -> Path:
        path = self.evidence.path(self.case, f"{self.step.replace(' ', '-')}-{name}.png")
        self.desktop.screenshot(path)
        return path

    # What is on screen

    def tabs(self) -> tuple[int, int]:
        """Tabs in the owner's window and in all others."""
        owner = self.browser.window()
        own = others = 0
        for node in self.desktop.tree(self.browser.pid).get("children", []):
            if node.get("role") != "AXWindow":
                continue
            count = sum(item.get("identifier", "").startswith(TAB) for item in walk(node))
            if owner and same_frame(node["frame"], owner["frame"]):
                own += count
            else:
                others += count
        return own, others

    def floating(self) -> list[dict]:
        return [item for item in self.browser.floating_windows() if item["frame"]["height"] > 60]

    def floating_has_keyboard(self) -> bool:
        key, floating = self.browser.keyboard_window(), self.floating()
        return bool(key and "frame" in key and any(same_frame(key["frame"], item["frame"]) for item in floating))

    def floating_page(self) -> dict | None:
        seen = self.site.wait(self.page, "floating", since=time.time(), timeout=3)
        return seen and seen["data"]

    def panel_is_open(self, timeout: float = 4) -> bool:
        return bool(wait_until(lambda: self.browser.element(PANEL), timeout))

    def owner_has_keyboard(self) -> bool:
        return bool(wait_until(self.browser.has_keyboard, 4))

    # Getting there

    def open_window(self) -> None:
        if self.kind.modifiers:
            self.browser.open_window(self.kind.modifiers)
        self.browser.window_id = self.owner = self.browser.window()["id"]
        if not self.kind.is_mini:
            self.open_page("first")

    def load(self, page: str, shortcut: str | None = "t") -> None:
        """Opens a page. Without a shortcut the address field of the owner is already open."""
        started = time.time()
        address = f"{self.site.origin}/floating.html?name={page}{'' if self.kind.is_private else '&mark'}"
        if self.kind.is_mini:
            self.browser.click_control("Enter address")
            self.desktop.key("a", "cmd")
        elif shortcut:
            self.desktop.key(shortcut, "cmd")
            if not self.panel_is_open():
                raise BrowserError("The address field did not open")
        self.desktop.type(address)
        time.sleep(0.3)
        self.desktop.key("return")
        if self.kind.is_private:
            with contextlib.suppress(BrowserError):  # A private window asks before it opens plain HTTP.
                self.browser.click_control("Continue with HTTP", timeout=3)
        if not self.site.wait(page, "load", since=started, timeout=20):
            raise BrowserError(f"{page} did not load")
        time.sleep(1)

    def open_page(self, name: str) -> None:
        self.page = f"{self.kind.name.split()[0]}-{self.number}-{name}".replace(" ", "-")
        self.load(self.page)

    def click_floating(self) -> None:
        """A real click into the text field of the floating document."""
        state, floating = self.floating_page(), self.floating()
        if not state or not floating:
            raise BrowserError("There is no floating document")
        frame, (x, y) = floating[0]["frame"], center(state["field"])
        self.desktop.click(frame["x"] + x, frame["y"] + frame["height"] - state["height"] + y)
        if not wait_until(self.floating_has_keyboard, 4):
            raise BrowserError(f"The floating window did not take the keyboard: {self.browser.keyboard_window()}")
        time.sleep(0.4)

    def open_floating(self) -> None:
        self.browser.click_page(self.page, "document-pip")
        if not wait_until(self.floating, 8):
            raise BrowserError("No floating window opened")
        time.sleep(1)
        self.click_floating()

    # Steps

    def typing(self) -> None:
        tabs = self.tabs()
        self.desktop.type(TYPED)
        self.desktop.key("a", "cmd")
        self.desktop.key("c", "cmd")
        self.desktop.key("right", "fn")
        self.desktop.key("v", "cmd")
        time.sleep(0.6)
        state = self.floating_page()
        self.shoot("typed")
        self.check("typing, select all, copy and paste work in the floating window",
                   state and state["value"] == TYPED * 2, state)
        self.check("nothing changes in the browser windows", self.tabs() == tabs and not self.panel_is_open(0.5), tabs)

    def new_tab(self) -> None:
        own, others = self.tabs()
        self.desktop.key("t", "cmd")
        opened = self.panel_is_open()
        self.shoot("panel")
        self.check("Command-T opens the address field", opened, self.browser.keyboard_window())
        if not opened:
            return
        self.check("the owner has the keyboard", self.owner_has_keyboard(), self.browser.keyboard_window())
        page = f"{self.page}-opened"
        self.load(page, None)
        self.shoot("opened")
        after = self.tabs()
        self.check("the tab opens in the owner's window only", after == (own + 1, others),
                   {"before": [own, others], "after": after})
        stored = self.site.wait(page, "storage", timeout=3)
        mark = stored and stored["data"]["mark"]
        self.check("the tab uses the owner's data", (mark != "regular") if self.kind.is_private else mark == "regular",
                   {"mark": mark})
        state = self.floating_page()
        self.check("the floating window stays open and gets none of the typing",
                   state and state["value"] == "" and self.floating(), state)

    def address(self) -> None:
        self.desktop.key("l", "cmd")
        self.check("Command-L opens the address field", self.panel_is_open(), self.browser.keyboard_window())
        self.shoot("panel")

    def switch_tabs(self) -> None:
        def shown() -> bool | None:
            state = self.site.state(self.page)
            return state and not state["hidden"]
        for label, key, modifiers, expected in (
                ("Command-1 shows the first tab", "1", "cmd", False),
                ("Control-Shift-Tab shows the last tab", "tab", "ctrl+shift", True),
                ("Command-Shift-] shows the first tab", "]", "cmd+shift", False),
                ("Control-Shift-Tab goes back again", "tab", "ctrl+shift", True)):
            self.click_floating()
            self.desktop.key(key, modifiers)
            self.check(label, wait_until(lambda: shown() == expected, 5), {"page shown": shown()})
        self.shoot("switched")

    def reload(self) -> None:
        started = time.time()
        self.desktop.key("r", "cmd")
        self.check("Command-R reloads the page", self.site.wait(self.page, "load", since=started, timeout=8))
        self.after_closing()

    def settings(self) -> None:
        own = self.tabs()

        def is_open():
            return self.desktop.find(self.browser.pid, role="AXWindow", title="Settings")
        self.desktop.key(",", "cmd")
        opened = bool(wait_until(is_open, 2 if self.kind.is_private else 6))
        self.shoot("settings")
        if self.kind.is_private:
            self.check("Command-comma opens nothing, as in any private window", not opened, opened)
            return
        self.check("Command-comma opens Settings", opened)
        if opened:
            self.desktop.key("w", "cmd")
            self.check("Command-W then closes Settings only",
                       wait_until(lambda: not is_open(), 5) and self.tabs() == own, self.tabs())

    def close_with(self, modifiers: str, label: str) -> None:
        tabs = self.tabs()
        self.desktop.key("w", modifiers)
        self.check(f"{label} closes the floating window", wait_until(lambda: not self.floating(), 5), self.floating())
        self.after_closing(tabs)

    def close_tab_key(self) -> None:
        self.close_with("cmd", "Command-W")

    def close_window_key(self) -> None:
        self.close_with("cmd+shift", "Command-Shift-W")

    def after_closing(self, tabs: tuple[int, int] | None = None) -> None:
        """The owner is still there and hears the keyboard without a click."""
        closed = wait_until(lambda: not self.floating(), 5)
        time.sleep(1)
        self.shoot("closed")
        state = self.site.state(self.page)
        self.check("the floating window is gone and its page is still shown",
                   closed and state and not state["hidden"], state and {"hidden": state["hidden"]})
        if tabs:
            self.check("no tab or window closes", self.tabs() == tabs and self.browser.window(),
                       {"before": tabs, "after": self.tabs()})
        self.check("the owner has the keyboard again", self.owner_has_keyboard(), self.browser.keyboard_window())
        if not self.kind.is_mini:
            self.check("Command-L works without a click", self.browser.address_field_opens())

    def close_later(self) -> None:
        """Asks the page to close its floating window 4 seconds from now."""
        self.desktop.type("close")
        self.desktop.key("return")

    def page_closes(self) -> None:
        tabs = self.tabs()
        self.close_later()
        if not self.site.wait(self.page, "floating-closed", since=time.time(), timeout=8):
            raise BrowserError("The page did not close its floating window")
        self.after_closing(tabs)

    def other_app_in_front(self) -> None:
        self.close_later()
        started = time.time()
        # The other app stays until the end of the block and covers one corner.
        with self.desktop.other_app("corner") as app:
            screen = self.desktop.session()["screens"][0]["visible"]
            self.desktop.click(screen["x"] + screen["width"] - 130,
                               self.desktop.screen()["height"] - screen["y"] - 80)
            time.sleep(0.5)
            before = self.desktop.session()["frontmostPID"]
            closed = self.site.wait(self.page, "floating-closed", since=started, timeout=8)
            time.sleep(1.5)
            after = self.desktop.session()["frontmostPID"]
            self.shoot("other-app")
            self.check("the other app keeps the keyboard when the floating window closes",
                       closed and before == after == app.pid, {"before": before, "after": after, "other": app.pid})

    def another_window(self) -> None:
        """A regular window is used last. The floating window still belongs to its own page."""
        self.browser.open_window("cmd")
        self.shoot("other-window")
        self.browser.window_id = self.owner
        self.click_floating()
        self.new_tab()

    def mini_new_tab(self) -> None:
        tabs = self.tabs()
        self.desktop.key("t", "cmd")
        self.check("Command-T opens nothing, as in any Mini window",
                   not self.panel_is_open(2) and self.tabs() == tabs, self.tabs())

    def video(self) -> None:
        self.browser.click_page(self.page, "clip")
        self.browser.click_page(self.page, "video-pip")
        if not wait_until(self.floating, 8):
            raise BrowserError("No floating video opened")
        time.sleep(1.5)
        self.desktop.click(*center(self.floating()[0]["frame"]))
        time.sleep(0.7)
        self.evidence.save(self.case, "video-windows.json",
                           {"windows": self.browser.windows(), "keyboard": self.browser.keyboard_window()})
        tabs = self.tabs()
        if self.floating_has_keyboard():
            self.close_with("cmd", "Command-W")
            return
        self.evidence.not_tested(self.case, "video: Command-W on a floating video with the keyboard",
                                 "the browser window kept the keyboard after the click")
        self.desktop.key("t", "cmd")
        self.check("Command-T opens the address field", self.panel_is_open(), tabs)

    def video_new_tab(self) -> None:
        self.browser.click_page(self.page, "clip")
        self.browser.click_page(self.page, "video-pip")
        if not wait_until(self.floating, 8):
            raise BrowserError("No floating video opened")
        time.sleep(1.5)
        self.desktop.click(*center(self.floating()[0]["frame"]))
        time.sleep(0.7)
        own, others = self.tabs()
        keyboard = self.floating_has_keyboard()
        self.desktop.key("t", "cmd")
        opened = self.panel_is_open()
        self.shoot("panel")
        self.check("Command-T opens the address field", opened, {"floating video had the keyboard": keyboard})
        if opened:
            self.load(f"{self.page}-opened", None)
            self.check("the tab opens in the owner's window only", self.tabs() == (own + 1, others), self.tabs())

    # Running

    def attempt(self, name: str, action: Callable[[], None], floating: bool = True) -> None:
        self.step = name
        try:
            if not self.kind.is_mini:
                self.open_page(name.replace(" ", "-"))
            if floating:
                self.open_floating()
                self.shoot("before")
            action()
        except (BrowserError, DesktopError) as error:
            self.shoot("stopped")
            self.check("the step runs to its end", False, str(error))
        self.clean_up()

    def clean_up(self) -> None:
        """Leaves no open panel or floating window to the next step."""
        with contextlib.suppress(BrowserError, DesktopError):
            self.browser.bring_to_front()
            if self.browser.element(PANEL):
                self.desktop.key("escape")
                time.sleep(0.5)
            if self.kind.is_mini:
                # A new load of the page closes its floating window.
                if self.floating():
                    self.load(self.page)
                return
            self.browser.give_keyboard_back()
            if self.floating():
                self.load(f"{self.page}-end", "l")
                wait_until(lambda: not self.floating(), 3)

    def run(self) -> None:
        self.step = "start"
        try:
            self.open_window()
            if self.kind.is_mini:
                self.open_page("mini")
        except (BrowserError, DesktopError) as error:
            self.shoot("stopped")
            self.check("the window opens", False, str(error))
            return
        steps = {"typing": self.typing}
        if self.kind.is_mini:
            steps |= {"new tab": self.mini_new_tab}
        else:
            steps |= {"new tab": self.new_tab, "address": self.address, "switching": self.switch_tabs,
                      "reload": self.reload, "settings": self.settings}
        steps |= {"close tab key": self.close_tab_key, "close window key": self.close_window_key,
                  "page closes it": self.page_closes, "other app": self.other_app_in_front}
        for name, action in steps.items():
            self.attempt(name, action)
        if not self.kind.is_mini:
            self.attempt("video", self.video, floating=False)
            self.attempt("video new tab", self.video_new_tab, floating=False)
            self.attempt("another window used last", self.another_window)


def run(browser: Browser, evidence: Evidence) -> None:
    for number in range(1, ROUNDS + 1):
        for kind in (WINDOW, PRIVATE, MINI):
            case = Case(browser, evidence, kind, number)
            case.run()
            evidence.save(case.case, "page-events.json",
                          [item for item in browser.site.reports if item["event"] not in ("mousemove", "state")])
            browser.site.reports.clear()
            browser.start_clean()
