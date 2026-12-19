# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Quit and relaunch, kill and relaunch: the sign-in, tabs, pins, history and settings stay.

It also holds the steps that the profile, private-window, extension and update scenarios share.
"""

from __future__ import annotations

import ctypes
import ctypes.util
import json
import os
from pathlib import Path
import signal
import time
from urllib.parse import parse_qs, quote, urlsplit

from browser import Browser, BrowserError
from desktop import Desktop, center, wait_until, walk
from evidence import Evidence
from site_server import Handler


KEY_CODES = {"comma": 43, "delete": 51, "m": 46, "n": 45, "r": 15, "right": 124, "s": 1, "y": 16}
TAB = "sidebar-tab-select-"
RESTORE = "Restore Session"
SLEEP_SETTING = "settings-sleep-inactive-tabs"
USER_COOKIE = "real_window_user"
# Chromium writes new cookies to disk every 30 seconds, so a kill may only lose newer ones.
COOKIE_FLUSH_SECONDS = 40


class AccountHandler(Handler):
    """Adds a real sign-in to the test site: a form post that sets an HttpOnly cookie."""

    def user(self) -> str | None:
        cookies = dict(part.strip().partition("=")[::2] for part in self.headers.get("Cookie", "").split(";"))
        return cookies.get(USER_COOKIE)

    def do_GET(self) -> None:
        if urlsplit(self.path).path == "/who":
            self.respond(json.dumps({"user": self.user()}).encode(), "application/json")
        else:
            super().do_GET()

    def do_POST(self) -> None:
        if urlsplit(self.path).path != "/sign-in":
            super().do_POST()
            return
        form = parse_qs(self.rfile.read(int(self.headers["Content-Length"])).decode())
        self.send_response(303)
        self.send_header("Set-Cookie", f"{USER_COOKIE}={quote(form['user'][0])}; Max-Age=604800; HttpOnly; Path=/")
        self.send_header("Location", f"/account.html?name={quote(form['page'][0])}")
        self.send_header("Content-Length", "0")
        self.end_headers()


class Steps:
    """One case: its checks, and a screenshot with the accessibility tree for each step."""

    def __init__(self, browser: Browser, evidence: Evidence, case: str):
        self.browser, self.evidence, self.case = browser, evidence, case
        self.desktop, self.site = browser.desktop, browser.site
        self.count = 0

    def check(self, name: str, passed: object, detail: object = "") -> bool:
        return self.evidence.check(self.case, name, bool(passed), detail)

    def not_tested(self, name: str, reason: object) -> None:
        self.evidence.not_tested(self.case, name, reason)

    def shoot(self, name: str) -> Path:
        self.count += 1
        stem = f"{self.count:02}-{name}"
        path = self.evidence.path(self.case, f"{stem}.png")
        if prompt := self.desktop.dismiss_system_prompt():
            print(f"Closed a macOS prompt: {prompt}", flush=True)
        self.desktop.screenshot(path)
        if self.browser.running():
            self.evidence.save(self.case, f"{stem}.json", self.desktop.tree(self.browser.running()))
        return path


def text_of(node: dict) -> str:
    return node.get("label") or node.get("title") or node.get("value") or ""


def nodes(browser: Browser) -> list[dict]:
    """Every element with a visible size, in the order of the accessibility tree."""
    return [node for node in walk(browser.desktop.tree(browser.pid, include_menu_bar=True))
            if min(node.get("frame", {}).get(side, 0) for side in ("width", "height")) > 0]


def scroll(desktop: Desktop, x: float, y: float, lines: int) -> None:
    """Turns the wheel at a point. Negative moves the content up."""
    graphics = ctypes.CDLL(ctypes.util.find_library("ApplicationServices"))
    graphics.CGEventCreateScrollWheelEvent2.restype = ctypes.c_void_p
    graphics.CGEventCreateScrollWheelEvent2.argtypes = [ctypes.c_void_p, *[ctypes.c_uint32] * 2, *[ctypes.c_int32] * 3]
    graphics.CGEventPost.argtypes = [ctypes.c_uint32, ctypes.c_void_p]
    graphics.CFRelease.argtypes = [ctypes.c_void_p]
    desktop.move(x, y)
    event = graphics.CGEventCreateScrollWheelEvent2(None, 1, 1, lines, 0, 0)  # 1: kCGScrollEventUnitLine
    graphics.CGEventPost(0, event)
    graphics.CFRelease(event)
    time.sleep(0.5)


def reveal(browser: Browser, text: str, *roles: str) -> dict:
    """Scrolls the Settings window until a control is inside it."""
    for _ in range(20):
        node = find(browser, text, *roles)
        window = find(browser, "Settings", "AXWindow")
        if not node or not window:
            raise BrowserError(f"Settings shows no control named {text!r}")
        frame = window["frame"]
        if center(node["frame"])[1] < frame["y"] + frame["height"] - 24:
            return node
        scroll(browser.desktop, frame["x"] + frame["width"] * 0.6, frame["y"] + frame["height"] * 0.6, -4)
    raise BrowserError(f"Scrolling did not reach {text!r}")


def press_in_settings(browser: Browser, text: str, *roles: str) -> dict:
    browser.desktop.click(*center(reveal(browser, text, *roles)["frame"]))
    time.sleep(0.6)
    return reveal(browser, text, *roles) if find(browser, text, *roles, timeout=0.5) else {}


def find(browser: Browser, text: str, *roles: str, timeout: float = 8, prefix: bool = False) -> dict | None:
    def matches(value: str) -> bool:
        return value.startswith(text) if prefix else value == text

    def search() -> dict | None:
        return next((node for node in nodes(browser) if (not roles or node.get("role") in roles)
                     and any(matches(node.get(key, "")) for key in ("label", "title", "value", "identifier"))), None)
    return wait_until(search, timeout, interval=0.3)


def press(browser: Browser, text: str, *roles: str, timeout: float = 8, prefix: bool = False) -> dict:
    node = find(browser, text, *roles, timeout=timeout, prefix=prefix)
    if not node:
        raise BrowserError(f"No visible control named {text!r}")
    browser.desktop.click(*center(node["frame"]))
    time.sleep(0.6)
    return node


def press_key(browser: Browser, name: str, modifiers: str = "") -> None:
    browser.desktop.call("key", KEY_CODES[name], modifiers)
    time.sleep(0.8)


def choose_menu(browser: Browser, menu: str, item: str) -> None:
    """Opens a menu in the menu bar with the mouse and clicks an item."""
    press(browser, menu, "AXMenuBarItem")
    press(browser, item, "AXMenuItem")


class Point(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]


def right_click(desktop: Desktop, x: float, y: float) -> None:
    """A real secondary click, at the same event tap as desktop.swift uses."""
    graphics = ctypes.CDLL(ctypes.util.find_library("ApplicationServices"))
    graphics.CGEventCreateMouseEvent.restype = ctypes.c_void_p
    graphics.CGEventCreateMouseEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint32, Point, ctypes.c_uint32]
    graphics.CGEventPost.argtypes = [ctypes.c_uint32, ctypes.c_void_p]
    graphics.CFRelease.argtypes = [ctypes.c_void_p]
    desktop.move(x, y)
    for kind in (3, 4):  # kCGEventRightMouseDown, kCGEventRightMouseUp
        event = graphics.CGEventCreateMouseEvent(None, kind, Point(x, y), 1)
        graphics.CGEventPost(0, event)
        graphics.CFRelease(event)
        time.sleep(0.08)
    time.sleep(0.6)


def tabs(browser: Browser) -> list[str]:
    """The sidebar's tab rows from top to bottom, with their title, address and pin state."""
    rows = sorted(browser.elements(TAB), key=lambda node: node["frame"]["y"])
    return [text_of(node) for node in rows]


def account(browser: Browser, page: str, since: float = 0, timeout: float = 10) -> dict | None:
    """What the server and the page's own storage say about who is signed in."""
    found = browser.site.wait(page, "account", since=since, timeout=timeout)
    return found and found["data"]


def open_account(browser: Browser, page: str, shortcut: str = "t") -> dict | None:
    started = time.monotonic()
    browser.open(f"/account.html?name={page}", page, shortcut)
    return account(browser, page, started)


def sign_in(browser: Browser, page: str, user: str) -> dict | None:
    """Types the name into the page and clicks its button."""
    browser.click_page(page, "user")
    time.sleep(0.3)
    browser.desktop.type(user)
    time.sleep(0.5)
    started = browser.click_page(page, "sign-in")
    return account(browser, page, started)


def is_user(state: dict | None, user: str | None) -> bool:
    return state is not None and state["user"] == user


def open_settings(browser: Browser, section: str) -> None:
    press_key(browser, "comma", "cmd")
    press(browser, f"settings.section.{section}")


def close_settings(browser: Browser) -> None:
    browser.desktop.key("w", "cmd")
    if not wait_until(lambda: not browser.element("settings.section.general"), 5):
        raise BrowserError("Command-W did not close Settings")


def is_on(browser: Browser, image: Path, frame: dict) -> bool:
    """Whether a switch or checkbox is drawn in the accent colour. Everything else in its row is grey."""
    points = [(frame["x"] + frame["width"] * (column + 0.5) / 40, frame["y"] + frame["height"] * row / 4)
              for column in range(40) for row in (1, 2, 3)]
    return any(max(colour) - min(colour) > 90 for colour in browser.desktop.pixels(image, points))


def switch_state(steps: Steps, identifier: str, name: str) -> bool:
    node = find(steps.browser, identifier, "AXCheckBox", "AXSwitch")
    if not node:
        raise BrowserError(f"No switch {identifier!r}")
    steps.browser.desktop.move(node["frame"]["x"] - 8, node["frame"]["y"] - 8)
    time.sleep(0.5)
    return is_on(steps.browser, steps.shoot(name), node["frame"])


def is_alive(pid: int) -> bool:
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    return True


def kill(browser: Browser) -> int:
    """Ends exactly the process that this run started, as a crash or a power cut would."""
    pid = browser.running()
    if not pid or pid != browser.pid:
        raise BrowserError(f"Process {pid} is not the one this run started ({browser.pid})")
    print(f"Sending SIGKILL to process {pid}", flush=True)
    os.kill(pid, signal.SIGKILL)
    if not wait_until(lambda: not is_alive(pid), 10):
        raise BrowserError(f"Process {pid} still runs after SIGKILL")
    time.sleep(2)
    return pid


def pin_tab(steps: Steps, title: str) -> None:
    browser = steps.browser
    row = next((node for node in browser.elements(TAB) if text_of(node).startswith(title)), None)
    if not row:
        raise BrowserError(f"No tab named {title!r}")
    right_click(browser.desktop, *center(row["frame"]))
    steps.shoot("tab-menu")
    press(browser, "Pin tab", "AXMenuItem")


def relaunched(steps: Steps, user: str, expected: list[str], how: str) -> None:
    """Launches again and compares what the person sees with what was open before."""
    browser = steps.browser
    started = time.monotonic()
    browser.launch()
    time.sleep(3)
    steps.shoot(f"relaunched-{how}")
    shown = tabs(browser)
    steps.check(f"{how}: the tabs, their order and the pin are kept", shown == expected,
                {"before": expected, "after": shown})
    steps.check(f"{how}: the page that was open loads again", browser.site.wait("second", "load", since=started))
    state = open_account(browser, f"after-{how}")
    steps.shoot(f"account-{how}")
    steps.check(f"{how}: the server still sees the sign-in", is_user(state, user), state)
    steps.check(f"{how}: the page's local storage is kept", state and state["stored"] == user, state)
    browser.close_tab()


def history_shows(browser: Browser, title: str) -> bool:
    return any(title in node.get("value", "") for node in nodes(browser) if node.get("role") == "AXStaticText")


def quit_and_relaunch(steps: Steps) -> list[str]:
    browser = steps.browser
    before = open_account(browser, "account")
    steps.check("control: the page is signed out at first", is_user(before, None), before)
    steps.check("a click on Sign in reaches the server", is_user(sign_in(browser, "account", "alice"), "alice"))
    steps.shoot("signed-in")
    for name in ("first", "second"):
        browser.open(f"/titled.html?name={name}", name)
    unpinned = tabs(browser)
    pin_tab(steps, "Page first")
    open_tabs = tabs(browser)
    steps.shoot("pinned")
    steps.check("pinning moves the tab to the pinned section", open_tabs != unpinned and "Pinned" in open_tabs[0],
                {"before": unpinned, "after": open_tabs})

    open_settings(browser, "general")
    was = switch_state(steps, SLEEP_SETTING, "setting-before")
    press(browser, SLEEP_SETTING, "AXCheckBox", "AXSwitch")
    changed = switch_state(steps, SLEEP_SETTING, "setting-changed")
    steps.check("a click changes the setting", was != changed, {"before": was, "after": changed})
    close_settings(browser)

    old = browser.pid
    steps.check("Command-Q ends the app", browser.quit())
    steps.shoot("quit")
    relaunched(steps, "alice", open_tabs, "quit")
    steps.check("quit: it is a new process", browser.pid != old, {"before": old, "after": browser.pid})
    steps.check("quit: no restore offer after an ordinary quit", not browser.element(RESTORE))
    open_settings(browser, "general")
    kept = switch_state(steps, SLEEP_SETTING, "setting-after-quit")
    steps.check("quit: the changed setting is kept", kept == changed, {"before": changed, "after": kept})
    close_settings(browser)
    press_key(browser, "y", "cmd")
    time.sleep(1)
    steps.shoot("history-after-quit")
    steps.check("quit: history lists the visited page", history_shows(browser, "Page second"))
    steps.check("control: history does not list a page never visited", not history_shows(browser, "Page third"))
    browser.desktop.key("escape")
    time.sleep(1)
    return open_tabs


def kill_and_relaunch(steps: Steps, open_tabs: list[str]) -> None:
    browser = steps.browser
    open_account(browser, "switch")
    steps.check("a second sign-in replaces the first", is_user(sign_in(browser, "switch", "bob"), "bob"))
    browser.close_tab()
    steps.check("the same tabs are open before the kill", tabs(browser) == open_tabs, tabs(browser))
    time.sleep(COOKIE_FLUSH_SECONDS)
    old = kill(browser)
    steps.shoot("killed")
    relaunched(steps, "bob", open_tabs, "kill")
    steps.check("kill: it is a new process", browser.pid != old, {"before": old, "after": browser.pid})


def richer_backups(browser: Browser, min_tabs: int) -> list[str]:
    """Rolling backup files on disk that record strictly more tabs than `min_tabs`."""
    directory = browser.data_directories()[0] / "workspace-backups"
    if not directory.is_dir():
        return []
    found = []
    for path in sorted(directory.glob("workspace-*.json")):
        parts = path.stem.removeprefix("workspace-").split("-")
        if len(parts) == 3 and parts[2].endswith("t") and parts[2][:-1].isdigit():
            if int(parts[2][:-1]) > min_tabs:
                found.append(path.name)
    return found


def open_more(browser: Browser) -> list[str]:
    for name in ("third", "fourth"):
        browser.open(f"/titled.html?name={name}", name)
    time.sleep(3)
    return tabs(browser)


def accept_offer(steps: Steps, full: list[str]) -> None:
    """Kills the app, launches it and takes the offer. The tabs it promises have to appear."""
    browser = steps.browser
    kill(browser)
    browser.launch()
    time.sleep(3)
    left = tabs(browser)
    steps.shoot("offer")
    steps.check("control: the saved session has fewer tabs", len(left) < len(full), {"before": full, "now": left})
    if not steps.check("the app offers the previous session after a kill", browser.element(RESTORE)):
        return
    missing = len(full) - len(left)
    expected_banner = f"Previous session available ({missing} {'tab' if missing == 1 else 'tabs'})"
    banner = find(browser, "Previous session available (", "AXStaticText", prefix=True, timeout=2)
    steps.check("the offer counts only unrestored tabs",
                banner is not None and text_of(banner) == expected_banner,
                {"expected": expected_banner, "actual": banner and text_of(banner)})
    press(browser, RESTORE, "AXButton")
    time.sleep(4)
    steps.shoot("restored")
    shown = tabs(browser)
    steps.check("Restore Session brings back the missing tabs", set(full) <= set(shown),
                {"before": full, "after": shown})
    steps.check("the offer closes", not browser.element(RESTORE))


def offer_after_closed_window(steps: Steps) -> None:
    """The window with all tabs is closed when the app dies."""
    browser = steps.browser
    full = open_more(browser)
    browser.desktop.key("w", "cmd+shift")
    time.sleep(3)
    steps.shoot("window-closed")
    accept_offer(steps, full)


def offer_after_closed_tabs(steps: Steps) -> None:
    """Two tabs are closed intentionally before the app dies. Only recently closed tabs differ, so no offer appears."""
    browser = steps.browser
    full = open_more(browser)
    browser.close_tab()
    browser.close_tab()
    time.sleep(3)
    kill(browser)
    browser.launch()
    time.sleep(3)
    left = tabs(browser)
    steps.shoot("offer")
    steps.check("control: the saved session has fewer tabs", len(left) < len(full), {"before": full, "now": left})
    backups = richer_backups(browser, len(full) - 1)
    steps.check("control: a richer rolling backup exists on disk", bool(backups), backups)
    steps.check("no restore offer when only recently closed tabs are missing", not browser.element(RESTORE))


def run(browser: Browser, evidence: Evidence) -> None:
    browser.site.RequestHandlerClass = AccountHandler
    try:
        steps = Steps(browser, evidence, "session")
        open_tabs = quit_and_relaunch(steps)
        kill_and_relaunch(steps, open_tabs)
        for case, action in (("session offer after closed tabs", offer_after_closed_tabs),
                             ("session offer after a closed window", offer_after_closed_window)):
            action(Steps(browser, evidence, case))
    finally:
        browser.site.RequestHandlerClass = Handler
