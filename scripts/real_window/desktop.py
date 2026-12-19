# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The screen, mouse and keyboard of a logged-in Mac, through the compiled desktop.swift helper."""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
import json
from pathlib import Path
import select
import subprocess
import time


HELPER_SOURCE = Path(__file__).with_name("desktop.swift")
KEYS = {"return": 36, "tab": 48, "space": 49, "escape": 53, "a": 0, "f": 3, "l": 37, "q": 12, "t": 17, "w": 13,
        "g": 5, "j": 38, "n": 45, "o": 31, "p": 35, "r": 15, "s": 1, "0": 29, "=": 24, "-": 27, "end": 119, "down": 125}

PROMPT_OWNERS = ("UserNotificationCenter", "CoreServicesUIAgent", "universalAccessAuthWarn")
REFUSALS = ("Don\u2019t Allow", "Don't Allow", "Deny", "Cancel")


class DesktopError(RuntimeError):
    """macOS refused the request, so nothing can be concluded about the app."""


def wait_until(condition: Callable, timeout: float, interval: float = 0.1):
    """The condition's first true value, or its last value once the time is up."""
    deadline = time.monotonic() + timeout
    while True:
        value = condition()
        if value or time.monotonic() >= deadline:
            return value
        time.sleep(interval)


def center(frame: dict) -> tuple[float, float]:
    return frame["x"] + frame["width"] / 2, frame["y"] + frame["height"] / 2


def same_frame(first: dict, second: dict, tolerance: float = 2) -> bool:
    return all(abs(first[key] - second[key]) <= tolerance for key in ("x", "y", "width", "height"))


def walk(node: dict) -> Iterator[dict]:
    yield node
    for child in node.get("children", []):
        yield from walk(child)


class Desktop:
    def __init__(self, build_directory: Path):
        build_directory.mkdir(parents=True, exist_ok=True)
        self.helper = build_directory / "desktop"
        subprocess.run(["swiftc", "-O", "-swift-version", "5", "-o", self.helper, HELPER_SOURCE], check=True)

    def call(self, *arguments: object):
        done = subprocess.run([self.helper, *map(str, arguments)], capture_output=True, text=True, timeout=60)
        if done.returncode:
            raise DesktopError(f"{arguments[0]}: {done.stderr.strip()}")
        return json.loads(done.stdout) if done.stdout else None

    def session(self) -> dict:
        return self.call("session")

    def modifiers(self) -> dict[str, list[str]]:
        """Modifier keys currently reported as held by macOS HID and combined session state."""
        return self.call("modifiers")

    def assert_no_modifiers(self, when: str) -> None:
        """Fails loudly if macOS still reports any modifier key held."""
        state = self.modifiers()
        if not isinstance(state, dict) or not {"hid", "combined"}.issubset(state):
            raise DesktopError(f"Unexpected modifier state {when}: {state!r}")
        held: dict[str, list[str]] = {}
        for source in ("hid", "combined"):
            keys = state[source]
            if not isinstance(keys, list):
                raise DesktopError(f"Unexpected modifier state {when}: {state!r}")
            if keys:
                held[source] = sorted(str(key) for key in keys)
        if held:
            raise DesktopError(f"Modifier keys still held {when}: {held}")

    def screen(self) -> dict:
        return self.session()["screens"][0]["frame"]

    def windows(self, pid: int | None = None) -> list[dict]:
        """Windows on screen, front to back."""
        return [item for item in self.call("windows") if pid is None or item["pid"] == pid]

    def click(self, x: float, y: float, count: int = 1) -> None:
        self.call("click", x, y, count)

    def move(self, x: float, y: float) -> None:
        self.call("move", x, y)

    def button_down(self) -> bool:
        """Whether macOS thinks the left mouse button is held."""
        return self.call("button")["down"]

    def release(self) -> None:
        """Lets go of the left mouse button where the pointer is."""
        self.call("release")

    def stacks(self, pid: int) -> str:
        """What the app's threads are doing, for a report about an app that does not react."""
        result = subprocess.run(["sudo", "-n", "sample", str(pid), "1", "-mayDie", "-file", "/dev/stdout"],
                                capture_output=True, text=True, timeout=60)
        return result.stdout or result.stderr

    def drag(self, start: tuple[float, float], target: tuple[float, float], during: Callable | None = None) -> None:
        """Calls during while the button is down and the pointer rests on the target."""
        command = [self.helper, "drag", *map(str, (*start, *target))]
        if during is None:
            hand = subprocess.Popen(command)
            try:
                if hand.wait(30):
                    raise DesktopError("drag: the system refused the input")
            except BaseException:
                if hand.poll() is None:
                    hand.terminate()
                    with contextlib.suppress(subprocess.TimeoutExpired):
                        hand.wait(5)
                with contextlib.suppress(DesktopError):
                    self.release()
                raise
            return

        hand = subprocess.Popen([*command, "hold"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        try:
            assert hand.stdout is not None and hand.stdin is not None
            ready, _, _ = select.select([hand.stdout], [], [], 15)
            line = hand.stdout.readline() if ready else ""
            if line.strip() != "held":
                raise DesktopError(f"drag: helper did not reach hold state ({line!r})")
            during()
            hand.stdin.close()
            if hand.wait(30):
                raise DesktopError("drag: the system refused the input")
        except BaseException:
            if hand.poll() is None:
                hand.terminate()
                with contextlib.suppress(subprocess.TimeoutExpired):
                    hand.wait(5)
            with contextlib.suppress(DesktopError):
                self.release()
            raise
        finally:
            if hand.stdin and not hand.stdin.closed:
                hand.stdin.close()
            if hand.stdout and not hand.stdout.closed:
                hand.stdout.close()

    def scroll(self, x: float, y: float, pixels: int) -> None:
        """A negative amount moves down the page."""
        self.call("scroll", x, y, pixels)

    def key(self, name: str, modifiers: str = "") -> None:
        self.call("key", KEYS[name], modifiers)

    def type(self, text: str) -> None:
        self.call("type", text)

    def activate(self, pid: int) -> None:
        self.call("activate", pid)

    def tree(self, pid: int, depth: int = 40, include_menu_bar: bool = False) -> dict:
        if include_menu_bar:
            return self.call("tree", pid, depth, "menu-bar")
        return self.call("tree", pid, depth)

    def find(self, pid: int, **wanted: str) -> dict | None:
        """The first accessibility element whose attributes equal all the wanted ones."""
        return next((node for node in walk(self.tree(pid))
                     if all(node.get(key) == value for key, value in wanted.items())), None)

    def dismiss_system_prompt(self) -> str | None:
        """Answers a macOS permission prompt with Don't Allow, and returns its text."""
        for window in self.windows():
            if window["owner"] not in PROMPT_OWNERS:
                continue
            nodes = list(walk(self.tree(window["pid"])))
            refuse = next((node for node in nodes if node.get("role") == "AXButton" and "frame" in node
                           and (node.get("title") or node.get("label") or "") in REFUSALS), None)
            if refuse:
                self.click(*center(refuse["frame"]))
                time.sleep(1)
                return " ".join(node["value"] for node in nodes
                                if node.get("role") == "AXStaticText" and "value" in node)
        return None

    def pixels(self, image: Path, points: list[tuple[float, float]]) -> list[list[int]]:
        return self.call("pixels", image, *(value for point in points for value in point))

    def screenshot(self, path: Path) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        subprocess.run(["screencapture", "-x", path], check=True, timeout=30)
        if not path.is_file():
            raise DesktopError("screencapture wrote no image")

    @contextlib.contextmanager
    def watch(self, pid: int, log: Path) -> Iterator[None]:
        """Records what macOS reports about the app, one JSON object per line."""
        log.parent.mkdir(parents=True, exist_ok=True)
        with log.open("w") as output:
            watcher = subprocess.Popen([self.helper, "watch", str(pid)], stdout=output)
            try:
                wait_until(lambda: log.stat().st_size > 0, 5)
                yield
            finally:
                watcher.terminate()
                watcher.wait(10)
