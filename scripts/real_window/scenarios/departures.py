# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Automatic picture-in-picture when the user really leaves a playing video, and returns (#3955)."""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from pathlib import Path
import subprocess
import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, wait_until
from evidence import Evidence
from scenarios.fullscreen import FullscreenCase, Player


ROUNDS = 10
HOLD_SECONDS = 3
VIDEO = Player("departure")
PAUSES = Player("departure-pausing", options="pause-when-hidden")


def click_window(browser: Browser) -> None:
    """Clicks the empty lower part of the page."""
    window = wait_until(browser.window, 5)
    if not window:
        raise BrowserError("The browser window is not on screen")
    frame = window["frame"]
    browser.desktop.click(frame["x"] + frame["width"] / 2, frame["y"] + frame["height"] - 60)


def open_again(browser: Browser) -> None:
    subprocess.run(["open", "-a", browser.app], check=True)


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
        screen = browser.desktop.session()["screens"][0]["visible"]
        # Frames of a screen count from the bottom, so this is the same place in both directions.
        full = browser.desktop.screen()["height"]
        browser.desktop.click(screen["x"] + screen["width"] - 130, full - screen["y"] - 80)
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


def document(browser: Browser) -> Path:
    path = browser.desktop.helper.with_name("note.txt")
    path.write_text("Another app\n")
    return path


class Departure:
    def __init__(self, browser: Browser, evidence: Evidence, name: str, player: Player, fullscreen: bool):
        self.browser, self.evidence, self.player, self.fullscreen = browser, evidence, player, fullscreen
        self.view = FullscreenCase(browser, evidence, player)
        self.view.case = f"departure {name}"

    def floating(self) -> list[dict]:
        return [item["frame"] for item in self.browser.floating_windows()]

    def start(self) -> None:
        self.browser.open(self.player.path(self.browser), self.player.page)
        self.view.start_video()

    def opened(self, since: float) -> bool:
        return bool(self.browser.site.wait(self.player.page, "enterpictureinpicture", since=since, timeout=6))

    def round(self, number: int, leave: Callable) -> None:
        label = f"round {number}"
        if self.fullscreen and not self.view.enter(label):
            raise BrowserError("The page did not stay fullscreen")
        started = time.time()
        with leave(self.browser) as come_back:
            opened = self.opened(started)
            self.view.check(f"leaving opens picture-in-picture ({label})", opened, self.events(started))
            time.sleep(HOLD_SECONDS)
            self.view.shoot(f"{number}-away")
            state = self.browser.site.state(self.player.page)
            self.view.check(f"it stays open and keeps playing ({label})",
                            bool(state and state["pictureInPicture"] and not state["video"]["paused"]
                                 and self.floating()), {"events": self.events(started), "floating": self.floating()})
            away = self.browser.keyboard_window()
            returned = time.time()
            come_back()
            closed = wait_until(lambda: not self.floating(), 8)
            time.sleep(1)
            self.view.shoot(f"{number}-back")
            state = self.browser.site.state(self.player.page)
            self.view.check(f"returning closes it ({label})",
                            bool(closed and state and not state["pictureInPicture"] and not self.floating()),
                            {"events": self.events(returned), "floating": self.floating(),
                             "keyboard": {"away": away, "back": self.browser.keyboard_window()}})
        self.view.check(f"the window has its old size again ({label})", self.view.restored(),
                        {"before": self.view.before, "after": (self.browser.window() or {}).get("frame")})

    def events(self, since: float) -> list[str]:
        """The page's own account, in milliseconds after the departure."""
        return [f"{int((item['at'] - since) * 1000)} {item['event']}{' hidden' if item['state']['hidden'] else ''}"
                for item in self.browser.site.events(self.player.page, since=since)
                if item["event"] in ("visibilitychange", "fullscreenchange", "enterpictureinpicture",
                                     "leavepictureinpicture", "pause", "playing")]

    def observe(self, leave: Callable) -> None:
        """Records what happens, without a verdict on it."""
        if self.fullscreen and not self.view.enter("once"):
            raise BrowserError("The page did not stay fullscreen")
        started = time.time()
        with leave(self.browser):
            opened = self.opened(started)
            time.sleep(HOLD_SECONDS)
            self.view.shoot("away")
            self.view.check("observed only", True, {"opened": opened, "floating": self.floating(),
                                                    "events": self.events(started)})


# name, page, starts in fullscreen, way out
DEPARTURES = (
    ("covered by another window", VIDEO, False, covered),
    ("another app", VIDEO, False, another_app),
    ("another Space", VIDEO, False, another_space),
    ("another Space that closes", VIDEO, False, another_space_that_closes),
    ("minimized", VIDEO, False, minimized),
    ("another tab", VIDEO, False, another_tab),
    ("fullscreen to another app", VIDEO, True, text_editor),
    ("fullscreen to the desktop Space", VIDEO, True, desktop_space),
)
OBSERVED = (
    ("pausing page, covered", PAUSES, False, covered),
    ("pausing page, another app", PAUSES, False, another_app),
    ("pausing page, another Space", PAUSES, False, another_space),
    ("pausing page, minimized", PAUSES, False, minimized),
)


def run(browser: Browser, evidence: Evidence) -> None:
    # The desktop Space needs a window of another app; without one the browser window is all there is.
    for name, player, fullscreen, leave in DEPARTURES + OBSERVED:
        departure = Departure(browser, evidence, name, player, fullscreen)
        try:
            departure.start()
            if leave is desktop_space:
                subprocess.run(["open", "-a", "TextEdit", document(browser)], check=True)
                time.sleep(2)
                open_again(browser)
                time.sleep(1)
            if player is PAUSES:
                departure.observe(leave)
            else:
                for number in range(1, ROUNDS + 1):
                    departure.round(number, leave)
        except (BrowserError, DesktopError) as error:
            departure.view.shoot("9-stopped")
            departure.view.check("the case runs to its end", False, str(error))
        browser.start_clean()
