# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The setup window: its first click, also while another app is active (#4082), dragging it, and closing it.

One click on a control in the inactive window has to press the control, and not only bring the window forward. The
window moves at its top part, and everywhere else a click belongs to the controls. However a person leaves setup, it
does not come again.
"""

from __future__ import annotations

import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from saved_data import read_json
from scenarios.session import press
from steps import Case, another_app_active, run_cases, wait_for_control
from tabs import quit_app


SKIP = "Skip Setup"
# The main button of the first step, and the title of the second one.
FIRST_STEPS, OLD_FIRST_STEPS = ("Get Started", "Import from another browser"), ("Continue", "Bring your bookmarks")
PROFILE_STEP, PROFILE_NAME = "Make it yours", "firstRun.profileName"
COLOR, TINT, NAME = "Rose color", "rose", "Harbour"
OTHER_SETUP = "the last release has another setup"
DRAG = (90, 60)
TITLE_BAR, BELOW_TITLE_BAR = 12, 42  # Points from the top edge of the window.


def open_setup(case: Case) -> None:
    """A fresh profile, so that setup opens."""
    if case.browser.running():
        case.browser.bring_to_front()
        if not case.browser.quit():
            case.browser.stop()
    case.browser.reset_profile()
    case.browser.launch()
    wait_for_control(case, SKIP)
    time.sleep(1)


def go_to_profile_step(case: Case) -> None:
    for button, title in (FIRST_STEPS, ("Not Now", PROFILE_STEP)):
        press(case.browser, button, "AXButton")
        wait_for_control(case, title)
    time.sleep(1)


def setup_frame(case: Case) -> dict | None:
    return next((item["frame"] for item in case.browser.windows() if item["title"].startswith("Welcome to ")), None)


def closes(case: Case) -> bool:
    return bool(wait_until(lambda: not case.browser.element(SKIP), 4))


def skip_while_inactive(case: Case) -> None:
    open_setup(case)
    # On a 1024-point screen the left corner covers Skip Setup in the new footer.
    with another_app_active(case, "corner"):
        case.look("setup-inactive")
        case.browser.click_control(SKIP)
        closed = closes(case)
        case.look("clicked")
        case.check("one click on Skip Setup closes setup while another app is active", closed)


def go_on_while_inactive(case: Case) -> None:
    button, second_step = OLD_FIRST_STEPS if case.browser.has_old_setup else FIRST_STEPS
    open_setup(case)
    with another_app_active(case, "left-corner"):
        case.look("setup-inactive")
        case.browser.click_control(button)
        moved_on = wait_until(lambda: case.browser.element(second_step), 4)
        case.look("clicked")
        case.check("one click on the main button shows the next step while another app is active", bool(moved_on))


def saved_catalog(case: Case) -> dict:
    """The profiles and Spaces, as Shaar has saved them."""
    return read_json(case.browser.data_directories()[0] / "workspace.json").get("catalog", {})


def saved_profile(case: Case) -> dict:
    """The first profile."""
    return next(iter(saved_catalog(case).get("profiles", [])), {})


def profile_step_while_inactive(case: Case) -> None:
    """The two other kinds of control in setup: a color and a text field."""
    color_works = "one click selects a color while another app is active"
    field_works = "one click in the name field takes the typing while another app is active"
    if case.browser.has_old_setup:
        for name in (color_works, field_works):
            case.not_tested(name, OTHER_SETUP)
        return
    open_setup(case)
    go_to_profile_step(case)
    color = wait_for_control(case, COLOR)["frame"]
    with another_app_active(case, "left-corner"):
        case.desktop.click(*center(color))
        time.sleep(0.5)
        case.look("color-clicked")
    field = wait_for_control(case, PROFILE_NAME)["frame"]
    with another_app_active(case, "left-corner"):
        case.desktop.click(*center(field))
        case.desktop.key("a", "cmd")
        case.desktop.type(NAME)
        time.sleep(0.5)
        typed = wait_for_control(case, PROFILE_NAME).get("value")
        case.look("name-typed")
        case.check(field_works, typed == NAME, typed)
    case.browser.skip_first_run()
    wait_until(lambda: saved_profile(case).get("name") == NAME, 10, 0.5)
    profile = saved_profile(case)
    case.check(color_works, profile.get("tint") == TINT, profile)


def drag_window(case: Case) -> None:
    open_setup(case)
    for distance, name in ((TITLE_BAR, "dragging the top edge moves the window"),
                           (BELOW_TITLE_BAR, "dragging below the title bar moves the window")):
        frame = setup_frame(case)
        if not frame:
            raise BrowserError("The setup window was not found")
        drag_from(case, (frame["x"] + frame["width"] * 0.7, frame["y"] + distance), name)
        case.look(f"dragged-{distance}")


def drag_from(case: Case, start: tuple[float, float], name: str) -> None:
    before = setup_frame(case)
    case.desktop.drag(start, (start[0] + DRAG[0], start[1] + DRAG[1]))
    time.sleep(1)
    after = setup_frame(case)
    moved = bool(before and after) and abs(after["x"] - before["x"]) > 30 and abs(after["y"] - before["y"]) > 20
    case.check(name, moved, {"before": before, "after": after})


def close_with_the_keyboard(case: Case) -> None:
    ends, stays_away = "Command-W ends setup", "setup does not come again after Command-W"
    one_space = "a new user has one Space"
    if case.browser.has_old_setup:
        for name in (ends, one_space, stays_away):
            case.not_tested(name, OTHER_SETUP)
        return
    open_setup(case)
    case.desktop.key("w", "cmd")
    case.check(ends, closes(case))
    case.look("closed")
    quit_app(case)
    spaces = [space["name"] for space in saved_catalog(case).get("spaces", [])]
    case.check(one_space, spaces == ["Personal"], spaces)
    case.browser.launch()
    case.look("second-start")
    case.check(stays_away, not case.browser.element(SKIP))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "Skip Setup while another app is active": skip_while_inactive,
        "the first step while another app is active": go_on_while_inactive,
        "color and name while another app is active": profile_step_while_inactive,
        "dragging the setup window": drag_window,
        "closing the setup window": close_with_the_keyboard})
    if browser.element(SKIP):
        browser.skip_first_run()
