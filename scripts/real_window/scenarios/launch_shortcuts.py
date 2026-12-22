# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Shortcuts pressed while the launch animation covers the screen (#4083).

0.3.4 loses them: the animation runs to its end, no panel opens and the restored tab stays.
Command-W, the other app and first-run setup behave the same in 0.3.4. They guard against a fix
that goes too far.
With Reduce Motion on, the animation ends by itself after 2 seconds, which hides a lost key. So the
cases run with it off, except for one with a key inside those 2 seconds.
"""

from __future__ import annotations

import subprocess
import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from reduce_motion import reduce_motion
from steps import Case, run_cases
from tabs import check_on_screen, click_tabs, comes_on_screen, on_screen, open_tabs, quit_app, row


PAGES = ("harbour", "kestrel", "lantern", "meadow")
RESTORED = "lantern"
BROWSER_WINDOW = "sidebar.leading"
# Left alone, the animation shows the browser window after 8.6 seconds.
SHORTEST_ANIMATION = 6
LATEST_KEY = 4.5
# With Reduce Motion on, it shows the browser window after 2 seconds.
LATEST_KEY_REDUCED = 1.5
QUICK = 2.5


def animation_is_alone(case: Case) -> bool:
    return bool(case.browser.floating_windows()) and not case.browser.ordinary_windows()


def menus_are_ready(case: Case) -> bool:
    tree = case.desktop.tree(case.browser.pid, 2, include_menu_bar=True)
    bar = next((node for node in tree.get("children", []) if node.get("role") == "AXMenuBar"), {})
    return len(bar.get("children", [])) > 4


def launch_animation(case: Case) -> float:
    """Starts the app and returns when the animation was first seen."""
    subprocess.run(["open", "-a", case.browser.app], check=True)
    case.browser.pid = wait_until(case.browser.running, 30) or 0
    if not case.browser.pid or not wait_until(lambda: animation_is_alone(case), 30):
        raise BrowserError("The launch animation did not appear")
    return time.monotonic()


def start_to_animation(case: Case) -> float:
    """The same, once the app can take keys."""
    seen = launch_animation(case)
    wait_until(lambda: menus_are_ready(case), LATEST_KEY, 0.2)
    case.shoot("animation")
    return seen


def wait_for_browser(case: Case) -> None:
    if not wait_until(lambda: not case.browser.floating_windows() and case.browser.element(BROWSER_WINDOW), 30, 0.3):
        raise BrowserError("The browser window did not appear after the launch animation")


def key_is_early(case: Case, seen: float, latest: float = LATEST_KEY) -> bool:
    """Whether a key pressed now comes well before the animation ends by itself."""
    return time.monotonic() - seen < latest and animation_is_alone(case)


def restart_and_press(case: Case, key: str, modifiers: str) -> bool:
    """Presses the shortcut during the animation. False when the runner was too slow for that."""
    click_tabs(case, RESTORED)
    quit_app(case)
    seen = start_to_animation(case)
    early = key_is_early(case, seen)
    case.desktop.key(key, modifiers)
    shown = bool(wait_until(case.browser.window, QUICK))
    wait_for_browser(case)
    case.look("after-the-key")
    if early:
        case.check("the browser window appears right after the key", shown)
        return True
    case.not_tested("the browser window appears right after the key", "the animation was almost over before the key")
    return False


def control_tab(case: Case) -> None:
    """After a restart nothing was used yet, so the first other tab of the sidebar is next (#4086)."""
    if restart_and_press(case, "tab", "ctrl"):
        check_on_screen(case, "Control-Tab shows the first other tab", PAGES[0], PAGES)
    else:
        case.not_tested("Control-Tab shows the first other tab", "the key came too late")


def command_two(case: Case) -> None:
    if restart_and_press(case, "2", "cmd"):
        check_on_screen(case, "Command-2 shows the second tab", PAGES[1], PAGES)
    else:
        case.not_tested("Command-2 shows the second tab", "the key came too late")


def panel_text(case: Case) -> str | None:
    """The text in the command panel, or None when it is closed."""
    field = wait_until(lambda: case.browser.element("command-search"), 4)
    return field and field.get("value", "")


def command_l(case: Case) -> None:
    name = "Command-L opens the panel with the page's address"
    if not restart_and_press(case, "l", "cmd"):
        case.not_tested(name, "the key came too late")
        return
    text = panel_text(case)
    case.check(name, text is not None and RESTORED in text, text)
    case.desktop.key("escape")


def command_t(case: Case) -> None:
    name = "Command-T opens an empty panel that takes typing"
    if not restart_and_press(case, "t", "cmd"):
        case.not_tested(name, "the key came too late")
        return
    if panel_text(case) is not None:
        case.desktop.type("otter")
        wait_until(lambda: panel_text(case) == "otter", 3)
    text = panel_text(case)
    case.check(name, text == "otter", text)
    case.desktop.key("escape")


def command_w(case: Case) -> None:
    """Also the control for the other cases: without a reveal the animation takes its full time."""
    click_tabs(case, RESTORED)
    quit_app(case)
    seen = start_to_animation(case)
    early = key_is_early(case, seen)
    case.desktop.key("w", "cmd")
    wait_until(case.browser.window, 20)
    length = time.monotonic() - seen
    wait_for_browser(case)
    case.look("after-the-key")
    if not early:
        case.not_tested("the animation continues after Command-W", "the key came too late")
        return
    case.check("the animation continues after Command-W", length >= SHORTEST_ANIMATION, round(length, 1))
    labels = [row(case, name).get("label") for name in PAGES]
    case.check("no tab closes", len(labels) == len(PAGES) and comes_on_screen(case, RESTORED), labels)


def another_app(case: Case) -> None:
    name = "Shaar does not come forward while another app is in use"
    click_tabs(case, RESTORED)
    quit_app(case)
    finder = case.desktop.call("pid", "com.apple.finder")[0]
    seen = start_to_animation(case)
    case.desktop.activate(finder)
    in_front = wait_until(lambda: case.desktop.session()["frontmostPID"] == finder, 2)
    if not in_front or not key_is_early(case, seen):
        case.not_tested(name, "Finder did not become the active app during the animation")
        wait_for_browser(case)
        return
    case.desktop.key("tab", "ctrl")
    time.sleep(1.5)
    front = case.desktop.session()["frontmost"]
    case.check(name, front == "Finder" and animation_is_alone(case), front)
    wait_for_browser(case)
    case.look("after-the-animation")
    case.browser.bring_to_front()
    shown = on_screen(case, PAGES)
    case.check("the tab stays the same", shown == RESTORED, shown)


def new_profile(case: Case) -> None:
    quit_app(case)
    case.browser.reset_profile()
    seen = start_to_animation(case)
    early = key_is_early(case, seen)
    case.desktop.key("tab", "ctrl")
    setup = wait_until(lambda: case.browser.element("Skip Setup"), 30, 0.3)
    case.look("setup")
    name = "first-run setup still comes before the browser window"
    if early:
        case.check(name, bool(setup) and not case.browser.element(BROWSER_WINDOW))
    else:
        case.not_tested(name, "the key came too late")
    case.browser.skip_first_run()


def short_animation(case: Case) -> None:
    name = "Command-2 shows the second tab"
    click_tabs(case, RESTORED)
    quit_app(case)
    seen = launch_animation(case)
    wait_until(lambda: menus_are_ready(case), LATEST_KEY_REDUCED)
    early = key_is_early(case, seen, LATEST_KEY_REDUCED)
    case.desktop.key("2", "cmd")
    wait_for_browser(case)
    case.look("after-the-key")
    if early:
        check_on_screen(case, name, PAGES[1], PAGES)
    else:
        case.not_tested(name, "the key came too late")


FULL_ANIMATION = {
    "Control-Tab during the launch animation": control_tab,
    "Command-2 during the launch animation": command_two,
    "Command-L during the launch animation": command_l,
    "Command-T during the launch animation": command_t,
    "Command-W during the launch animation": command_w,
    "Control-Tab in another app during the launch animation": another_app,
    "Control-Tab during the first launch": new_profile,
}


def run(browser: Browser, evidence: Evidence) -> None:
    preparation = Case(browser, evidence, "launch shortcuts")
    open_tabs(preparation, PAGES)
    with reduce_motion(browser.desktop, True) as changed:
        if changed:
            run_cases(browser, evidence, {"Command-2 with Reduce Motion on": short_animation})
        else:
            preparation.not_tested("a key during the short animation", "macOS does not report Reduce Motion as on")
    with reduce_motion(browser.desktop, False) as changed:
        if changed:
            run_cases(browser, evidence, FULL_ANIMATION)
        else:
            preparation.not_tested("keys during the full animation", "macOS does not report Reduce Motion as off")
