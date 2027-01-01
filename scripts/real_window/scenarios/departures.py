# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Automatic picture-in-picture when the user really leaves a playing video, and returns (#3955, #4039).

0.3.4 leaves the floating video open after some returns. That is rare, so one run can pass there.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import FAIL, Check, Evidence
from scenarios.fullscreen import FullscreenCase, Player, is_clip, is_shaded_clip
from space_order import off_screen, order, read_log
from steps import Case, run_cases, with_new_profile


ROUNDS = 10
OUTSIDE_VIDEO = (300, 400)
OPEN_SPACE_ROUNDS = 3
HOLD_SECONDS = 3
FOLLOW_UP_SECONDS = 10
FOLLOW_UP_INTERVAL = 1.0
SECONDS_BEFORE = 1  # What the page reported just before a departure is kept too.
DRAWN = "the floating video is drawn on the screen"
ABOVE_DOCK = "the whole video is above the Dock"
STAYS_OPEN = "it stays open and keeps playing"
VIDEO = Player("departure")
# Sample between the top buttons and the playback gradient, above the moving square.
CLIP_COLUMNS, CLIP_ROWS = (0.25, 0.5, 0.75), (0.28, 0.34)


def controls_faded(inside: list[list[int]], outside: list[list[int]]) -> bool:
    """At 68% height the playback gradient leaves about one third of the clip's brightness."""
    shaded = sum(is_clip([3 * value for value in pixel]) for pixel in inside)
    return shaded >= 2 and sum(map(is_clip, outside)) >= 2


def click_window(browser: Browser) -> None:
    """Clicks the empty lower part of the page."""
    window = wait_until(browser.window, 5)
    if not window:
        raise BrowserError("The browser window is not on screen")
    frame = window["frame"]
    browser.desktop.click(frame["x"] + frame["width"] / 2, frame["y"] + frame["height"] - 60)


def place_in_the_corner(browser: Browser) -> tuple[float, float]:
    """A point on the other app's window that `other_app("corner")` shows."""
    area = browser.desktop.visible_area()
    return area["x"] + area["width"] - 130, area["y"] + area["height"] - 80


def open_again(browser: Browser) -> None:
    subprocess.run(["open", "-a", browser.app], check=True)


def crop_window(frame: dict, path: Path) -> bool:
    """Saves a cropped screenshot of frame using macOS screencapture. Returns True when written."""
    width, height = int(round(frame["width"])), int(round(frame["height"]))
    if width <= 0 or height <= 0:
        return False
    rect = f"{int(round(frame['x']))},{int(round(frame['y']))},{width},{height}"
    path.parent.mkdir(parents=True, exist_ok=True)
    try:
        done = subprocess.run(["screencapture", "-x", "-R", rect, str(path)],
                              capture_output=True, text=True, timeout=15)
    except (OSError, subprocess.SubprocessError):
        return False
    return done.returncode == 0 and path.is_file()


def restore_from_dock(browser: Browser) -> None:
    """Clicks the small picture of the minimized window at the right end of the Dock."""
    dock = browser.desktop.call("pid", "com.apple.dock")[0]
    picture = wait_until(lambda: browser.desktop.find(dock, subrole="AXMinimizedWindowDockItem"), 5)
    if not picture:
        raise BrowserError("The Dock shows no minimized window")
    browser.desktop.click(*center(picture["frame"]))


# Each departure leaves at the start and yields the way back.


@contextlib.contextmanager
def covered(browser: Browser) -> Iterator[Callable]:
    with browser.desktop.other_app("cover") as app:
        yield app.terminate


@contextlib.contextmanager
def another_app(browser: Browser) -> Iterator[Callable]:
    with browser.desktop.other_app("corner"):
        browser.desktop.click(*place_in_the_corner(browser))
        yield lambda: click_window(browser)


@contextlib.contextmanager
def another_space(browser: Browser) -> Iterator[Callable]:
    """Comes back with the keyboard shortcut for the Space on the left, as a swipe does."""
    with browser.desktop.other_app("space"):
        yield lambda: browser.desktop.key("left", "ctrl+fn")


@contextlib.contextmanager
def another_space_that_closes(browser: Browser) -> Iterator[Callable]:
    """macOS chooses what gets the keyboard once the other app is gone."""
    with browser.desktop.other_app("space") as app:
        yield app.terminate


@contextlib.contextmanager
def minimized(browser: Browser) -> Iterator[Callable]:
    browser.desktop.key("m", "cmd")
    yield lambda: restore_from_dock(browser)


@contextlib.contextmanager
def another_tab(browser: Browser) -> Iterator[Callable]:
    browser.open("/plain.html?name=other-tab", "other-tab")
    yield browser.close_tab


@contextlib.contextmanager
def text_editor(browser: Browser) -> Iterator[Callable]:
    subprocess.run(["open", "-a", "TextEdit", document(browser)], check=True)
    yield lambda: open_again(browser)


@contextlib.contextmanager
def desktop_space(browser: Browser) -> Iterator[Callable]:
    browser.desktop.key("left", "ctrl+fn")
    yield lambda: open_again(browser)


@contextlib.contextmanager
def space_on_the_right(browser: Browser) -> Iterator[Callable]:
    browser.desktop.key("right", "ctrl+fn")
    yield lambda: browser.desktop.key("left", "ctrl+fn")


def document(browser: Browser) -> Path:
    path = browser.desktop.helper.with_name("note.txt")
    path.write_text("Another app\n")
    return path


def open_editor_behind(browser: Browser) -> None:
    """Another app with a window behind the browser window."""
    subprocess.run(["open", "-a", "TextEdit", document(browser)], check=True)
    time.sleep(2)
    open_again(browser)
    time.sleep(1)


def disturbs_the_next_round(checks: list[Check]) -> bool:
    """Whether a check failed that leaves the video open.

    A video that is missing on the other Space, not drawn or too low closes as usual. When it does not, the check
    of the return fails too.
    """
    harmless = (DRAWN, ABOVE_DOCK, STAYS_OPEN)
    return any(item.status == FAIL and not item.name.startswith(harmless) for item in checks)


def repeat_rounds(browser: Browser, evidence: Evidence, start: Callable[[], Departure], rounds: int,
                  leave: Callable) -> None:
    """Starts again with a new profile when a video that stays open would make every later round fail too."""
    departure = start()
    for number in range(1, rounds + 1):
        browser.desktop.assert_no_modifiers(f"at the start of round {number}")
        first = len(evidence.checks)
        departure.round(number, leave)
        browser.desktop.assert_no_modifiers(f"at the end of round {number}")
        if disturbs_the_next_round(evidence.checks[first:]):
            browser.start_clean()
            departure = start()


class Departure:
    view_type = FullscreenCase

    def __init__(self, browser: Browser, evidence: Evidence, name: str, player: Player, fullscreen: bool):
        self.browser, self.player, self.fullscreen = browser, player, fullscreen
        self.view = self.view_type(browser, evidence, player, f"departure {name}")
        # The 0.3.7 player has no bottom bar. Its top shade covers the new sample points.
        self.clip_rows = (0.68, 0.95) if evidence.baseline_version == "0.3.7" else CLIP_ROWS

    def floating(self) -> list[dict]:
        return [item["frame"] for item in self.browser.floating_windows()]

    def check_drawn(self, label: str, image: Path) -> None:
        """The video's own colour is on the picture where its window should be.

        The window list alone is no proof. On another app's fullscreen Space it can hold only Shaar's
        transparent controls, which have the same frame as the video but no title.
        """
        windows = self.browser.floating_windows()
        rows = [self.clip_row(image, windows[0]["frame"], height) for height in self.clip_rows] if windows else []
        # The Dock can cover the lower row, and one of its labels a single point.
        drawn = any(sum(map(is_shaded_clip, row)) >= 2 for row in rows)
        self.view.check(f"{DRAWN} ({label})", drawn,
                        {"pixels": rows, "windows": [{key: item[key] for key in ("title", "layer", "frame")}
                                                       for item in windows]})
        if not drawn and windows:
            self.capture_draw_failure_followup(label, windows[0]["frame"])

    def capture_draw_failure_followup(self, label: str, initial_frame: dict) -> None:
        """Captures 1 cropped PiP screenshot per second for 10s after a draw failure without touching the mouse."""
        if FOLLOW_UP_SECONDS <= 0:
            return
        samples: list[dict] = []
        started = time.monotonic()
        try:
            with tempfile.TemporaryDirectory() as scratch:
                tmp_full = Path(scratch) / "full.png"
                for second in range(1, FOLLOW_UP_SECONDS + 1):
                    remaining = started + second * FOLLOW_UP_INTERVAL - time.monotonic()
                    if remaining > 0:
                        time.sleep(remaining)
                    entry: dict[str, object] = {"second": second, "frame": initial_frame}
                    try:
                        windows = self.browser.floating_windows()
                        frame = windows[0]["frame"] if windows else initial_frame
                        crop_path = self.view.path(f"{label}-draw-fail-+{second:02d}s.png")
                        self.browser.desktop.screenshot(tmp_full)
                        cx, cy = frame["x"] + frame["width"] / 2, frame["y"] + frame["height"] / 2
                        center_pixels = self.browser.desktop.pixels(tmp_full, [(cx, cy)])
                        center_rgb = center_pixels[0] if center_pixels else None
                        rows = [self.clip_row(tmp_full, frame, height) for height in self.clip_rows]
                        saved_png: str | None = None
                        if crop_window(frame, crop_path):
                            saved_png = crop_path.name
                        elif tmp_full.is_file():
                            crop_path.parent.mkdir(parents=True, exist_ok=True)
                            shutil.copy2(tmp_full, crop_path)
                            saved_png = crop_path.name
                        shaded = any(sum(map(is_shaded_clip, row)) >= 2 for row in rows)
                        entry.update({
                            "png": saved_png,
                            "frame": frame,
                            "window_present": bool(windows),
                            "center": center_rgb,
                            "pixels": rows,
                            "drawn": shaded,
                        })
                        print(
                            f"[draw-fail-followup] {self.view.name} {label} +{second:02d}s "
                            f"center={center_rgb} drawn={shaded} frame={frame}",
                            flush=True,
                        )
                    except Exception as error:
                        entry["error"] = str(error)
                        print(
                            f"[draw-fail-followup] {self.view.name} {label} +{second:02d}s error={error}",
                            flush=True,
                        )
                    samples.append(entry)
            self.view.save(f"{label}-draw-fail-followup.json", samples)
        except Exception as error:
            print(f"[draw-fail-followup] {self.view.name} {label} failed to save followup: {error}", flush=True)

    def check_above_dock(self, label: str) -> None:
        """The Dock ends the screen area that macOS calls visible. No window at all is for the other checks."""
        windows = self.browser.floating_windows()
        if not windows:
            return
        frame, visible = windows[0]["frame"], self.browser.desktop.visible_area()
        self.view.check(f"{ABOVE_DOCK} ({label})", frame["y"] + frame["height"] <= visible["y"] + visible["height"],
                        {"video": frame, "visible screen": visible})

    def clip_row(self, image: Path, frame: dict, height: float) -> list[list[int]]:
        y = frame["y"] + frame["height"] * height
        return self.browser.desktop.pixels(image, [(frame["x"] + frame["width"] * part, y) for part in CLIP_COLUMNS])

    def start(self) -> None:
        self.browser.open(self.player.path(self.browser), self.player.page)
        self.view.start_video()

    def opened(self, since: float) -> bool:
        return bool(self.browser.site.wait(self.player.page, "enterpictureinpicture", since=since, timeout=6))

    def check_controls(self, frame: dict) -> None:
        self.browser.desktop.move(*center(frame))
        time.sleep(0.5)
        inside = self.clip_row(self.view.shoot("pointer-inside"), frame, 0.68)
        self.browser.desktop.move(*OUTSIDE_VIDEO)
        time.sleep(0.5)
        outside = self.clip_row(self.view.shoot("pointer-outside"), frame, 0.68)
        self.view.check("the playback bar appears on hover and hides when the pointer leaves",
                        controls_faded(inside, outside), {"inside": inside, "outside": outside})

    def check_away(self, label: str, since: float, leaving: str = "leaving") -> None:
        """Opens, stays open, keeps playing and is really drawn."""
        self.view.check(f"{leaving} opens picture-in-picture ({label})", self.opened(since), self.events(since))
        time.sleep(HOLD_SECONDS)
        image = self.view.shoot(f"{label}-away")
        state = self.browser.site.state(self.player.page)
        self.view.check(f"{STAYS_OPEN} ({label})",
                        state and state["pictureInPicture"] and not state["video"]["paused"] and self.floating(),
                        {"events": self.events(since), "floating": self.floating()})
        self.check_drawn(label, image)

    def record(self, label: str, since: float) -> dict:
        """Keeps what macOS did, so that a video that is missing explains itself."""
        log = read_log(self.log.read_text(encoding="utf-8"))
        left = time.time() - (time.monotonic() - since)  # The watcher and the page have the time of day.
        found = {**order(log, left), "page": self.events(since)}
        self.view.save(f"{label}-order.json", {**found, "off screen": off_screen(log)})
        self.view.save(f"{label}-page.json", self.page_reports(left))
        return found

    def page_reports(self, left: float) -> list[dict]:
        """Everything that the page said, by its own clock in milliseconds after the departure."""
        return [{"ms": round((item["at"] - left) * 1000), "event": item["event"], "data": item["data"],
                 "state": {key: value for key, value in item["state"].items() if key != "boxes"}}
                for item in self.browser.site.events(self.player.page)
                if item["at"] >= left - SECONDS_BEFORE and item["event"] != "mousemove"]

    def round(self, number: int, leave: Callable) -> None:
        self.log = self.view.path(f"round {number}-macos.jsonl")
        with self.browser.desktop.watch(self.browser.pid, self.log, everywhere=True):
            self.leave_and_return(number, leave)

    def leave_and_return(self, number: int, leave: Callable) -> None:
        label = f"round {number}"
        if self.fullscreen and not self.view.enter(label):
            raise BrowserError("The page did not stay fullscreen")
        started = time.monotonic()
        with leave(self.browser) as come_back:
            # The click that activates the other app lands under the new floating window.
            if leave is another_app:
                self.browser.desktop.move(*OUTSIDE_VIDEO)
            self.check_away(label, started)
            if number == 1 and leave is another_app and self.view.evidence.baseline_version != "0.3.7":
                frame = next(iter(self.floating()), None)
                if frame:
                    self.check_controls(frame)
            self.record(label, started)
            self.check_above_dock(label)
            away = self.browser.keyboard_window()
            returned = time.monotonic()
            come_back()
            closed = wait_until(lambda: not self.floating(), 8)
            time.sleep(1)
            self.view.shoot(f"{label}-back")
            state = self.browser.site.state(self.player.page)
            self.view.check(f"returning closes it ({label})",
                            bool(closed and state and not state["pictureInPicture"] and not self.floating()),
                            {"events": self.events(returned), "floating": self.floating(),
                             "frontmost": self.browser.desktop.session().get("frontmost"),
                             "keyboard": {"away": away, "back": self.browser.keyboard_window()}})
        self.view.check(f"the window has its old size again ({label})", self.view.restored(),
                        {"before": self.view.before, "after": (self.browser.window() or {}).get("frame")})

    def events(self, since: float) -> list[str]:
        """What the page reported, in milliseconds after the departure."""
        return [f"{int((item['received'] - since) * 1000)} {item['event']}"
                + (" hidden" if item["state"]["hidden"] else "")
                for item in self.browser.site.events(self.player.page, since=since)
                if item["event"] in ("visibilitychange", "fullscreenchange", "enterpictureinpicture",
                                     "leavepictureinpicture", "pause", "playing")]


# name, starts in fullscreen, way out
DEPARTURES = (
    ("covered by another window", False, covered),
    ("another app", False, another_app),
    ("another Space", False, another_space),
    ("another Space that closes", False, another_space_that_closes),
    ("minimized", False, minimized),
    ("another tab", False, another_tab),
    ("fullscreen to another app", True, text_editor),
    ("fullscreen to the desktop Space", True, desktop_space),
)
OPEN_APP = "to an app that is already fullscreen"


def ten_rounds(name: str, fullscreen: bool, leave: Callable) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        departure = Departure(case.browser, case.evidence, name, VIDEO, fullscreen)
        departure.start()
        if leave is desktop_space:  # It needs a window of another app; without one the browser window is all there is.
            open_editor_behind(case.browser)
        for number in range(1, ROUNDS + 1):
            departure.round(number, leave)
    return action


def start_beside_open_app(departure: Departure) -> None:
    """Goes back from the Space of another app that is fullscreen, and starts the video there."""
    departure.browser.desktop.key("left", "ctrl+fn")
    time.sleep(2)
    open_again(departure.browser)
    departure.start()


def to_an_open_fullscreen_app(case: Case) -> None:
    """The other app is fullscreen before the video floats, so macOS has to add the video to a Space that exists."""
    departure = Departure(case.browser, case.evidence, OPEN_APP, VIDEO, False)
    with case.desktop.other_app("space"):
        start_beside_open_app(departure)
        for number in range(1, OPEN_SPACE_ROUNDS + 1):
            departure.round(number, space_on_the_right)


def run(browser: Browser, evidence: Evidence) -> None:
    cases = {f"departure {name}": ten_rounds(name, fullscreen, leave) for name, fullscreen, leave in DEPARTURES}
    cases[f"departure {OPEN_APP}"] = to_an_open_fullscreen_app
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases.items()})
