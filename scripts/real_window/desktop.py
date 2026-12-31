# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The screen, mouse and keyboard of a logged-in Mac, through the compiled desktop.swift helper."""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
import json
import os
from pathlib import Path
import select
import shutil
import subprocess
import time


HELPER_SOURCE = Path(__file__).with_name("desktop.swift")
KEYS = {
    "b": 11, "c": 8, "d": 2,
    "return": 36, "tab": 48, "space": 49, "backspace": 51, "escape": 53, "a": 0, "f": 3, "l": 37, "q": 12, "t": 17,
    "w": 13, "g": 5, "h": 4, "j": 38, "n": 45, "o": 31, "p": 35, "r": 15, "s": 1, "0": 29, "=": 24, "-": 27,
    "end": 119, "down": 125, "2": 19, "i": 34, "`": 50, "comma": 43, "m": 46, "left": 123, "right": 124, "[": 33, "]": 30,
    "y": 16, "u": 32, "v": 9, "1": 18, "9": 25, "k": 40, "up": 126, "z": 6,
}

Moves = list[tuple[int, int]]
LATE_KEYS = 50  # ms. The tool used to end this long after the last key, whether macOS had it or not.
PROMPT_OWNERS = ("UserNotificationCenter", "CoreServicesUIAgent", "universalAccessAuthWarn")
REFUSALS = ("Don\u2019t Allow", "Don't Allow", "Deny", "Cancel")
ISOLATES = dict.fromkeys(range(0x2066, 0x206A))


class DesktopError(RuntimeError):
    """macOS refused the request, so nothing can be concluded about the app."""


class ClickNotCounted(DesktopError):
    """macOS took a click of the test tool not even the second time. That is no failure of the app."""


def require_hosted_runner() -> None:
    """Settings and files of a Mac may change when it is deleted after the run, and on no other."""
    if os.environ.get("GITHUB_ACTIONS") != "true":
        raise DesktopError("Settings and files of this Mac are changed on GitHub Actions only")


def remove(path: Path) -> None:
    """Deletes a file or a folder, if it is there. Everything outside a run's own folder goes through here."""
    require_hosted_runner()
    if path.is_dir() and not path.is_symlink():
        shutil.rmtree(path, ignore_errors=True)
    else:
        path.unlink(missing_ok=True)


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


def near_colour(pixel: list[int], wanted: tuple[float, float, float], tolerance: float) -> bool:
    return len(pixel) == 3 and all(abs(got - want) <= tolerance for got, want in zip(pixel, wanted))


def overlap(first: dict, second: dict) -> bool:
    """Whether two frames have a part in common. Frames that only touch do not."""
    return (first["x"] < second["x"] + second["width"] and second["x"] < first["x"] + first["width"]
            and first["y"] < second["y"] + second["height"] and second["y"] < first["y"] + first["height"])


def walk(node: dict) -> Iterator[dict]:
    yield node
    for child in node.get("children", []):
        yield from walk(child)


def without_isolates(text: str) -> str:
    """The text without U+2066 to U+2069. In Hebrew, macOS puts these invisible marks around each inserted phrase, so
    that its direction does not change the rest. Every other mark stays, because the app itself wrote it."""
    return text.translate(ISOLATES)


def static_text(node: dict) -> str:
    """What a dialog says, without the names of its buttons."""
    said = (item.get("value") or item.get("title") or "" for item in walk(node) if item.get("role") == "AXStaticText")
    return " ".join(text for text in said if text)


class Desktop:
    # Extra seconds for processes that at times answer nothing. A scenario sets a table of its own.
    patience: dict[int, float] = {}

    def __init__(self, build_directory: Path):
        build_directory.mkdir(parents=True, exist_ok=True)
        self.helper = build_directory / "desktop"
        self.lost_clicks: list[dict] = []  # What macOS did not count at first, from the start of the job.
        self.typing: list[str] = []  # Typing that macOS or the app took late or not at all, from the start of the job.
        subprocess.run(["swiftc", "-O", "-swift-version", "5", "-o", self.helper, HELPER_SOURCE], check=True)

    def before_key(self) -> None:
        """Nothing. A case can put its own step here, such as answering a question of macOS."""

    def call(self, *arguments: object, timeout: float = 60):
        done = subprocess.run([self.helper, *map(str, arguments)], capture_output=True, text=True,
                              timeout=timeout)
        if done.returncode:
            raise DesktopError(f"{arguments[0]}: {done.stderr.strip()}")
        return json.loads(done.stdout) if done.stdout else None

    def session(self) -> dict:
        return self.call("session")

    def pointer(self) -> tuple[float, float]:
        """Where the real macOS pointer is right now, in screen points."""
        place = self.call("pointer")
        return place["x"], place["y"]

    def reduces_motion(self) -> bool:
        """Whether macOS tells apps that start now to reduce motion."""
        return self.call("reduce-motion")["on"]

    def modifiers(self) -> dict[str, list[str]]:
        """Modifier keys currently reported as held by macOS HID and combined session state."""
        return self.call("modifiers")

    def secure_input(self) -> dict:
        """Whether macOS Secure Event Input is enabled and which PID holds kCGSSessionSecureInputPID."""
        return self.call("secure-input")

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

    def visible_area(self) -> dict:
        """The screen without the menu bar and the Dock."""
        return self.session()["screens"][0]["visible"]

    def windows(self, pid: int | None = None) -> list[dict]:
        """Windows on screen, front to back."""
        return [item for item in self.call("windows") if pid is None or item["pid"] == pid]

    def click(self, x: float, y: float, count: int = 1) -> dict:
        """Repeats once what macOS did not count, and says what that was.

        A press that macOS counted is never repeated, so a click that the app ignores stays ignored.
        """
        known = len(self.lost_clicks)
        counted = self.call("click", x, y, count)
        if not counted["down"]:
            counted = self.repeat("the whole click", counted, "click", x, y, count)
        counted = self.let_go(counted)
        if min(counted["down"], counted["up"]) < count:
            raise ClickNotCounted(f"macOS did not count a click at {x:.0f}, {y:.0f}: {counted}")
        return counted | {"lost at first": [item["lost"] for item in self.lost_clicks[known:]]}

    def let_go(self, counted: dict) -> dict:
        """Repeats the release where the pointer is, if macOS counted only the press."""
        if counted["up"] >= counted["down"]:
            return counted
        again = self.repeat("the release", counted, "release")
        return counted | {"up": counted["up"] + again["up"]}

    def repeat(self, lost: str, counted: dict, *arguments: object) -> dict:
        again = self.call(*arguments)
        self.lost_clicks.append({"lost": lost, **counted, "repeated": again})
        return again

    @contextlib.contextmanager
    def prepared_click(self, x: float, y: float) -> Iterator[Callable]:
        """Moves the pointer there at once and yields the click, which then comes without a delay."""
        with subprocess.Popen([self.helper, "click-when-told", str(x), str(y)], text=True,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as helper:
            if helper.stdout.readline() != "ready\n":
                raise DesktopError("The click could not be prepared")

            def click() -> None:
                helper.stdin.write("click\n")
                helper.stdin.flush()

            yield click
        if helper.returncode:
            raise DesktopError("The prepared click failed")

    def right_click(self, x: float, y: float) -> None:
        self.call("right-click", x, y)
        time.sleep(0.6)  # The menu opens.

    def shift_click(self, x: float, y: float) -> None:
        self.call("shift-click", x, y)

    def click_with(self, x: float, y: float, modifiers: str = "", button: str = "left") -> None:
        """One click with modifier keys, for example "cmd+shift", or with the middle button."""
        self.call("click-with", x, y, modifiers, button)

    def command_click(self, x: float, y: float) -> None:
        self.call("command-click", x, y)

    def click_and_key(self, x: float, y: float, name: str, modifiers: str = "") -> None:
        """Presses the shortcut at the moment the click ends."""
        self.call("click-key", x, y, KEYS[name], modifiers)

    def move(self, x: float, y: float) -> None:
        self.call("move", x, y)

    def counted_click(self, control: str, x: float, y: float) -> dict:
        """One click that is never repeated, with what macOS counted and whether it holds the button afterwards."""
        before = self.call("click-counts")
        self.call("click", x, y, 1)
        return {"control": control, "before": before, "after": self.call("click-counts"),
                "buttonDown": self.button_down()}

    def received(self, click: dict) -> bool:
        """Whether macOS has counted the press and the release of this click by now."""
        before, now = click["before"]["hid"], self.call("click-counts")["hid"]
        return now["down"] > before["down"] and now["up"] > before["up"]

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

    def drag(self, start: tuple[float, float], target: tuple[float, float], during: Callable | None = None) -> dict:
        """Calls during while the button is down and the pointer rests on the target."""
        return self.drag_on(start, target, during and (lambda go: during()))

    def drag_on(self, start: tuple[float, float], target: tuple[float, float],
                during: Callable[[Callable[[float, float], None]], object] | None) -> dict:
        """The same, but during gets a function that takes the pointer to another place, with the button down.

        Gives what macOS counted. If it lost the release, it still holds the button, so the release is repeated.
        """
        known = len(self.lost_clicks)
        command = [self.helper, "drag", *map(str, (*start, *target))]
        with self._hand([*command, "hold"] if during else command) as hand:
            if during:
                def wait_for(word: str) -> None:
                    ready, _, _ = select.select([hand.stdout], [], [], 15)
                    line = hand.stdout.readline() if ready else ""
                    if line.strip() != word:
                        raise DesktopError(f"drag: helper did not reach hold state ({line!r})")

                def go(x: float, y: float) -> None:
                    hand.stdin.write(f"{x} {y}\n")
                    hand.stdin.flush()
                    wait_for("there")

                wait_for("held")
                during(go)
                hand.stdin.close()
            if hand.wait(30):
                raise DesktopError("drag: the system refused the input")
            counted = json.loads(hand.stdout.read())
        counted = self.let_go(counted)
        if not counted["down"] or not counted["up"]:
            raise ClickNotCounted(f"macOS did not count a drag from {start} to {target}: {counted}")
        return counted | {"lost at first": [item["lost"] for item in self.lost_clicks[known:]]}

    def drag_then_key(self, start: tuple[float, float], target: tuple[float, float], name: str, modifiers: str) -> dict:
        """Presses the shortcut 0.1 seconds after the drop. Returns when the button went up and the key went down."""
        return self._drag_and_tell("drag-key", *start, *target, KEYS[name], modifiers)

    def drag_and_watch(self, start: tuple[float, float], target: tuple[float, float], pid: int, *labels: str) -> dict:
        """Notes for one second after the drop which of the app's buttons with these labels are selected."""
        return self._drag_and_tell("drag-watch", *start, *target, pid, *labels)

    def time_answers(self, pid: int, start: tuple[float, float], first: tuple[float, float],
                     second: tuple[float, float], seconds: float, held: bool) -> list[float]:
        """How many ms the app's main thread took for each answer while the pointer moved to and fro."""
        return self.call("time-answers", pid, *start, *first, *second, seconds, "held" if held else "free")

    def _drag_and_tell(self, *arguments: object) -> dict:
        with self._hand([self.helper, *map(str, arguments)]) as hand:
            said, _ = hand.communicate(timeout=60)
            if hand.returncode:
                raise DesktopError(f"{arguments[0]}: the system refused the input")
        return json.loads(said)

    @contextlib.contextmanager
    def _hand(self, command: list) -> Iterator[subprocess.Popen]:
        """A helper that holds the mouse button. When the drag fails, it ends and the button is let go."""
        hand = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        try:
            yield hand
        except BaseException:
            if hand.poll() is None:
                hand.terminate()
                with contextlib.suppress(subprocess.TimeoutExpired):
                    hand.wait(5)
            with contextlib.suppress(DesktopError):
                self.release()
            raise
        finally:
            hand.stdin.close()
            hand.stdout.close()

    def scroll(self, x: float, y: float, pixels: int) -> None:
        """A negative amount moves down the page."""
        self.call("scroll", x, y, pixels)

    def trackpad(self, x: float, y: float, *gestures: tuple[Moves, Moves]) -> None:
        """Gestures without a pause between them: the moves of two fingers, and the glide after they lift."""
        self.call("trackpad", x, y, *(",".join(f"{dx}:{dy}" for dx, dy in moves)
                                      for gesture in gestures for moves in gesture))

    def key(self, name: str, modifiers: str = "") -> None:
        self.before_key()
        self.call("key", KEYS[name], modifiers)

    def keys(self, names: tuple[str, ...], modifiers: str, pause: int) -> None:
        """Presses the keys with only this many milliseconds between them."""
        self.before_key()
        self.call("keys", modifiers, pause, *(KEYS[name] for name in names))

    def press_and_type(self, name: str, modifiers: str, text: str, milliseconds: float = 10) -> None:
        """Presses the shortcut and types at once, without waiting for what it opens. A line break is Return.

        An é is typed with the dead key: Option-E, then E. A hosted Mac needs more than these milliseconds from key to
        key, about 40 for 10 and about 230 for 125.
        """
        self.before_key()
        self.call("press-and-type", KEYS[name], modifiers, text, milliseconds)

    def hold_control(self, *names: str) -> None:
        """Presses the keys in turn while Control stays down, then lets go of Control."""
        self.call("hold-control", *(KEYS[name] for name in names))

    def hold_command(self, *names: str) -> None:
        """The same with Command, as for changing the app with Command-Tab."""
        self.call("hold-command", *(KEYS[name] for name in names))

    def type(self, text: str) -> str:
        """Says how many letters macOS counted. Fewer than all, or some only late, is also a note for the report."""
        self.before_key()
        counted = self.call("type", text)
        taken = min(counted["down"], counted["up"])
        said = f"macOS counted {taken} of {counted['letters']} letters, {counted['ms']} ms after the last was sent"
        if taken < counted["letters"] or counted["ms"] > LATE_KEYS:
            self.typing.append(f"{said}: {text!r}")
        return said

    def sounding(self) -> list[dict]:
        """The programs that send sound to a device now, each with its number and its path."""
        return self.call("sounding")

    def activate(self, pid: int) -> None:
        self.call("activate", pid)

    def raise_window(self, pid: int, frame: dict) -> bool:
        """Asks macOS to bring the app's window with this frame to the front, even when it is covered."""
        return self.call("raise", pid, frame["x"], frame["y"], frame["width"], frame["height"])["raised"]

    def place_window(self, pid: int, frame: dict, target: dict) -> None:
        """Gives the app's window with this frame another place and size, to prepare a case."""
        self.call("place", pid, *(item[key] for item in (frame, target) for key in ("x", "y", "width", "height")))

    def tree(self, pid: int, depth: int = 40, include_menu_bar: bool = False) -> dict:
        return self._read(pid, "tree", pid, depth, *["menu-bar"] * include_menu_bar)

    def parts(self, pid: int, *identifiers: str) -> dict:
        """The app's windows, each with a flat list of the elements whose identifier or label starts in one of these
        ways. An empty text means all of them.

        Much quicker than the whole tree. Leaves out web pages and what lies beside the window.
        """
        return self._read(pid, "parts", pid, *identifiers)

    def _read(self, pid: int, *arguments: object) -> dict:
        """Reads once. An app with patience has to answer first, and is read again when it stopped in between."""
        patience = self.patience.get(pid, 0)
        deadline = time.monotonic() + patience
        while True:
            answers = not patience or wait_until(lambda: self.call("answers", pid)["answers"],
                                                 deadline - time.monotonic(), 0.5)
            read = self.call(*arguments, timeout=60 + patience) if answers else {"whole": False}
            if read.get("whole", not patience or not read.get("unanswered")):
                return read
            if time.monotonic() >= deadline:
                raise DesktopError("The app left questions about its elements without an answer")

    def sheet(self, pid: int) -> dict | None:
        """The app's open sheet. Reads no web page: one in the macOS web engine cannot answer while its question is
        open, and reading the whole tree then takes 20 seconds."""
        return self.call("sheet", pid) or None

    def find(self, pid: int, **wanted: str) -> dict | None:
        """The first accessibility element whose attributes equal all the wanted ones."""
        return next((node for node in walk(self.tree(pid))
                     if all(node.get(key) == value for key, value in wanted.items())), None)

    def dismiss_system_prompt(self) -> str | None:
        """Answers a macOS permission prompt with Don't Allow, and returns its text."""
        for window in self.windows():
            if window["owner"] not in PROMPT_OWNERS:
                continue
            tree = self.tree(window["pid"])
            refuse = next((node for node in walk(tree) if node.get("role") == "AXButton" and "frame" in node
                           and (node.get("title") or node.get("label") or "") in REFUSALS), None)
            if refuse:
                self.click(*center(refuse["frame"]))
                time.sleep(1)
                return static_text(tree)
        return None

    def pixels(self, image: Path, points: list[tuple[float, float]]) -> list[list[int]]:
        return self.call("pixels", image, *(value for point in points for value in point))

    def screenshot(self, path: Path) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        for attempt in range(2):
            try:
                subprocess.run(["screencapture", "-x", path], check=True, timeout=30)
                break
            except subprocess.CalledProcessError as error:
                if attempt:
                    raise
                print(f"screencapture failed with exit {error.returncode}, retrying once", flush=True)
                time.sleep(0.5)
        if not path.is_file():
            raise DesktopError("screencapture wrote no image")

    @contextlib.contextmanager
    def other_app(self, mode: str, *fullscreen_delay: int) -> Iterator[subprocess.Popen]:
        """Another app's window in front of everything, gone at the end. See showOtherApp.

        The delay belongs to the mode "space". It is in milliseconds, and 500 without it.
        """
        app = subprocess.Popen([self.helper, "other-app", mode, *map(str, fullscreen_delay)])
        try:
            time.sleep(2)
            yield app
        finally:
            app.terminate()
            app.wait(10)

    @contextlib.contextmanager
    def watch(self, pid: int, log: Path, everywhere: bool = False) -> Iterator[None]:
        """Records what macOS reports about the app, one JSON object per line. See Watcher."""
        log.parent.mkdir(parents=True, exist_ok=True)
        with log.open("w") as output:
            watcher = subprocess.Popen([self.helper, "watch", str(pid), *["everywhere"] * everywhere],
                                       stdout=output)
            try:
                wait_until(lambda: log.stat().st_size > 0, 5)
                yield
            finally:
                watcher.terminate()
                watcher.wait(10)
