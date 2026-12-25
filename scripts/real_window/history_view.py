# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The history that Command-Y opens: a page of the window, or a panel with an engine before 73."""

from __future__ import annotations

from collections.abc import Callable
import re
import time

from browser import Browser, BrowserError
from desktop import center, static_text, wait_until, walk


PAGE, ROW = "history.page", "history.row"
EMPTY = re.compile(r"\b0 recent pages|Your days start here|Pages you visit appear here")
REMOVE = re.compile(r"Remove (.+) at \S+ from history")
DELETE = "Delete from History"
NO_MATCHES = re.compile(r"No matches|No pages found|Try other words")
SEARCH = "Search History"


def opened(browser: Browser) -> dict | None:
    """The page or the panel. The sidebar beside it shows titles too, and does not count."""
    nodes = [node for child in browser.desktop.tree(browser.pid).get("children", [])
             if child.get("role") != "AXMenuBar" for node in walk(child)]
    return next((node for node in nodes if node.get("role") == "AXSheet"), None) \
        or next((node for node in nodes if node.get("identifier") == PAGE), None)


def is_page(history: dict) -> bool:
    return history.get("identifier") == PAGE


def buttons(node: dict) -> list[dict]:
    return [item for item in walk(node) if item.get("role") == "AXButton"]


def text(browser: Browser) -> str:
    """Everything the history says, with its rows, which are buttons. Empty if it is not open."""
    history = opened(browser)
    if not history:
        return ""
    said = (static_text(history), *(button.get("label") or "" for button in buttons(history)))
    return " ".join(part for part in said if part)


def is_empty(shown: str) -> bool:
    return bool(EMPTY.search(shown))


def rows(browser: Browser) -> list[dict]:
    history = opened(browser)
    return [node for node in walk(history) if node.get("identifier") == ROW] if history else []


def titles(browser: Browser) -> list[str]:
    """The listed pages from top to bottom. A title of a test page has no comma."""
    history = opened(browser)
    if not history:
        return []
    if is_page(history):
        return [buttons(row)[0].get("label", "").split(",")[0] for row in rows(browser) if buttons(row)]
    return [found[1] for button in buttons(history) if (found := REMOVE.fullmatch(button.get("label", "")))]


def open_history(browser: Browser) -> None:
    browser.desktop.key("y", "cmd")
    if not wait_until(lambda: opened(browser), 10, 0.3):
        raise BrowserError("Command-Y did not open the history")


def close_history(browser: Browser) -> None:
    """The panel closes with Escape, and the page like a tab."""
    history = opened(browser)
    if not history:
        return
    browser.desktop.key(*(("w", "cmd") if is_page(history) else ("escape",)))
    if not wait_until(lambda: not opened(browser), 5):
        raise BrowserError("The history did not close")


def wait_for(browser: Browser, expected: Callable[[str], bool]) -> str:
    """What the history says as soon as it says what is expected, or in the end."""
    wait_until(lambda: expected(text(browser)), 10, 0.4)
    time.sleep(1.5)  # An empty list can be one that is still loading.
    return text(browser)


def search(browser: Browser, words: str, expected: Callable[[str], bool]) -> str:
    """Types into the search field of the open history. What the history shows then."""
    field = wait_until(lambda: browser.element(SEARCH), 8, 0.3)
    if not field:
        raise BrowserError("The history has no search field")
    browser.desktop.click(*center(field["frame"]))
    time.sleep(0.6)
    browser.desktop.key("a", "cmd")
    browser.desktop.type(words)
    return wait_for(browser, expected)


def scroll_to(browser: Browser, title: str, steps: int = 60) -> list[str]:
    """Scrolls the page down until it lists this title or nothing older comes. The titles that it lists then."""
    listed = titles(browser)
    frame = opened(browser)["frame"]
    x, y = frame["x"] + frame["width"] / 2, frame["y"] + frame["height"] * 3 / 4
    for _ in range(steps):
        if title in listed:
            break
        browser.desktop.scroll(x, y, -20_000)  # Far more than one answer of the engine fills.
        if not wait_until(lambda: titles(browser) != listed, 15, 0.3):
            break
        listed = titles(browser)
    return listed


def remove(browser: Browser, title: str) -> None:
    """Deletes one page with the button of its row, which the page shows under the pointer."""
    history = opened(browser)
    if not history:
        raise BrowserError("The history is not open")
    if is_page(history):
        row = next((row for row in rows(browser) if title in (buttons(row)[0].get("label") or "")), None)
        if not row:
            raise BrowserError(f"The history does not list {title}")
        browser.desktop.move(*center(row["frame"]))
        time.sleep(0.5)
        row = next(row for row in rows(browser) if title in (buttons(row)[0].get("label") or ""))
        button = next((button for button in buttons(row) if button.get("label") == DELETE), None)
    else:
        button = next((button for button in buttons(history)
                       if (found := REMOVE.fullmatch(button.get("label", ""))) and found[1] == title), None)
    if not button:
        raise BrowserError(f"The row of {title} has no button that deletes it")
    browser.desktop.click(*center(button["frame"]))
    time.sleep(1)
