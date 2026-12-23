# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The PDF viewer: drawing, scrolling, zoom, search and printing."""

from __future__ import annotations

from pathlib import Path
import time

from browser import Browser, BrowserError
from desktop import center, near_colour, remove, wait_until
from evidence import Evidence
from site_server import PAGES
from steps import (Case, app_nodes, clear_system_prompt, has_lines, print_panel, print_to_pdf, run_cases,
                   wait_for_control, wait_for_file)


DOCUMENT = "colours.pdf"
# Every sheet of the document has one colour, so a pixel tells which sheet is really drawn.
COLOURS = [(199, 41, 41), (41, 161, 61), (41, 79, 199), (230, 199, 41), (150, 61, 179)]
SHEETS = [[f"Sheet {number} of 5: {word}"]
          for number, word in enumerate(("lighthouse", "breakwater", "driftwood", "cormorant", "kestrel"), 1)]
FIND_ROUNDS = 5
LEAST_LINE = 5  # A line of text that is out of sight has a height of one point.


def open_document(case: Case) -> None:
    case.browser.enter_address(f"{case.site.origin}/{DOCUMENT}")
    wait_for_control(case, "Page number", 20)
    time.sleep(2)


def sheet_point(case: Case) -> tuple[float, float]:
    """The middle of the document area, right of the thumbnails and away from the text."""
    frame = case.browser.window()["frame"]
    return frame["x"] + frame["width"] - 130, center(frame)[1]


def drawn_sheet(case: Case, name: str, height: float | None = None) -> int | None:
    """The number of the sheet whose colour is on screen at this height, or else in the middle of the document area."""
    x, middle = sheet_point(case)
    colour = case.desktop.pixels(case.shoot(name), [(x, middle if height is None else height)])[0]
    return next((number for number, wanted in enumerate(COLOURS, 1) if near_colour(colour, wanted, 25)), None)


def shows_sheet(case: Case, name: str, number: int) -> bool:
    """Whether the text of this sheet is in sight, and the sheet has its colour right beside that text."""
    line = case.browser.element(SHEETS[number - 1][0])
    return bool(line and line["frame"]["height"] >= LEAST_LINE
                and drawn_sheet(case, name, center(line["frame"])[1]) == number)


def field(case: Case, name: str) -> str | None:
    node = case.browser.element(name)
    return node and node.get("value")


def find_text(case: Case) -> str:
    node = next((node for node in app_nodes(case) if node.get("role") == "AXTextField"
                 and node.get("label") == "Find in page"), None)
    if not node:
        raise BrowserError("The find bar did not open")
    return node.get("value", "")


def drawing(case: Case) -> None:
    open_document(case)
    case.look("opened")
    case.check("the first sheet is drawn", drawn_sheet(case, "first") == 1, field(case, "Page number"))
    case.desktop.scroll(*sheet_point(case), -700)
    time.sleep(1.5)
    case.check("the wheel brings the second sheet", drawn_sheet(case, "wheel") == 2 and
               field(case, "Page number") == "2", field(case, "Page number"))
    case.desktop.scroll(*sheet_point(case), -6000)
    time.sleep(1.5)
    case.check("the wheel reaches the last sheet", drawn_sheet(case, "last") == 5, field(case, "Page number"))
    case.desktop.scroll(*sheet_point(case), 9000)
    time.sleep(1.5)
    case.check("the wheel goes back to the first sheet", drawn_sheet(case, "back") == 1, field(case, "Page number"))


def zoom(case: Case) -> None:
    open_document(case)
    case.desktop.click(*sheet_point(case))

    def level() -> int:
        return int((field(case, "Zoom level") or "0%").rstrip("%"))

    def after(action) -> tuple[int, int]:
        before = level()
        action()
        time.sleep(1.5)
        case.shoot("zoom")
        return before, level()

    for name, action, right in (
        ("Command-Plus zooms in", lambda: case.desktop.key("=", "cmd"), lambda old, new: new > old),
        ("Command-Minus zooms out", lambda: case.desktop.key("-", "cmd"), lambda old, new: 0 < new < old),
        ("the viewer's Zoom in button zooms in", lambda: case.browser.click_control("Zoom in"),
         lambda old, new: new > old),
        ("the viewer's Zoom out button zooms out", lambda: case.browser.click_control("Zoom out"),
         lambda old, new: 0 < new < old),
        ("Command-0 gives the actual size", lambda: case.desktop.key("0", "cmd"),
         lambda old, new: old != 100 and new == 100),
    ):
        old, new = after(action)
        case.check(name, right(old, new), [old, new])
    case.check("the sheet is still drawn after zooming", drawn_sheet(case, "drawn") == 1)


def search(case: Case) -> None:
    open_document(case)
    case.desktop.click(*sheet_point(case))
    case.desktop.key("f", "cmd")
    time.sleep(1.5)
    case.look("find-bar")
    typed = find_text(case)
    if not typed:  # Whether the field has the keyboard is the next case's question.
        field_node = next(node for node in app_nodes(case) if node.get("label") == "Find in page")
        case.desktop.click(*center(field_node["frame"]))
    case.desktop.type("cormorant")
    time.sleep(2.5)
    case.look("found")
    case.check("the word is found once", bool(case.browser.element("1 of 1")), find_text(case))
    case.check("the sheet with the word comes on screen", field(case, "Page number") == "4" and
               shows_sheet(case, "found-sheet", 4), field(case, "Page number"))
    case.desktop.key("a", "cmd")
    case.desktop.type("zebra")
    time.sleep(2.5)
    case.look("not-found")
    current = find_text(case)
    zero_matches = bool(case.browser.element("No matches") or case.browser.element("0 of 0"))
    case.check("control: a missing word is not found",
               current == "zebra" and zero_matches and not case.browser.element("1 of 1"),
               {"field": current, "zero matches shown": zero_matches})
    case.desktop.key("escape")


def find_focus(case: Case, label: str, show, place) -> None:
    """Opens the find bar several times from a clicked page and types at once, as a person does."""
    show()
    got = []
    for _ in range(FIND_ROUNDS):
        case.desktop.click(*place())
        time.sleep(0.5)
        case.desktop.key("f", "cmd")
        time.sleep(1.5)
        case.desktop.type("sheet")
        time.sleep(1)
        case.shoot(label)
        got.append(find_text(case))
        case.browser.click_control("Done")
        time.sleep(1)
    case.check(f"typing goes into the find bar {FIND_ROUNDS} times of {FIND_ROUNDS} ({label})",
               got == ["sheet"] * FIND_ROUNDS, got)


def find_takes_keyboard(case: Case) -> None:
    def beside() -> tuple[float, float]:
        frame = case.browser.window()["frame"]
        return frame["x"] + frame["width"] - 60, center(frame)[1]

    find_focus(case, "web page", lambda: case.browser.open("/print.html?name=words", "words"), beside)
    find_focus(case, "PDF", lambda: open_document(case), lambda: sheet_point(case))


def printing(case: Case) -> None:
    open_document(case)
    case.desktop.key("p", "cmd")
    print_panel(case)
    pages = print_to_pdf(case, Path.home() / "Shaar printed pages/viewer.pdf")
    printed = case.check("Command-P prints every sheet with its text", has_lines(pages, SHEETS), pages)
    if printed:
        case.check("control: a missing sheet is noticed", not has_lines(pages[:-1], SHEETS))
    else:
        case.not_tested("control: a missing sheet is noticed", "all sheets did not print")
    button = next(node for node in app_nodes(case) if node.get("role") == "AXButton" and node.get("title") == "Print")
    case.desktop.click(*center(button["frame"]))
    time.sleep(6)
    clear_system_prompt(case)
    case.look("viewer-button")
    opened = wait_until(lambda: any(item["title"] == "Print" for item in case.browser.windows()), 10)
    case.check("the viewer's Print button opens the print panel", bool(opened))
    if opened:
        print_panel(case)
        button_pages = print_to_pdf(case, Path.home() / "Shaar printed pages/viewer-button.pdf")
        case.check("the viewer's Print button prints every sheet with its text",
                   has_lines(button_pages, SHEETS), button_pages)
    clear_system_prompt(case)
    case.check("no question from macOS names Chromium", not any("Chromium" in text for text in case.prompts),
               case.prompts)
    case.check("no question from macOS names Shaar Helper", not any("Shaar Helper" in text for text in case.prompts),
               case.prompts)


def download(case: Case) -> None:
    target = Path.home() / "Downloads" / DOCUMENT
    remove(target)
    open_document(case)
    case.browser.click_control("Download")
    time.sleep(2)
    case.look("save-panel")
    case.desktop.key("return")
    saved = wait_for_file(target, 10)
    case.look("download")
    case.check("the viewer's Download button saves the same bytes", saved == (PAGES / DOCUMENT).read_bytes(),
               len(saved))


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "PDF drawing and scrolling": drawing, "PDF zoom": zoom, "PDF search": search,
        "find bar keyboard": find_takes_keyboard, "PDF printing": printing, "PDF download": download})
