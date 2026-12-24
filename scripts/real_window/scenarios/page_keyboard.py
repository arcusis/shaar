# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Shortcuts and menu commands while a web page has the keyboard (#4033, #4034, #3994).

In 0.3.4 Shift-Command-Delete does nothing there, and Paste and Match Style in the Edit menu is off. The first
works from the address panel, and Paste works in the page: they are the controls. The shortcut of Paste and
Match Style and Command-F worked in 0.3.4. A build between the releases lost Command-F. pdf_viewer opens the
find bar from a page and from a PDF; here the bar is already open and the page has the keyboard again.
"""

from __future__ import annotations

from collections.abc import Callable
import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.panel_typing import FIND, FIRST, field_text, open_field, open_page
from scenarios.session import choose_menu, close_settings
from scenarios.spaces_overview import FOOTER
from steps import Case, run_cases, wait_for_control, with_new_profile


PRIVACY = "settings.section.privacy"
QUESTIONS = ("Clear all history for this profile?", "How much history of this profile do you want to clear?")
WORD = "heron"
CLOSE_LIBRARY = "Close Library"
ROUNDS = 5
COPY_BOLD = """
ObjC.import('AppKit');
function run(argv) {
  const board = $.NSPasteboard.generalPasteboard;
  board.clearContents;
  board.setStringForType($(argv[0]), $.NSPasteboardTypeString);
  board.setStringForType($('<b>' + argv[0] + '</b>'), $.NSPasteboardTypeHTML);
}
"""


def cancel_question(case: Case) -> None:
    """The shortcut also asks whether to clear the history. Settings cannot close while the question is open."""
    def asks() -> bool:
        return any(case.browser.element(question) for question in QUESTIONS)

    if wait_until(asks, 5):
        case.browser.click_control("Cancel")
        if not wait_until(lambda: not asks(), 5):
            raise BrowserError("Cancel did not close the question about the history")


def opens_privacy(case: Case) -> bool:
    """Presses Shift-Command-Delete. Whether Settings opens at Privacy & Security. Closes it again."""
    case.desktop.key("backspace", "cmd+shift")
    opened = bool(wait_until(lambda: (case.browser.element(PRIVACY) or {}).get("selected"), 5))
    case.look("shift-command-delete")
    if case.browser.element(PRIVACY):
        cancel_question(case)
        close_settings(case.browser)
    return opened


def clear_history(case: Case) -> None:
    open_page(case, FIRST)
    clicked = case.browser.click_page(FIRST, "field")
    opened = opens_privacy(case)
    keys = [item["data"]["key"] for item in case.site.events(FIRST, "keydown", since=clicked)]
    case.check("Shift-Command-Delete in a page opens Privacy & Security", opened, {"keys the page got": keys})
    case.desktop.key("l", "cmd")
    wait_for_control(case, "command-search")
    case.check("control: Shift-Command-Delete in the address panel opens Privacy & Security", opens_privacy(case))
    if case.browser.element("command-search"):
        case.browser.close_address_field()


def pasted(case: Case, page: str, paste: Callable[[], object]) -> dict | None:
    """What an empty rich field of a new page holds after pasting a bold word."""
    case.browser.open(f"/rich.html?name={page}", page)
    subprocess.run(["osascript", "-l", "JavaScript", "-e", COPY_BOLD, WORD], check=True)
    clicked = case.browser.click_page(page, "area")
    paste()
    case.site.wait(page, "rich", since=clicked, timeout=3)
    time.sleep(0.3)
    case.look(page)
    return next((item["data"] for item in reversed(case.site.events(page, "rich", since=clicked))), None)


def match_style_from_menu(case: Case) -> None:
    choose_menu(case.browser, "Edit", "Paste and Match Style")
    case.desktop.key("escape")  # An item that is off leaves the menu open.


def paste(case: Case) -> None:
    plain, bold = ({"text": WORD, "bold": value} for value in (False, True))
    got = pasted(case, "paste", lambda: case.desktop.key("v", "cmd"))
    case.check("control: Command-V pastes the bold word", got == bold, got)
    got = pasted(case, "match-style-keys", lambda: case.desktop.key("v", "cmd+alt+shift"))
    case.check("Option-Shift-Command-V pastes the word without its style", got == plain, got)
    got = pasted(case, "match-style-menu", lambda: match_style_from_menu(case))
    case.check("Paste and Match Style in the Edit menu pastes the word without its style", got == plain, got)


def find_again(case: Case) -> None:
    open_page(case, FIRST)
    open_field(case, FIRST, "f", FIND)
    case.desktop.type("gull")
    if not wait_until(lambda: field_text(case, FIRST, FIND) == "gull", 3, 0.2):
        raise BrowserError("The find field did not take the first word")
    clicked = case.browser.click_page(FIRST, "field")
    time.sleep(0.5)
    case.desktop.key("f", "cmd")
    time.sleep(1)
    case.desktop.type(WORD)
    time.sleep(1)
    text = field_text(case, FIRST, FIND) or ""
    typed = [item["data"]["value"] for item in case.site.events(FIRST, "typed", since=clicked)]
    case.look("typed-again")
    case.check("Command-F takes the keyboard back from the page while the find bar is open",
               text.endswith(WORD) and not typed, {"find field": text, "page field": typed[-1:]})
    case.browser.click_control("Done")


def open_side_panel(case: Case) -> None:
    footer = next(node for node in case.browser.elements(FOOTER) if node.get("label") == "Downloads")
    case.desktop.click(*center(footer["frame"]))


def typing_after_panels(case: Case) -> None:
    """The field of the page has the cursor. Each panel takes the keyboard and closes, and the next letter is typed
    without a click. The engine has to know that its page has the keyboard, not only the window.
    """
    open_page(case, FIRST)
    clicked = case.browser.click_page(FIRST, "field")
    typed, blurs = "", []

    def arrives(letter: str) -> bool:
        nonlocal typed
        typed += letter
        case.desktop.type(letter)
        found = wait_until(lambda: next((item for item in case.site.events(FIRST, "typed", since=clicked)
                                         if item["data"]["value"] == typed), None), 3)
        if found:
            blurs.append(found["state"]["counted"].get("blur", 0))
        return bool(found)

    case.check("control: a letter arrives in the field before any panel", arrives("a"))
    keys = case.desktop.key
    panels = {
        "command panel": (lambda: keys("l", "cmd"), "command-search", lambda: keys("escape")),
        "find field": (lambda: keys("f", "cmd"), FIND, lambda: keys("escape")),
        "side panel": (lambda: open_side_panel(case), CLOSE_LIBRARY, lambda: case.browser.click_control(CLOSE_LIBRARY))}
    for name, (opens, control, closes) in panels.items():
        lost = []
        for number in range(1, ROUNDS + 1):
            opens()
            wait_for_control(case, control)
            closes()
            if not wait_until(lambda: not case.browser.element(control), 5):
                raise BrowserError(f"The {name} did not close")
            if not arrives("bcdef"[number - 1]):
                lost.append(number)
                break
        case.look(name.replace(" ", "-"))
        case.check(f"letters go to the field of the page after the {name} closed, {ROUNDS} times", not lost,
                   {"lost in round": lost, "expected": typed, "times the page lost the keyboard": blurs})
        if lost:
            return


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "Clear History from a page": with_new_profile(clear_history),
        "Paste and Match Style in a page": with_new_profile(paste),
        "find bar that is already open": with_new_profile(find_again),
        "typing after a panel closed": with_new_profile(typing_after_panels)})
