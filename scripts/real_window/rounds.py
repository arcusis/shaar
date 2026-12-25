# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Many rounds of one case. Every round starts the app, does its steps, quits, and says how all of it went."""

from __future__ import annotations

from collections.abc import Callable
import contextlib
from datetime import datetime
import time

from app_ends import ended_normally, ends_of
from browser import Browser, BrowserError
from crash_reports import programs, reports_about
from desktop import DesktopError, center, same_frame, wait_until, walk
from scenarios.dialogs import PromptCase, texts
from scenarios.session import find, press
from steps import with_new_profile


ROUNDS_FILE = "rounds.json"
ORDINARY = ("ordinary-1", "ordinary-2")
LEAVE, DOWNLOAD = "Leave this page?", "A download is still running"
STAY, YES = "Cancel", ("Leave", "Close window", "Quit")
QUIT_SECONDS = 35  # The app waits at most 30 seconds for a page.
SHEET_SECONDS = 0.6  # A question takes no yes in its first half second.


class Round:
    """One round: what the steps noted, and what went wrong."""

    def __init__(self, case: PromptCase, number: int):
        self.case, self.browser, self.desktop, self.number = case, case.browser, case.desktop, number
        self.seen: dict[str, object] = {"round": number}
        self.problems: list[str] = []
        self.waited: list[float] = []  # Seconds until a window that the round asked for was on screen.

    def note(self, name: str, value: object) -> None:
        self.seen[name] = value

    def problem(self, text: str) -> None:
        self.problems.append(text)
        self.case.look(f"round-{self.number}")

    # Windows

    def is_open(self, window: int) -> bool:
        return any(item["id"] == window for item in self.browser.windows())

    def open_window(self, modifiers: str, seconds: float = 10) -> float:
        """Opens a window with these keys, drives it from now on, and says how long it took."""
        before, started = {item["id"] for item in self.browser.ordinary_windows()}, time.monotonic()
        self.press_key("n", modifiers)
        opened = wait_until(lambda: [item for item in self.browser.large_windows() if item["id"] not in before],
                            seconds, 0.02)
        if not opened:
            raise BrowserError("No new window came")
        self.browser.window_id = opened[0]["id"]
        return round(time.monotonic() - started, 2)

    def private_window(self) -> int:
        self.open_window("cmd+shift")
        time.sleep(1)
        return self.browser.window_id

    def open_page(self, path: str, page: str, shortcut: str = "l") -> None:
        """Opens a page of the test site. A private window asks first, because the address is plain HTTP."""
        started = time.monotonic()
        self.browser.enter_address(self.browser.site.origin + path, shortcut)
        if find(self.browser, "Continue with HTTP", "AXButton", timeout=5):
            press(self.browser, "Continue with HTTP", "AXButton")
        if not self.browser.site.wait(page, "load", since=started, timeout=20):
            raise BrowserError(f"{page} did not load")
        time.sleep(0.5)

    def elements_of(self, window: int) -> dict:
        """The element tree of exactly this window, or an empty one."""
        frame = next((item["frame"] for item in self.browser.ordinary_windows() if item["id"] == window), None)
        trees = self.desktop.tree(self.browser.pid).get("children", [])
        return next((node for node in trees if frame and "frame" in node and same_frame(node["frame"], frame)), {})

    def press_red_button(self, window: int) -> None:
        button = next((node for node in walk(self.elements_of(window))
                       if node.get("subrole") == "AXCloseButton" and "frame" in node), None)
        if not button:
            raise BrowserError("The window has no close button")
        self.desktop.click(*center(button["frame"]))

    def close_window(self, window: int) -> None:
        self.browser.bring_window_forward(window)
        self.press_key("w", "cmd+shift")
        if not wait_until(lambda: not self.is_open(window), 10):
            raise BrowserError("Shift-Command-W did not close the window")

    def press_key(self, key: str, modifiers: str) -> None:
        """These keys would close or quit whatever program is in front, so it must be this app."""
        if self.desktop.session()["frontmostPID"] != self.browser.pid:
            raise BrowserError("Another program is in front")
        self.desktop.key(key, modifiers)

    # Questions

    def question(self) -> dict[str, dict]:
        """Everything on screen by its text while a question is open. Empty when none is, or when the app just ended."""
        with contextlib.suppress(DesktopError):
            shown = {text: node for node in Browser._visible_nodes(self.desktop.tree(self.browser.pid))
                     if "frame" in node for text in texts({**node, "children": []})}
            return shown if LEAVE in shown or DOWNLOAD in shown else {}
        return {}

    def answer(self, yes: bool, seconds: float = 10) -> str | None:
        """Answers the next question. Says which one it was, or nothing when none comes."""
        shown = wait_until(lambda: self.browser.running() and self.question(), seconds, 0.1)
        if not shown:
            return None
        time.sleep(SHEET_SECONDS)
        button = next(shown[name] for name in (YES if yes else (STAY,)) if name in shown)
        self.desktop.click(*center(button["frame"]))
        wait_until(lambda: not self.browser.running() or not self.question(), 5, 0.1)
        return LEAVE if LEAVE in shown else DOWNLOAD

    def expect(self, question: str, yes: bool) -> None:
        came = self.answer(yes)
        if came != question:
            raise BrowserError(f"Expected the question {question!r}, and {came!r} came")

    # The end of the app

    def command_q(self) -> None:
        self.press_key("q", "cmd")

    def quit_after_a_problem(self) -> None:
        with contextlib.suppress(BrowserError, DesktopError):
            if self.browser.running():
                self.browser.bring_to_front()
                self.desktop.key("q", "cmd")

    def end(self) -> None:
        """Says yes to whatever is asked until the app is gone."""
        until, answered = time.monotonic() + QUIT_SECONDS, 0
        while self.browser.running() and time.monotonic() < until:
            answered += bool(self.answer(True, 1))
        self.note("questions at the end", answered)
        if self.browser.running():
            self.problem("the app did not quit")
            self.browser.stop()


def open_ordinary(case: PromptCase) -> None:
    for page in ORDINARY:
        case.browser.open(f"/titled.html?name={page}", page, "l" if page == ORDINARY[0] else "t")


def saved_pages(browser: Browser) -> list[str]:
    """The ordinary pages in the saved windows."""
    file = browser.data_directories()[0] / "workspace.json"
    text = file.read_text(encoding="utf-8").replace("\\/", "/") if file.is_file() else ""
    return [page for page in ORDINARY if f"name={page}" in text]


def one_round(case: PromptCase, number: int, steps: Callable[[Round], None], keeps_pages: bool) -> Round:
    browser, this = case.browser, Round(case, number)
    names = programs(browser.app, browser.info["CFBundleExecutable"])
    before, started = reports_about(names), time.monotonic()
    if not browser.running():
        browser.launch()
    browser.window_id = None
    pid, began = browser.pid, datetime.now()
    try:
        steps(this)
    except (BrowserError, DesktopError) as error:
        this.problem(str(error))
        this.quit_after_a_problem()
    this.end()
    ends = ends_of(browser.info["CFBundleIdentifier"], pid, began)
    this.note("end", ends)
    if not ended_normally(ends):
        this.problems.append("the app did not end normally")
    if reports_about(names) - before:
        this.problems.append("macOS wrote a report")
    if keeps_pages and saved_pages(browser) != list(ORDINARY):
        this.problems.append("the ordinary pages are not saved")
    this.note("seconds", round(time.monotonic() - started, 1))
    this.note("waited", this.waited)
    return this


def rounds(steps: Callable[[Round], None], count: int, keeps_pages: bool = True) -> Callable[[PromptCase], None]:
    """The case that repeats these steps. A way that closes the ordinary window saves no pages."""
    def action(case: PromptCase) -> None:
        done: list[Round] = []
        try:
            open_ordinary(case)
            for number in range(1, count + 1):
                if number > 1 and not keeps_pages:
                    case.browser.launch()
                    open_ordinary(case)
                done.append(one_round(case, number, steps, keeps_pages))
        finally:
            case.save(ROUNDS_FILE, [{**this.seen, "problems": this.problems} for this in done])
        good = [this for this in done if not this.problems]
        case.check("every round went as expected", len(good) == count,
                   [f"round {this.number}: {', '.join(this.problems)}" for this in done if this.problems])
    return with_new_profile(action)
