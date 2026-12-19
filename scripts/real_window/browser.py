# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The shipping app, driven the way a person drives it."""

from __future__ import annotations

import contextlib
import os
from pathlib import Path
import plistlib
import shutil
import signal
import subprocess
import time

from desktop import Desktop, center, same_frame, wait_until, walk
from site_server import Site


TOOLTIP_LAYER = 103
TEXT_ATTRIBUTES = ("title", "label", "value", "identifier")


class BrowserError(RuntimeError):
    """The app did not reach the state a scenario needs to start."""


class Browser:
    def __init__(self, app: Path, desktop: Desktop, site: Site):
        self.app, self.desktop, self.site = app, desktop, site
        self.info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        self.pid = 0
        self.window_id: int | None = None  # The window to drive; None means the largest one.
        self.ignored_clicks: list[dict] = []

    # Life cycle

    def running(self) -> int:
        return (self.desktop.call("pid", self.info["CFBundleIdentifier"]) or [0])[0]

    def data_directories(self) -> list[Path]:
        library = Path.home() / "Library"
        identifier = self.info["CFBundleIdentifier"]
        return [library / "Application Support" / "Arcusis Browser", library / "Caches" / self.info["CFBundleName"],
                library / "Caches" / identifier, library / "HTTPStorages" / identifier]

    def reset_profile(self) -> None:
        """Deletes the app's data. Only a disposable runner may do this."""
        if os.environ.get("GITHUB_ACTIONS") != "true":
            raise BrowserError("The profile is only reset on a GitHub Actions runner")
        if self.running():
            raise BrowserError("The app still runs")
        for directory in self.data_directories():
            shutil.rmtree(directory, ignore_errors=True)
        subprocess.run(["defaults", "delete", self.info["CFBundleIdentifier"]], capture_output=True)

    def launch(self) -> None:
        self.window_id = None
        subprocess.run(["open", "-a", self.app], check=True)
        self.pid = wait_until(self.running, 30)
        if not self.pid or not wait_until(self.window, 60):
            raise BrowserError("The app showed no window")
        time.sleep(2)

    def quit(self) -> bool:
        self.desktop.key("q", "cmd")
        stopped = wait_until(lambda: not self.running(), 20)
        return bool(stopped)

    def start_clean(self) -> None:
        """A new profile after a failed check, whatever state the app was left in.

        A failed fullscreen can leave the app without the keyboard, so it no longer hears Command-Q.
        """
        if self.running():
            self.bring_to_front()
            if not self.quit():
                self.stop()
        self.reset_profile()
        self.launch()
        self.skip_first_run()

    def stop(self) -> None:
        """Ends an app that does not quit. Only this process, never by name."""
        if pid := self.running():
            with contextlib.suppress(ProcessLookupError):
                os.kill(pid, signal.SIGKILL)
        if not wait_until(lambda: not self.running(), 20):
            raise BrowserError("The app could not be stopped, so the next scenario cannot start clean")

    # Windows and controls

    def windows(self) -> list[dict]:
        return [item for item in self.desktop.windows(self.pid) if item["alpha"] > 0]

    def floating_windows(self) -> list[dict]:
        """Windows above the ordinary ones, such as picture-in-picture. Tooltips do not count."""
        return [item for item in self.windows() if item["layer"] not in (0, TOOLTIP_LAYER)]

    def window(self) -> dict | None:
        """The chosen window, or the app's largest ordinary one."""
        ordinary = [item for item in self.windows() if item["layer"] == 0]
        if self.window_id:
            return next((item for item in ordinary if item["id"] == self.window_id), None)
        return max(ordinary, key=lambda item: item["frame"]["width"] * item["frame"]["height"], default=None)

    def keyboard_window(self) -> dict | None:
        """The app's window that has the keyboard, as macOS describes it."""
        return self.desktop.call("keyboard-window", self.pid)

    def has_keyboard(self) -> bool:
        """Whether the app is active and its browser window, not a floating one, has the keyboard."""
        window, focused = self.window(), self.keyboard_window()
        return bool(window and focused and "frame" in focused and same_frame(window["frame"], focused["frame"])
                    and self.desktop.session()["frontmostPID"] == self.pid)

    def element(self, text: str) -> dict | None:
        """The first control that carries exactly this text or identifier."""
        for node in walk(self.desktop.tree(self.pid)):
            if "frame" in node and text in (node.get(key) for key in TEXT_ATTRIBUTES):
                return node
        return None

    def elements(self, identifier_prefix: str) -> list[dict]:
        return [node for node in walk(self.desktop.tree(self.pid))
                if node.get("identifier", "").startswith(identifier_prefix)]

    def click_control(self, text: str, timeout: float = 10) -> None:
        node = wait_until(lambda: self.element(text), timeout)
        if not node:
            raise BrowserError(f"No control named {text!r}")
        self.desktop.click(*center(node["frame"]))

    def open_window(self, modifiers: str) -> None:
        """Opens a window with Command-N plus these modifiers, and drives it from now on."""
        before = {item["id"] for item in self.windows()}
        self.desktop.key("n", modifiers)
        opened = wait_until(lambda: [item for item in self.windows()
                                     if item["id"] not in before and item["layer"] == 0], 10)
        if not opened:
            raise BrowserError(f"{modifiers} and N opened no window")
        time.sleep(1)
        self.window_id = opened[0]["id"]

    def first_run_closes(self) -> bool:
        self.click_control("Skip Setup")
        return bool(wait_until(lambda: not self.element("Skip Setup"), 10))

    def skip_first_run(self) -> None:
        """Leaves first-run setup. A click that does nothing is kept in `ignored_clicks`, then repeated once.

        It happens on some cold starts. The cause is not known, so the report must show it.
        """
        if not self.first_run_closes():
            self.ignored_clicks.append({"control": "Skip Setup", "buttonDown": self.desktop.button_down(),
                                        "stacks": self.desktop.stacks(self.pid).splitlines()})
            self.desktop.release()
            time.sleep(1)
            if self.element("Skip Setup") and not self.first_run_closes():
                raise BrowserError("The first-run window did not close")
        time.sleep(1)

    # Pages

    def enter_address(self, url: str, shortcut: str = "t") -> None:
        """Opens a new tab (t) or replaces the current page (l) through the command panel."""
        self.desktop.key(shortcut, "cmd")
        if not wait_until(lambda: self.element("command-search"), 10):
            raise BrowserError("The address field did not open")
        self.desktop.type(url)
        time.sleep(0.3)
        self.desktop.key("return")

    def open(self, path: str, page: str, shortcut: str = "t") -> dict:
        """Opens a test page and waits until it reports."""
        started = time.time()
        self.enter_address(self.site.origin + path, shortcut)
        loaded = self.site.wait(page, "load", since=started, timeout=20)
        if not loaded:
            raise BrowserError(f"{page} did not load")
        time.sleep(1)
        return loaded["state"]

    def origin(self, page: str, around: tuple[float, float]) -> tuple[float, float] | None:
        """Where the page's top-left corner is on screen.

        Found by moving the real mouse over the page and comparing the two positions, so it does
        not trust the window position that the browser tells the page.
        """
        for step in range(4):
            x, y = around[0] + 7 * step, around[1] + 5 * step
            started = time.time()
            self.desktop.move(x, y)
            time.sleep(0.2)
            moved = self.site.events(page, "mousemove", since=started)
            if moved:
                last = moved[-1]["data"]
                return round(x - last["x"], 1), round(y - last["y"], 1)
        return None

    def box(self, page: str, name: str, host: str | None = None) -> dict:
        """An element's frame on screen. For an embedded page, host is the page around it."""
        window = self.window()
        if not window:
            raise BrowserError("The app has no window")
        frame = window["frame"]
        origin = self.origin(page, center(frame))
        if not origin and host:
            origin = self.origin(page, center(self.box(host, "embed")))
        if not origin:  # The middle can belong to an embedded page; the right edge does not.
            origin = self.origin(page, (frame["x"] + frame["width"] - 60, center(frame)[1]))
        state = self.site.state(page)
        if not origin or not state or name not in state["boxes"]:
            raise BrowserError(f"{page} does not show {name} under the mouse")
        local = state["boxes"][name]
        return {**local, "x": local["x"] + origin[0], "y": local["y"] + origin[1]}

    def bring_to_front(self) -> None:
        """Makes the app active again when macOS gave that place to another one, such as Finder."""
        if self.desktop.session()["frontmostPID"] == self.pid:
            return
        subprocess.run(["open", "-a", self.app], check=True)
        wait_until(lambda: self.desktop.session()["frontmostPID"] == self.pid, 5)

    def address_field_opens(self) -> bool:
        """Whether Command-L reaches the browser window. Closes the field again."""
        self.desktop.key("l", "cmd")
        opened = bool(wait_until(lambda: self.element("command-search"), 4))
        if opened:
            self.desktop.key("escape")
            wait_until(lambda: not self.element("command-search"), 4)
        return opened

    def give_keyboard_back(self) -> None:
        """Brings the browser window back after a case, whatever took the keyboard from it.

        Only for cleaning up: check the keyboard first, or a lost keyboard goes unseen.
        """
        self.bring_to_front()
        window = self.window()
        if not window:
            raise BrowserError("The app has no window")
        frame = window["frame"]
        self.desktop.click(frame["x"] + frame["width"] - 40, frame["y"] + frame["height"] / 2)
        time.sleep(0.5)

    def close_tab(self) -> None:
        self.desktop.key("w", "cmd")
        time.sleep(1)

    def click_page(self, page: str, name: str, host: str | None = None) -> float:
        """A real click on the element. Returns when it was made."""
        position = center(self.box(page, name, host))
        time.sleep(0.3)
        started = time.time()
        self.desktop.click(*position)
        return started
