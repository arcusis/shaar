# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The first click in the setup window, also while another app is active (#4082), and its green panel (#4004).

In 0.3.4 a click a few points beside Skip Setup or a color does nothing, and the green panel ends below
the title bar. One click on a control in the inactive window, and dragging the window, work in 0.3.4 too:
the controls accept the click that activates the window by themselves, and only the empty parts do not.
The distances start at the drawn text or circle, which a picture of the screen shows. The frame of the
button is no measure: a fix can make the button larger than what is drawn.
"""

from __future__ import annotations

from pathlib import Path
import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.session import press
from steps import Case, another_app_active, run_cases, wait_for_control


SKIP, SECOND_STEP, SPACE_STEP = "Skip Setup", "Bring your bookmarks", "Make your first Space yours"
COLORS = ("lavender", "rose")  # The one that a new profile starts with, and another one.
DRAG = (90, 60)
SKIP_DISTANCES, COLOR_DISTANCES = (3, 5, 7), (1, 2, 3, 4)
SKIP_REACH, TEXT_HEIGHT = 50, 14  # How far from its middle the text is looked for.
COLOR_RADIUS, COLOR_REACH = 12, 19  # At 19 points from the middle of a circle there is only the page.
DIFFERENT, BRIGHTER = 40, 8  # Steps of a color, out of 255.
SPACE_NAME = "firstRun.spaceName"
# Points of the green panel, from the corner of the window. They lie right of the window buttons.
PANEL_COLUMNS, TITLE_BAR_ROWS, LOWER_ROWS = (90, 140, 190), (3, 10, 20, 30), (45, 60)


def open_setup(case: Case, appearance: str = "") -> None:
    """A fresh profile, so that setup opens."""
    if case.browser.running():
        case.browser.bring_to_front()
        if not case.browser.quit():
            case.browser.stop()
    case.browser.reset_profile()
    if appearance:
        subprocess.run(["defaults", "write", case.browser.info["CFBundleIdentifier"], "settingsAppearance",
                        appearance], check=True)
    case.browser.launch()
    wait_for_control(case, SKIP)
    time.sleep(1)


def go_to_space_step(case: Case) -> None:
    for title in (SECOND_STEP, "Make Shaar your default", SPACE_STEP):
        press(case.browser, "Continue", "AXButton")
        wait_for_control(case, title)
    time.sleep(1)


def setup_frame(case: Case) -> dict | None:
    return next((item["frame"] for item in case.browser.windows() if item["title"].startswith("Welcome to ")), None)


def closes(case: Case) -> bool:
    return bool(wait_until(lambda: not case.browser.element(SKIP), 4))


def skip_while_inactive(case: Case) -> None:
    open_setup(case)
    with another_app_active(case, "left-corner"):
        case.look("setup-inactive")
        case.browser.click_control(SKIP)
        closed = closes(case)
        case.look("clicked")
        case.check("one click on Skip Setup closes setup while another app is active", closed)


def continue_while_inactive(case: Case) -> None:
    open_setup(case)
    with another_app_active(case, "left-corner"):
        case.look("setup-inactive")
        case.browser.click_control("Continue")
        moved_on = wait_until(lambda: case.browser.element(SECOND_STEP), 4)
        case.look("clicked")
        case.check("one click on Continue shows the next step while another app is active", bool(moved_on))


def space_step_while_inactive(case: Case) -> None:
    """The two other kinds of control in setup: a color and a text field."""
    open_setup(case)
    go_to_space_step(case)
    colors = {name: wait_for_control(case, name)["frame"] for name in COLORS}
    with another_app_active(case, "left-corner"):
        case.desktop.click(*center(colors[COLORS[1]]))
        selected = ringed_colors(case, colors, "color-clicked")
        case.check("one click selects a color while another app is active", selected == [COLORS[1]], selected)
    field = wait_for_control(case, SPACE_NAME)["frame"]
    with another_app_active(case, "left-corner"):
        case.desktop.click(*center(field))
        case.desktop.key("a", "cmd")
        case.desktop.type("Harbour")
        time.sleep(0.5)
        name = wait_for_control(case, SPACE_NAME).get("value")
        case.look("name-typed")
        case.check("one click in the name field takes the typing while another app is active", name == "Harbour", name)


def is_green(color: list[int]) -> bool:
    """The dark green of the panel. The background of a window is grey, so its channels are equal."""
    red, green, _ = color
    return red < 90 and green > red + 12


def green_panel(case: Case) -> None:
    for appearance in ("light", "dark"):
        open_setup(case, appearance)
        frame, image = setup_frame(case), case.shoot(appearance)
        if not frame:
            raise BrowserError("The setup window was not found")

        def colors(rows: tuple[int, ...]) -> list[list[int]]:
            return case.desktop.pixels(image, [(frame["x"] + x, frame["y"] + y) for y in rows for x in PANEL_COLUMNS])

        lower, title_bar = colors(LOWER_ROWS), colors(TITLE_BAR_ROWS)
        case.check(f"control: the panel is green below the title bar ({appearance})", all(map(is_green, lower)), lower)
        case.check(f"the green panel reaches the top edge ({appearance})", all(map(is_green, title_bar)), title_bar)


def drawn_edges(case: Case, image: Path, middle: tuple[float, float], reach: int, height: int) -> tuple[int, int]:
    """Where the text or circle around this point starts and ends on the picture, from left to right."""
    x, y = middle
    columns = range(int(x) - reach, int(x) + reach + 1)
    rows = range(int(y) - height // 2, int(y) + height // 2 + 1)
    pixels = case.desktop.pixels(image, [(column, row) for column in columns for row in rows])
    page = pixels[0]
    drawn = [columns[number // len(rows)] for number, pixel in enumerate(pixels)
             if max(abs(one - other) for one, other in zip(pixel, page)) > DIFFERENT]
    if not drawn:
        raise BrowserError("Nothing is drawn at the button")
    return drawn[0], drawn[-1] + 1


def beside_skip(case: Case) -> None:
    for distance in SKIP_DISTANCES:
        open_setup(case)
        button = case.browser.element(SKIP)["frame"]
        middle = center(button)
        text = drawn_edges(case, case.shoot(f"before-{distance}"), middle, SKIP_REACH, TEXT_HEIGHT)
        place = text[0] - distance, middle[1]
        case.desktop.click(*place)
        closed = closes(case)
        case.look(f"clicked-{distance}")
        case.check(f"a click {distance} points beside Skip Setup closes setup", closed,
                   {"button": button, "drawn text": text, "click": place})


def is_ringed(case: Case, image: Path, color: dict) -> bool:
    """The selected color has a white ring inside the edge of its circle, brighter than the page around it."""
    x, y = center(color)
    ring, page = case.desktop.pixels(image, [(x, y - COLOR_RADIUS + 1), (x + COLOR_REACH, y)])
    return min(ring) > min(page) + BRIGHTER


def ringed_colors(case: Case, colors: dict[str, dict], name: str) -> list[str]:
    any_color = next(iter(colors.values()))
    case.desktop.move(center(any_color)[0], any_color["y"] - 60)
    time.sleep(0.5)
    image = case.shoot(name)
    return [title for title, frame in colors.items() if is_ringed(case, image, frame)]


def beside_color(case: Case) -> None:
    open_setup(case)
    go_to_space_step(case)
    colors, before = {name: wait_for_control(case, name)["frame"] for name in COLORS}, setup_frame(case)
    first, second = COLORS
    for distance in COLOR_DISTANCES:
        case.desktop.click(*center(colors[first]))
        selected = ringed_colors(case, colors, f"before-{distance}")
        case.check(f"control: a click on a color selects only that one ({distance})", selected == [first], selected)
        middle = center(colors[second])
        circle = drawn_edges(case, case.shoot(f"circle-{distance}"), middle, COLOR_REACH, 0)
        place = circle[0] - distance, middle[1]
        case.desktop.click(*place)
        selected = ringed_colors(case, colors, f"after-{distance}")
        case.check(f"a click {distance} points beside a color selects it", selected == [second],
                   {"selected": selected, "button": colors[second], "drawn circle": circle, "click": place})
    case.check("the clicks beside a color do not move the window", bool(before) and setup_frame(case) == before,
               {"before": before, "after": setup_frame(case)})


def drag_window(case: Case) -> None:
    """Holds the empty space between the two buttons at the bottom, and then the top edge."""
    open_setup(case)
    left, right = (case.browser.element(name)["frame"] for name in (SKIP, "Continue"))
    space = (left["x"] + left["width"] + right["x"]) / 2, center(right)[1]
    drag_from(case, space, "dragging an empty part moves the window")
    case.look("dragged")
    top = setup_frame(case)
    drag_from(case, (top["x"] + top["width"] * 0.7, top["y"] + 12), "dragging the top edge moves the window")
    case.look("dragged-at-the-top")


def drag_from(case: Case, start: tuple[float, float], name: str) -> None:
    before = setup_frame(case)
    case.desktop.drag(start, (start[0] + DRAG[0], start[1] + DRAG[1]))
    time.sleep(1)
    after = setup_frame(case)
    moved = bool(before and after) and abs(after["x"] - before["x"]) > 30 and abs(after["y"] - before["y"]) > 20
    case.check(name, moved, {"before": before, "after": after})


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "Skip Setup while another app is active": skip_while_inactive,
        "Continue while another app is active": continue_while_inactive,
        "color and name while another app is active": space_step_while_inactive,
        "green panel of setup": green_panel,
        "click beside Skip Setup": beside_skip,
        "click beside a color": beside_color,
        "dragging the setup window": drag_window})
    if browser.element(SKIP):
        browser.skip_first_run()
