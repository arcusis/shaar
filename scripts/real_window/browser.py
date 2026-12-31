# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The shipping app, driven the way a person drives it."""

from __future__ import annotations

from collections.abc import Callable
import contextlib
import os
from pathlib import Path
import plistlib
import signal
import subprocess
import time

from desktop import Desktop, center, remove, same_frame, wait_until, walk
from site_server import Site


TOOLTIP_LAYER = 103
LATE_LETTERS = 10  # Seconds to go on looking for the rest of a typed address.
TEXT_ATTRIBUTES = ("title", "label", "value", "identifier")


class BrowserError(RuntimeError):
    """The app did not reach the state a scenario needs to start."""


class WindowLaunchTimeout(BrowserError):
    """The initial application window did not appear within the launch deadline."""


class AddressLost(BrowserError):
    """The address panel is open, but the typed address is not in it."""


class Browser:
    lost_addresses: list[dict] | None = None  # A list allows to type an address once more.
    looks_for_updates = False  # A released app would find the newest version and open a window for it.
    stderr_log: Path | None = None

    def __init__(self, app: Path, desktop: Desktop, site: Site):
        self.app, self.desktop, self.site = app, desktop, site
        self.info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        self.pid = 0
        self.window_id: int | None = None  # The window to drive; None means the largest one.
        self.patience = 0.0  # Extra seconds for a page to load and for the app to quit.
        self.hidden_settings: tuple[str, ...] = ()  # Settings without a switch in the app, on in every new profile.
        self.ignored_clicks: list[dict] = []
        self.setup_clicks: list[dict] = []  # The clicks on Skip Setup in this scenario.
        self.counted_clicks: list[dict] = []  # Every first click on Skip Setup, from the start of the job.
        self.stderr_log: Path | None = None

    # Life cycle

    def pids(self) -> list[int]:
        return list(self.desktop.call("pid", self.info["CFBundleIdentifier"]) or [])

    def running(self) -> int:
        return (self.pids() or [0])[0]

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
        self.window_id = None
        for directory in self.data_directories():
            remove(directory)
        subprocess.run(["defaults", "delete", self.info["CFBundleIdentifier"]], capture_output=True)
        settings = dict.fromkeys(self.hidden_settings, "YES")
        if not self.looks_for_updates:
            settings["SUEnableAutomaticChecks"] = "NO"
        for name, value in settings.items():
            subprocess.run(["defaults", "write", self.info["CFBundleIdentifier"], name, "-bool", value], check=True)
        for env_key, pref_key in (
            ("A1_DISABLE_FEATURES", "A1DisableFeatures"),
            ("A1_ENABLE_FEATURES", "A1EnableFeatures"),
            ("A1_WARMUP_MODE", "A1WarmupMode"),
            ("A1_TRACE_CATEGORIES", "A1TraceCategories"),
            ("A1_TRACE_DURATION", "A1TraceDuration"),
        ):
            if val := os.environ.get(env_key, "").strip():
                subprocess.run(
                    ["defaults", "write", self.info["CFBundleIdentifier"], pref_key, "-string", val],
                    check=True,
                )

    def knows_setting(self, name: str) -> bool:
        """Whether this build has the hidden setting. An older one ignores it without a word."""
        return name.encode() in (self.app / "Contents/MacOS" / self.info["CFBundleExecutable"]).read_bytes()

    @property
    def has_old_setup(self) -> bool:
        """0.3.6 and older start with an animation and a sound, have a setup of six steps, and import in a picture of
        a gate. This can go, with everything that asks for it, once 0.3.7 is the last release.
        """
        return (self.app / "Contents/Resources/Audio").is_dir()

    def start_app(self) -> None:
        """Starts the app as Finder does."""
        command: list[object] = ["open", "-a", self.app]
        if self.stderr_log is not None:
            self.stderr_log.parent.mkdir(parents=True, exist_ok=True)
            command = ["open", "--stderr", self.stderr_log, "-a", self.app]
        extra_args: list[str] = []
        if val := os.environ.get("A1_DISABLE_FEATURES", "").strip():
            extra_args.append(f"--a1-disable-features={val}")
        if val := os.environ.get("A1_ENABLE_FEATURES", "").strip():
            extra_args.append(f"--a1-enable-features={val}")
        if val := os.environ.get("A1_WARMUP_MODE", "").strip():
            extra_args.append(f"--a1-warmup-mode={val}")
        if cats := os.environ.get("A1_TRACE_CATEGORIES", "").strip():
            self._a1_trace_index = getattr(self, "_a1_trace_index", 0) + 1
            trace_dir = Path.cwd() / "build/real-window/traces"
            trace_dir.mkdir(parents=True, exist_ok=True)
            trace_file = str(trace_dir / f"a1-startup-trace-{self._a1_trace_index:02d}.json")
            subprocess.run(
                ["defaults", "write", self.info["CFBundleIdentifier"], "A1TraceFile", "-string", trace_file],
                check=True,
            )
            extra_args.append(f"--a1-trace-categories={cats}")
            extra_args.append(f"--a1-trace-file={trace_file}")
            if dur := os.environ.get("A1_TRACE_DURATION", "").strip():
                extra_args.append(f"--a1-trace-duration={dur}")
        if extra_args:
            command.append("--args")
            command.extend(extra_args)
        subprocess.run(command, check=True)

    def launch(self, start: Callable[[], object] | None = None) -> None:
        """Starts the app as Finder does, or in the given way, and waits for its window."""
        self.window_id = None
        (start or self.start_app)()
        self.pid = wait_until(self.running, 30)
        if not self.pid or not wait_until(self.window, 60):
            raise WindowLaunchTimeout("The app showed no window")
        time.sleep(2)

    def quit(self, require_frontmost: bool = True) -> bool:
        if require_frontmost and self.desktop.session()["frontmostPID"] != self.pid:
            return False
        self.desktop.key("q", "cmd")
        stopped = wait_until(lambda: not self.running(), 20 + self.patience)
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
        """Ends an app that does not quit. Only its own processes, never by name."""
        for pid in self.pids():
            with contextlib.suppress(ProcessLookupError):
                os.kill(pid, signal.SIGKILL)
        if not wait_until(lambda: not self.running(), 20):
            raise BrowserError("The app could not be stopped, so the next scenario cannot start clean")

    def is_heard(self) -> bool:
        """Whether the app sends sound to a device. Its helpers inside the bundle do that. A muted tab sends none."""
        return any(Path(item["path"]).is_relative_to(self.app.resolve()) for item in self.desktop.sounding())

    # Windows and controls

    def windows(self) -> list[dict]:
        return [item for item in self.desktop.windows(self.pid) if item["alpha"] > 0]

    def all_windows(self) -> list[dict]:
        """The app's windows on every Space, also those that are not on the screen."""
        return [item for item in self.desktop.call("windows", "everywhere") if item["pid"] == self.pid]

    def floating_windows(self) -> list[dict]:
        """Windows above the ordinary ones, such as picture-in-picture. Tooltips do not count."""
        return [item for item in self.windows() if item["layer"] not in (0, TOOLTIP_LAYER)]

    def ordinary_windows(self) -> list[dict]:
        """The app's windows without floating ones and tooltips, front to back."""
        return [item for item in self.windows() if item["layer"] == 0]

    def large_windows(self) -> list[dict]:
        """The ordinary windows that can be a browser window, without alerts and small panels."""
        return [item for item in self.ordinary_windows()
                if item["frame"]["width"] > 200 and item["frame"]["height"] > 150]

    def window(self) -> dict | None:
        """The chosen window, or the app's largest ordinary one."""
        ordinary = self.ordinary_windows()
        if self.window_id:
            return next((item for item in ordinary if item["id"] == self.window_id), None)
        return max(ordinary, key=lambda item: item["frame"]["width"] * item["frame"]["height"], default=None)

    def keyboard_window(self) -> dict | None:
        """The app's window that has the keyboard, as macOS describes it."""
        return self.desktop.call("keyboard-window", self.pid)

    def keyboard_state(self) -> dict:
        """Which app is active and which of this app's windows has the keyboard, as macOS sees it."""
        return self.desktop.call("keyboard-state", self.pid)

    def has_keyboard(self) -> bool:
        """Whether the app is active and its browser window, not a floating one, has the keyboard."""
        return self._window_has_keyboard(self.window())

    def _window_has_keyboard(self, window: dict | None) -> bool:
        focused = self.keyboard_window()
        return bool(window and focused and "frame" in focused and same_frame(window["frame"], focused["frame"])
                    and self.desktop.session()["frontmostPID"] == self.pid)

    def window_is_front(self, window_id: int) -> bool:
        """Whether exactly this window is the app's front one and has the keyboard."""
        front = next(iter(self.ordinary_windows()), None)
        return bool(front and front["id"] == window_id and self._window_has_keyboard(front))

    def bring_window_forward(self, window_id: int) -> bool:
        """Puts exactly this window in front with the keyboard. Clicks nothing: a click can miss a covered window."""
        if self.window_is_front(window_id):
            return True
        window = next((item for item in self.ordinary_windows() if item["id"] == window_id), None)
        if not window:
            return False
        self.bring_to_front()
        # The tool raises the rearmost window with this frame, so windows of the same size come one after the other.
        for _ in [item for item in self.ordinary_windows() if same_frame(item["frame"], window["frame"])]:
            self.desktop.raise_window(self.pid, window["frame"])
            if wait_until(lambda: self.window_is_front(window_id), 3):
                return True
        return False

    def close_window(self, window_id: int) -> bool:
        """Closes exactly this window with Command-W. Presses nothing unless it is in front."""
        if not self.bring_window_forward(window_id):
            return False
        self.desktop.key("w", "cmd")
        return bool(wait_until(lambda: all(item["id"] != window_id for item in self.windows()), 6))

    @staticmethod
    def _visible_nodes(node: dict):
        if node.get("role") == "AXMenuBar":
            return
        yield node
        for child in node.get("children", []):
            yield from Browser._visible_nodes(child)

    def element(self, text: str) -> dict | None:
        """The first visible control outside the menu bar that carries exactly this text or identifier."""
        for node in self._visible_nodes(self.desktop.tree(self.pid)):
            frame = node.get("frame")
            if frame and frame.get("width", 0) > 0 and frame.get("height", 0) > 0 \
                    and text in (node.get(key) for key in TEXT_ATTRIBUTES):
                return node
        return None

    def elements(self, identifier_prefix: str) -> list[dict]:
        return [node for node in walk(self.desktop.tree(self.pid))
                if node.get("identifier", "").startswith(identifier_prefix)]

    def keyboard_path(self) -> list[str]:
        """Which elements say that they have the keyboard, from the window inwards."""
        focused = [node for node in walk(self.desktop.tree(self.pid)) if node.get("focused")]
        return [" ".join(filter(None, (node.get("role"), node.get("identifier") or node.get("title"))))
                for node in focused]

    def control(self, text: str, timeout: float = 10) -> dict:
        node = wait_until(lambda: self.element(text), timeout)
        if not node:
            raise BrowserError(f"No control named {text!r}")
        return node

    def click_control(self, text: str, timeout: float = 10) -> None:
        self.desktop.click(*center(self.control(text, timeout)["frame"]))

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
        place = center(self.control("Skip Setup")["frame"])
        click = self.desktop.counted_click("Skip Setup", *place)
        closed = bool(wait_until(lambda: not self.element("Skip Setup"), 10))
        noted = {**click, "worked": closed, "received": closed or self.desktop.received(click)}
        self.counted_clicks.append(noted)
        self.setup_clicks.append(noted)
        return closed

    def click_empty_desktop(self) -> None:
        """A click that no app needs, before the app starts for the first time."""
        screen = self.desktop.screen()
        place = screen["width"] / 4, screen["height"] / 2
        self.counted_clicks.append(self.desktop.counted_click("desktop", *place))

    def skip_first_run(self) -> None:
        """Leaves first-run setup. A click that does nothing is kept in `ignored_clicks`, then repeated once.

        On some cold starts the hosted Mac loses the first click. run.py judges it by what macOS counted.
        """
        if not self.first_run_closes():
            self.ignored_clicks.append({"control": "Skip Setup", "buttonDown": self.desktop.button_down(),
                                        "stacks": self.desktop.stacks(self.pid).splitlines()})
            self.desktop.release()
            time.sleep(1)
            if self.element("Skip Setup") and not self.first_run_closes():
                raise BrowserError("The first-run window did not close")
        time.sleep(14 if os.environ.get("A1_WARMUP_MODE", "").strip() else 1)

    # Pages

    def enter_address(self, url: str, shortcut: str = "t", verify: bool = True) -> None:
        """Opens a new tab (t) or replaces the current page (l) through the command panel."""
        self.desktop.key(shortcut, "cmd")
        if not wait_until(lambda: self.element("command-search"), 10):
            raise BrowserError("The address field did not open")
        self.type_address(url, verify)

    def type_address(self, url: str, verify: bool = True) -> None:
        """Types into the open command panel and presses Return. Letters that come late are only noted."""
        counted = self.desktop.type(url)
        if not verify:
            time.sleep(0.3)
        elif not self.address_comes(url, counted):
            if self.lost_addresses is None:
                raise self.address_lost(url, counted)
            self.type_again(url)
        self.desktop.key("return")

    def typed_address(self) -> str | None:
        return (self.element("command-search") or {}).get("value")

    def address_comes(self, url: str, counted: str) -> bool:
        """Whether the field gets the whole address, if need be late."""
        if wait_until(lambda: self.typed_address() == url, 2):
            return True
        early = self.typed_address()
        if early != url and not wait_until(lambda: self.typed_address() == url, LATE_LETTERS):
            return False
        self.desktop.typing.append(f"command-search had {early!r} after 2 seconds, and {url!r} later. {counted}")
        return True

    def address_lost(self, url: str, counted: str) -> AddressLost:
        return AddressLost(f"command-search has {self.typed_address()!r}, expected {url!r}. The rest never came, also not "
                           f"in {LATE_LETTERS} more seconds. {counted}. Keyboard: {self.keyboard_path()}")

    def type_again(self, url: str) -> None:
        """Types the address once more, for a scenario that allows it, and notes what the field had."""
        self.lost_addresses.append({"typed": url, "in the field": self.typed_address()})
        self.click_control("command-search")
        self.desktop.key("a", "cmd")
        counted = self.desktop.type(url)
        if not self.address_comes(url, counted):
            raise self.address_lost(url, counted)

    def open(self, path: str, page: str, shortcut: str = "t") -> dict:
        """Opens a test page and waits until it reports."""
        started = time.monotonic()
        self.enter_address(self.site.origin + path, shortcut)
        return self.loaded_state(page, started)

    def open_after_lost_address(self, path: str, page: str) -> dict:
        """What a person does when the open panel took no typing: clicks its field and types again."""
        started = time.monotonic()
        self.click_control("command-search")
        self.desktop.key("a", "cmd")
        self.type_address(self.site.origin + path)
        return self.loaded_state(page, started)

    def loaded_state(self, page: str, started: float) -> dict:
        loaded = self.site.wait(page, "load", since=started, timeout=20 + self.patience)
        if not loaded:
            raise BrowserError(f"{page} did not load")
        time.sleep(1)
        return loaded["state"]

    def origin(self, page: str, around: tuple[float, float]) -> tuple[float, float] | None:
        """Where the page's top-left corner is on screen.

        Found by moving the real mouse to two distinct points over the page and checking that both
        yield the same screen-to-page offset, so a stale intermediate mousemove cannot mislead.
        """
        previous: tuple[float, float] | None = None
        for step in range(5):
            x, y = around[0] + 7 * step, around[1] + 5 * step
            self.desktop.move(x, y)
            settled = time.monotonic()
            self.desktop.move(x + 1, y)
            moved = self.site.wait(page, "mousemove", since=settled, timeout=0.6)
            if not moved:
                continue
            time.sleep(0.1)
            latest = self.site.events(page, "mousemove", since=settled)[-1]["data"]
            candidate = (round(x + 1 - latest["x"], 1), round(y - latest["y"], 1))
            if previous and max(abs(candidate[0] - previous[0]), abs(candidate[1] - previous[1])) <= 2:
                return candidate
            previous = candidate
        return previous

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

    def click_in(self, window: dict, page: str, name: str) -> None:
        """A real click on the element in exactly this window, whichever one is larger."""
        origin, state = self.origin(page, center(window["frame"])), self.site.state(page)
        if not origin or not state:
            raise BrowserError(f"{page} does not answer the mouse")
        x, y = center(state["boxes"][name])
        self.desktop.click(origin[0] + x, origin[1] + y)
        time.sleep(0.3)

    def bring_to_front(self) -> None:
        """Makes the app active again when macOS gave that place to another one, such as Finder."""
        if self.desktop.session()["frontmostPID"] == self.pid:
            return
        subprocess.run(["open", "-a", self.app], check=True)
        wait_until(lambda: self.desktop.session()["frontmostPID"] == self.pid, 5)

    def show_pointer(self) -> None:
        """Typing hides the pointer until the mouse moves, and a movement that a program makes does not count as one.
        While it is hidden, nothing in the app looks pointed at. It comes back when another app was in front.
        """
        subprocess.run(["open", "-a", "Finder"], check=True)
        if not wait_until(lambda: self.desktop.session()["frontmostPID"] != self.pid, 5):
            raise BrowserError("Finder did not come to the front")
        self.bring_to_front()

    def shown_address(self) -> str:
        """The address in the toolbar."""
        return next(iter(self.elements("browser.chrome.address")), {}).get("label", "")

    def close_address_field(self) -> bool:
        """Closes the command panel. The first Escape can clear its text only; a click beside it closes it too."""
        for _ in range(2):
            self.desktop.key("escape")
            if wait_until(lambda: not self.element("command-search"), 2):
                return True
        self.give_keyboard_back()
        return bool(wait_until(lambda: not self.element("command-search"), 2))

    def address_field_opens(self) -> bool:
        """Whether Command-L reaches the browser window. Closes the field again."""
        if self.element("command-search") and not self.close_address_field():
            raise BrowserError("The address field was already open and did not close")
        self.desktop.key("l", "cmd")
        opened = bool(wait_until(lambda: self.element("command-search"), 4))
        if opened and not self.close_address_field():
            raise BrowserError("The address field did not close")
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
        started = time.monotonic()
        self.desktop.click(*position)
        return started
