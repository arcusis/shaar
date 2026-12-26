# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Settings opened while a private window is in front (#4084).

0.3.4 refuses it: the menu item is off, and Command-Comma and the launcher do nothing. The case with
a regular window in front should pass there.
"""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.private_windows import close_window, open_private_window, open_privately
from scenarios.profiles import SECOND_PROFILE, create_profile
from scenarios.session import close_settings, find, press, press_key, tabs
from steps import Case, app_nodes, run_cases, wait_for_control, with_new_profile
from tabs import quit_app


PAGE = "private-heron"
SECTION = "settings.section."
FIRST_PROFILE = "Personal"
NO_PROFILE = "No Profile Selected"


def settings_window(case: Case) -> dict | None:
    return next((item for item in case.browser.ordinary_windows() if item["title"] == "Settings"), None)


def settings_are_in_front(case: Case) -> bool:
    window = settings_window(case)
    return bool(window and case.browser.window_is_front(window["id"]))


def settings_open(case: Case) -> bool:
    opened = bool(wait_until(lambda: settings_are_in_front(case), 6))
    time.sleep(0.5)
    return opened


def open_settings(case: Case) -> None:
    press_key(case.browser, "comma", "cmd")
    if not settings_open(case):
        raise BrowserError("Command-Comma did not bring Settings to the front")


def comma_opens_settings(case: Case) -> bool:
    """The first press in a case. Without Settings the case has nothing more to test."""
    press_key(case.browser, "comma", "cmd")
    opened = case.check("Command-Comma opens Settings", settings_open(case))
    if not opened:
        case.look("no-settings")
    return opened


def settings_action(case: Case) -> dict | None:
    """The launcher's action, not its first row, which searches the web for the typed word."""
    return next((node for node in app_nodes(case) if node.get("role") == "AXButton" and "frame" in node
                 and node.get("label", "").startswith("Settings, ") and node["label"].endswith("⌘,")), None)


def window_texts(case: Case, title: str | None = None) -> str:
    """Everything the app's windows show as text, or only the window with this title."""
    children = case.desktop.tree(case.browser.pid).get("children", [])
    shown = [child for child in children if child.get("role") == "AXWindow" and title in (None, child.get("title"))]
    return "\n".join(str(node[key]) for window in shown for node in walk(window)
                     for key in ("title", "label", "value") if node.get(key))


def panes_with_private_page(case: Case) -> list[str]:
    """The panes of Settings that show the private page's title or address."""
    found = []
    for section in [node["identifier"] for node in case.browser.elements(SECTION)]:
        press(case.browser, section)
        case.shoot(section.removeprefix(SECTION))
        if PAGE in window_texts(case, "Settings"):
            found.append(section)
    return found


def selected_profile(case: Case) -> str | None:
    """The name in the details of the Profiles pane, or None when older builds select none."""
    press(case.browser, f"{SECTION}profiles")
    field = case.browser.element("settings.renameProfile")
    if field:
        return field.get("value")
    if NO_PROFILE in window_texts(case, "Settings"):
        return None
    raise BrowserError("The Profiles pane shows neither a profile nor the empty state")


def open_private_page(case: Case, path: str = f"/titled.html?name={PAGE}") -> int:
    """Opens the page in a new private window, which the case drives from now on."""
    open_private_window(case)
    case.browser.window_id = case.browser.ordinary_windows()[0]["id"]
    open_privately(case, path, PAGE)
    return case.browser.window_id


def close_private_window(case: Case, window: int) -> None:
    case.browser.bring_window_forward(window)
    close_window(case)
    case.browser.window_id = None


def settings_item(case: Case) -> bool | None:
    """Whether the menu item can be chosen, as the open menu shows it."""
    press(case.browser, case.browser.info["CFBundleName"], "AXMenuBarItem")
    item = find(case.browser, "Settings…", "AXMenuItem", timeout=3)
    case.shoot("app-menu")
    case.desktop.key("escape")
    time.sleep(0.5)
    return item and item.get("enabled")


def shows_nothing_private(case: Case) -> None:
    window = open_private_page(case)
    opened = time.monotonic()
    case.check("the Settings menu item is on", settings_item(case) is True)
    case.check("control: the private window shows the page's title", PAGE in window_texts(case))
    if not comma_opens_settings(case):
        return
    case.look("settings")
    chosen = selected_profile(case)
    case.check("Settings starts with the first profile", chosen == FIRST_PROFILE, chosen)
    shown = panes_with_private_page(case)
    case.check("no pane of Settings shows the private page", not shown, shown)
    case.desktop.key("w", "cmd")
    closed = wait_until(lambda: not settings_window(case), 5)
    stays = case.browser.window_is_front(window)
    loaded_again = bool(case.site.events(PAGE, "load", since=opened))
    case.look("settings-closed")
    case.check("Command-W closes only Settings, and the page does not load again",
               bool(closed) and stays and not loaded_again,
               {"Settings closed": bool(closed), "private window in front": stays, "loaded again": loaded_again})
    close_private_window(case, window)


def keeps_the_profile(case: Case) -> None:
    create_profile(case)
    window = open_private_page(case)
    if not comma_opens_settings(case):
        return
    press(case.browser, f"{SECTION}profiles")
    press(case.browser, SECOND_PROFILE)
    if selected_profile(case) != SECOND_PROFILE:
        raise BrowserError("A click did not select the second profile")
    close_settings(case.browser)
    open_settings(case)
    chosen = selected_profile(case)
    case.look("opened-again")
    case.check("Settings opens again with the profile that was selected", chosen == SECOND_PROFILE, chosen)
    close_settings(case.browser)
    close_private_window(case, window)


def from_the_launcher(case: Case) -> None:
    window = open_private_page(case)
    case.desktop.key("t", "cmd")
    wait_for_control(case, "command-search")
    case.desktop.type("Settings")
    action = wait_until(lambda: settings_action(case), 5)
    case.look("launcher")
    if not case.check("the launcher offers Settings", bool(action)):
        return
    case.desktop.click(*center(action["frame"]))
    opened = settings_open(case)
    case.look("settings")
    case.check("Settings in the launcher opens Settings", opened)
    if opened:
        close_settings(case.browser)
        close_private_window(case, window)


def behind_a_sheet(case: Case) -> None:
    window = open_private_page(case)
    press_key(case.browser, "y", "cmd+alt")
    wait_for_control(case, "Recently Closed")
    case.check("the Settings menu item is off while a sheet is open", settings_item(case) is False)
    press_key(case.browser, "comma", "cmd")
    time.sleep(1.5)
    case.look("sheet")
    case.check("Command-Comma does nothing while a sheet is open", not settings_window(case))
    case.browser.click_control("Done")
    wait_until(lambda: not case.browser.element("Recently Closed"), 5)
    case.check("the menu item is on again when the sheet closes", settings_item(case) is True)
    if not comma_opens_settings(case):
        return
    close_settings(case.browser)
    close_private_window(case, window)


def from_a_floating_video(case: Case) -> None:
    window = open_private_page(case, f"/windows.html?name={PAGE}")
    case.browser.click_page(PAGE, "clip")
    clicked = case.browser.click_page(PAGE, "video-pip")
    if not case.site.wait(PAGE, "enterpictureinpicture", since=clicked, timeout=8):
        raise BrowserError("The video did not float")
    floating = wait_until(case.browser.floating_windows, 5)
    if not floating:
        raise BrowserError("No floating window is on screen")
    case.desktop.click(*center(floating[0]["frame"]))
    time.sleep(0.5)
    press_key(case.browser, "comma", "cmd")
    opened = settings_open(case)
    case.look("settings")
    case.check("Command-Comma opens Settings from the floating video", opened)
    if opened:
        close_settings(case.browser)
    case.browser.give_keyboard_back()  # The first click on the page only takes the keyboard from the video.
    stopped = case.browser.click_page(PAGE, "video-pip")
    if not case.site.wait(PAGE, "leavepictureinpicture", since=stopped, timeout=5):
        raise BrowserError("The floating video did not close")
    case.check("the window has the keyboard after the floating video closed",
               bool(wait_until(lambda: case.browser.window_is_front(window), 3)))
    case.browser.give_keyboard_back()
    close_private_window(case, window)


def after_a_relaunch(case: Case) -> None:
    open_private_page(case)
    if not comma_opens_settings(case):
        return
    close_settings(case.browser)
    quit_app(case)
    case.browser.launch()
    time.sleep(2)
    case.look("relaunched")
    restored = tabs(case.browser)
    case.check("the private page is not among the restored tabs",
               not any(PAGE in label for label in restored), restored)
    open_settings(case)
    shown = panes_with_private_page(case)
    case.check("no pane of Settings shows the private page after a relaunch", not shown, shown)
    close_settings(case.browser)


def from_a_regular_window(case: Case) -> None:
    if not comma_opens_settings(case):
        return
    chosen = selected_profile(case)
    case.look("settings")
    case.check("from a regular window Settings opens on that window's profile", chosen == FIRST_PROFILE, chosen)
    close_settings(case.browser)


def run(browser: Browser, evidence: Evidence) -> None:
    cases = {
        "Settings from a private window": shows_nothing_private,
        "selected profile in Settings": keeps_the_profile,
        "Settings from the launcher of a private window": from_the_launcher,
        "Settings and a sheet of a private window": behind_a_sheet,
        "Settings from a floating video of a private window": from_a_floating_video,
        "Settings after a relaunch": after_a_relaunch,
        "Settings from a regular window": from_a_regular_window}
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in cases.items()})
