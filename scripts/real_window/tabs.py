# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Steps that need to know which tab is on screen.

The answer comes from the test pages: a page behind another tab reports that it is hidden.
"""

from __future__ import annotations

from collections.abc import Iterable, Iterator
import contextlib
import time

from browser import AddressLost, Browser, BrowserError
from desktop import center, wait_until, walk
from steps import Case


ROW, CLOSE_BUTTON = "sidebar-tab-select-", "sidebar-tab-close-"


def in_order(nodes: Iterable[dict]) -> list[dict]:
    return sorted((node for node in nodes if "frame" in node), key=lambda node: node["frame"]["y"])


def rows(browser: Browser) -> list[dict]:
    """The sidebar's tab rows from top to bottom, of all windows."""
    return in_order(browser.elements(ROW))


def split_buttons(browser: Browser, *pages: str) -> dict[str, dict]:
    """Resolve the exact page titles once, retaining the full AX labels for the native selection watch."""
    buttons = browser.elements("sidebar-split-pane-")
    if not buttons:
        # Baseline releases before v0.3.7 do not expose sidebar-split-pane- identifiers.
        buttons = [node for node in walk(browser.desktop.tree(browser.pid)) if node.get("role") == "AXButton"]
    result = {}
    for page in pages:
        matches = [node for node in buttons if node.get("role") == "AXButton"
                   and any(node.get(key, "").partition(", ")[0] == f"Page {page}"
                           for key in ("label", "title"))]
        if len(matches) != 1:
            raise BrowserError(f"Expected one split button for Page {page}, found {len(matches)}")
        result[page] = matches[0]
    return result


def titles(browser: Browser) -> list[str]:
    """What the rows say: the tab's title, address and pin state."""
    return [node.get("label", "") for node in rows(browser)]


def window_rows(window: dict) -> list[dict]:
    """The tab rows of one window's element tree."""
    return in_order(node for node in walk(window) if node.get("identifier", "").startswith(ROW))


def window_titles(window: dict) -> list[str]:
    return [node.get("label", "") for node in window_rows(window)]


def window_of_tab(browser: Browser, text: str) -> dict:
    """The element tree of the window with a tab that says this, or an empty one."""
    return next((window for window in browser.desktop.tree(browser.pid).get("children", [])
                 if any(text in title for title in window_titles(window))), {})


def tab_count(browser: Browser) -> int:
    return len(browser.elements(ROW))


def open_page(case: Case, path: str, page: str, shortcut: str = "t") -> str:
    """Opens a test page. When the typed address got lost, types it again and returns what was seen."""
    try:
        case.browser.open(path, page, shortcut)
    except AddressLost as lost:
        case.look("address-lost")
        case.browser.open_after_lost_address(path, page)
        return str(lost)
    return ""


def check_addresses(case: Case, seen: Iterable[str]) -> None:
    """A lost address is a fault of the app (#4026). It fails a check, and the case goes on."""
    lost = [text for text in seen if text]
    case.check("the address panel takes every typed address", not lost, lost)


@contextlib.contextmanager
def typing_again(case: Case) -> Iterator[None]:
    """A lost address is typed once more meanwhile, so that the scenario goes on, and it fails a check at the end."""
    lost = case.browser.lost_addresses = []
    try:
        yield
    finally:
        case.browser.lost_addresses = None
        check_addresses(case, map(str, lost))


def open_tabs(case: Case, names: Iterable[str]) -> None:
    """Opens one titled page per name. The first one replaces the empty tab of a new window."""
    check_addresses(case, [open_page(case, f"/titled.html?name={name}", name, "t" if number else "l")
                           for number, name in enumerate(names)])


def row(case: Case, name: str) -> dict:
    """The sidebar row of the page with this name."""
    return row_with(case, f"Page {name}")


def row_with(case: Case, title: str) -> dict:
    found = wait_until(lambda: next((node for node in case.browser.elements(ROW)
                                     if title in node.get("label", "")), None), 8, 0.3)
    if not found:
        raise BrowserError(f"The sidebar has no tab named {title}")
    return found


def on_screen(case: Case, names: Iterable[str], timeout: float = 6) -> str | None:
    """Which of these pages reports now that it is visible."""
    started = time.monotonic()

    def visible() -> str | None:
        latest = {name: case.site.events(name, "state", since=started)[-1:] for name in names}
        return next((name for name, events in latest.items() if events and not events[0]["state"]["hidden"]), None)

    return wait_until(visible, timeout, 0.2)


def comes_on_screen(case: Case, name: str, timeout: float = 8) -> bool:
    return on_screen(case, [name], timeout) == name


def check_on_screen(case: Case, check: str, expected: str, names: Iterable[str]) -> bool:
    shown = comes_on_screen(case, expected)
    return case.check(check, shown, {"expected": expected, "on screen": expected if shown else on_screen(case, names)})


def check_stays(case: Case, check: str, expected: str, names: Iterable[str]) -> bool:
    """A tab that must not change has no state to wait for, so this gives a wrong change time to show."""
    time.sleep(1.5)
    shown = on_screen(case, names)
    return case.check(check, shown == expected, {"expected": expected, "on screen": shown})


def click_tabs(case: Case, *names: str) -> None:
    """Clicks the sidebar rows one after the other, and waits for each page."""
    for name in names:
        case.desktop.click(*center(row(case, name)["frame"]))
        if not comes_on_screen(case, name, 15):
            raise BrowserError(f"A click on its tab did not show Page {name}")
        time.sleep(0.4)


def close_with_mouse(case: Case, name: str) -> None:
    """Closes the tab of the page with this name."""
    close_row(case, row(case, name))


def close_row(case: Case, found: dict) -> None:
    """Closes a tab with the button that its row in the sidebar shows under the pointer."""
    case.desktop.move(*center(found["frame"]))
    button = CLOSE_BUTTON + found["identifier"].removeprefix(ROW)
    case.browser.click_control(button)
    if not wait_until(lambda: not case.browser.element(found["identifier"]), 5):
        raise BrowserError(f"The tab {found.get('label')} did not close")


def quit_app(case: Case) -> None:
    """Quits with Command-Q, so that the open tabs are saved."""
    case.browser.bring_to_front()
    if case.browser.quit():
        return
    case.browser.stop()
    raise BrowserError("The app did not quit with Command-Q")
