# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page that opens beside another one gets a Shaar window or a Shaar tab, never another kind of window.

In 0.3.4 a Shift-click and Open Link in New Window show nothing: the page loads and runs where nobody can
see it. A link with target=_blank is the control: it opens a tab in every build. The element tree decides,
because every Shaar window has Shaar's own address control.
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser, BrowserError
from desktop import center, same_frame, wait_until, walk
from evidence import Evidence
from steps import Case, app_nodes, run_cases
from tabs import ROW


OPENER, TARGET, NEXT = "link-host", "link-target", "link-next"
SHAAR_CONTROL = "browser.chrome."
COMMAND = "Open Link in New Window"
SETTLE_SECONDS = 2


def place(case: Case, name: str) -> tuple[float, float]:
    return center(case.browser.box(OPENER, name))


def shift_click(case: Case) -> None:
    where, started = place(case, "link"), time.monotonic()
    case.desktop.shift_click(*where)
    clicked = case.site.wait(OPENER, "link", since=started, timeout=3)
    if not clicked or not clicked["data"]["shift"]:
        raise BrowserError("The page did not see a click with Shift held down")


def menu_command(case: Case) -> None:
    case.desktop.right_click(*place(case, "link"))
    item = wait_until(lambda: next((node for node in app_nodes(case) if node.get("role") == "AXMenuItem"
                                    and node.get("title") == COMMAND and "frame" in node), None), 5, 0.3)
    case.look("menu")
    if not item:
        case.desktop.key("escape")
        raise BrowserError(f"The menu of a link has no {COMMAND}")
    case.desktop.click(*center(item["frame"]))


def click_on(name: str) -> Callable[[Case], None]:
    return lambda case: case.desktop.click(*place(case, name))


def described(case: Case) -> list[dict]:
    """The app's windows as macOS lists them, each with what its element tree says about it."""
    shown = [node for node in case.desktop.tree(case.browser.pid).get("children", []) if "frame" in node]

    def describe(window: dict) -> dict:
        matching = [item for item in shown if same_frame(item["frame"], window["frame"])]
        node = next((item for item in matching if item.get("title", "") == window["title"]), next(iter(matching), {}))
        names = {item.get("identifier", "") for item in walk(node)}
        own = sorted(name for name in names if name.startswith(SHAAR_CONTROL))
        return {**{key: window[key] for key in ("id", "title", "owner", "layer", "frame")},
                "kind": [node.get("role"), node.get("subrole")], "shaar controls": own}

    return [describe(window) for window in case.browser.windows()]


def open_beside(case: Case, action: Callable[[Case], None], label: str) -> tuple[bool, list[dict]]:
    """Opens the page from a new profile. Gives whether it loaded, and the windows that were not there before."""
    case.browser.start_clean()
    case.browser.open(f"/new_window_links.html?name={OPENER}&target={TARGET}", OPENER, "l")
    before, started = described(case), time.monotonic()
    action(case)
    loaded = bool(case.site.wait(TARGET, "load", since=started, timeout=15))
    time.sleep(SETTLE_SECONDS)
    after = described(case)
    case.look(label)
    case.save(f"{label}-compared.json", {"before": before, "after": after})
    known = {item["id"] for item in before}
    return loaded, [item for item in after if item["id"] not in known]


def target_tabs(case: Case) -> int:
    return sum(f"Page {TARGET}" in node.get("label", "") for node in case.browser.elements(ROW))


def in_front(case: Case, opened: list[dict]) -> bool:
    """Whether keys go to the new window. A new tab is in the window that has the keyboard already."""
    return not opened or case.browser.bring_window_forward(opened[0]["id"])


def on_screen(case: Case, opened: list[dict]) -> bool:
    return bool(opened or target_tabs(case))


def check_kind(case: Case, loaded: bool, opened: list[dict]) -> None:
    case.check("the page loads", loaded)
    tabs = target_tabs(case)
    right = all(item["shaar controls"] for item in opened) if opened else tabs == 1
    case.check("what opens is a Shaar window or a Shaar tab", right, {"new windows": opened, "tabs": tabs})


def remaining(case: Case, opened: list[dict]) -> dict:
    ids = {item["id"] for item in opened}
    return {"windows": [item["title"] for item in case.browser.windows() if item["id"] in ids],
            "page": bool(case.site.state(TARGET, timeout=2))}


def check_close(case: Case, opened: list[dict]) -> None:
    """In a Shaar window the first Command-W closes the last page and the next one the empty window."""
    name = "Command-W closes it"
    if not on_screen(case, opened):
        case.check(name, False, {"on screen": False, "page still runs": bool(case.site.state(TARGET, timeout=2))})
        return
    if not in_front(case, opened):
        case.check(name, False, "the new window does not take the keyboard")
        return
    presses = 0
    left = remaining(case, opened)
    while any(left.values()) and presses < 2:
        case.desktop.key("w", "cmd")
        presses += 1
        time.sleep(SETTLE_SECONDS)
        left = remaining(case, opened)
    case.look("closed")
    case.check(name, presses > 0 and not any(left.values()), {"presses": presses, "left": left})


def next_page_problem(case: Case) -> str:
    try:
        case.browser.open(f"/titled.html?name={NEXT}", NEXT, "t")
    except BrowserError as error:
        return str(error)
    return ""


def check_new_tab(case: Case, opened: list[dict]) -> None:
    """Command-T must work in the window that opened, and must not bring up yet another one."""
    name = "Command-T opens a page in the same window"
    if not on_screen(case, opened):
        case.not_tested(name, "nothing opened on the screen")
        return
    if not in_front(case, opened):
        case.check(name, False, "the new window does not take the keyboard")
        return
    before = [item["id"] for item in case.browser.ordinary_windows()]
    problem = next_page_problem(case)
    case.look("command-t")
    after = [item["id"] for item in case.browser.ordinary_windows()]
    case.check(name, not problem and after == before,
               {"problem": problem, "windows before": before, "windows after": after})


def check_quit(case: Case, opened: list[dict]) -> None:
    name = "Command-Q quits while it is open"
    if not all(any(item["id"] == other["id"] for other in case.browser.windows()) for item in opened):
        case.not_tested(name, "the new window was already gone")
        return
    in_front(case, opened)
    app_in_front = case.desktop.session()["frontmostPID"] == case.browser.pid
    stopped = case.browser.quit()
    case.check(name, stopped, {"app in front": app_in_front})
    if not stopped:
        case.look("still-running")
        case.browser.stop()


def opens(action: Callable[[Case], None]) -> Callable[[Case], None]:
    """Opens the page to look at it and close it, again to work in it and quit."""
    def start(case: Case) -> None:
        loaded, opened = open_beside(case, action, "opened")
        check_kind(case, loaded, opened)
        check_close(case, opened)
        _, opened = open_beside(case, action, "opened-again")
        check_new_tab(case, opened)
        check_quit(case, opened)
    return start


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "link with target=_blank": opens(click_on("blank")),
        "Shift-click on a link": opens(shift_click),
        "Open Link in New Window": opens(menu_command),
        "window.open without a size": opens(click_on("plain")),
        "window.open with a size": opens(click_on("sized"))})
