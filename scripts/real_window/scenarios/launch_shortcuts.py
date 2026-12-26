# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A start: nothing comes before the browser window, and a shortcut pressed right then does its work (#4083).

0.3.6 and older start with an animation and a sound, so what is said about the start itself is not tested there. The
shortcuts are pressed as soon as the browser window is there, in every version.
"""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from steps import Case, run_cases
from tabs import check_on_screen, click_tabs, open_tabs, quit_app


PAGES = ("harbour", "kestrel", "lantern", "meadow")
RESTORED = "lantern"
BROWSER_WINDOW, SKIP = "sidebar.leading", "Skip Setup"
OLD_START = "the last release starts with an animation"


def start(case: Case, expected: str = BROWSER_WINDOW) -> dict:
    """Starts the app and waits for this control. Returns the seconds, and what was seen and heard until then."""
    browser, started = case.browser, time.monotonic()
    browser.window_id = None
    subprocess.run(["open", "-a", browser.app], check=True)
    browser.pid = wait_until(browser.running, 30, 0.05) or 0
    if not browser.pid:
        raise BrowserError("The app did not start")
    covered = heard = False

    def is_there() -> bool:
        nonlocal covered, heard
        floating = bool(browser.floating_windows())
        covered, heard = covered or floating, heard or browser.is_heard()
        return not floating and bool(browser.window()) and bool(browser.element(expected))
    if not wait_until(is_there, 60, 0.1):
        raise BrowserError(f"{expected!r} did not appear after the start")
    return {"seconds": round(time.monotonic() - started, 1), "covered": covered, "heard": heard}


def check_start(case: Case, seen: dict) -> None:
    case.save("start.json", seen)
    for name, passed in {"nothing covers the screen before the window": not seen["covered"],
                         "the start makes no sound": not seen["heard"]}.items():
        if case.browser.has_old_setup:
            case.not_tested(name, OLD_START)
        else:
            case.check(name, passed, seen)


def plain_start(case: Case) -> None:
    quit_app(case)
    check_start(case, start(case))
    case.look("started")


def restart_and_press(case: Case, key: str, modifiers: str) -> None:
    """Presses the shortcut as soon as the browser window is there."""
    click_tabs(case, RESTORED)
    quit_app(case)
    start(case)
    case.desktop.key(key, modifiers)
    time.sleep(0.5)
    case.look("after-the-key")


def control_tab(case: Case) -> None:
    """After a restart nothing was used yet, so the first other tab of the sidebar is next (#4086)."""
    restart_and_press(case, "tab", "ctrl")
    check_on_screen(case, "Control-Tab shows the first other tab", PAGES[0], PAGES)


def command_two(case: Case) -> None:
    restart_and_press(case, "2", "cmd")
    check_on_screen(case, "Command-2 shows the second tab", PAGES[1], PAGES)


def panel_text(case: Case) -> str | None:
    """The text in the command panel, or None when it is closed."""
    field = wait_until(lambda: case.browser.element("command-search"), 4)
    return field and field.get("value", "")


def command_l(case: Case) -> None:
    restart_and_press(case, "l", "cmd")
    text = panel_text(case)
    case.check("Command-L opens the panel with the page's address", text is not None and RESTORED in text, text)
    case.desktop.key("escape")


def command_t(case: Case) -> None:
    restart_and_press(case, "t", "cmd")
    if panel_text(case) is not None:
        case.desktop.type("otter")
        wait_until(lambda: panel_text(case) == "otter", 3)
    text = panel_text(case)
    case.check("Command-T opens an empty panel that takes typing", text == "otter", text)
    case.desktop.key("escape")


def new_profile(case: Case) -> None:
    """Setup comes first, and a shortcut does not get past it."""
    quit_app(case)
    case.browser.reset_profile()
    check_start(case, start(case, SKIP))
    case.desktop.key("tab", "ctrl")
    time.sleep(1)
    case.look("setup")
    case.check("first-run setup still comes before the browser window",
               bool(case.browser.element(SKIP)) and not case.browser.element(BROWSER_WINDOW))
    case.browser.skip_first_run()


def run(browser: Browser, evidence: Evidence) -> None:
    open_tabs(Case(browser, evidence, "launch shortcuts"), PAGES)
    run_cases(browser, evidence, {
        "a start": plain_start,
        "Control-Tab right after the start": control_tab,
        "Command-2 right after the start": command_two,
        "Command-L right after the start": command_l,
        "Command-T right after the start": command_t,
        "the first start": new_profile})
