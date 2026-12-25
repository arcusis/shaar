# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Typing right after Command-T or Command-F, before the field is on screen.

The field needs a moment to take the keyboard, longer with many tabs. In 0.3.4 the page gets the letters of that
moment, and the address loses its first ones. A page that reacts to single letters then does something nobody asked
for. The test pages report every key they get.
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser
from desktop import wait_until, walk
from evidence import Evidence
from page_engine import open_player, takes_player_sites, with_player_site
from scenarios.long_sidebar import name_of, start_with
from scenarios.own_fullscreen_window import SETTING
from scenarios.panel_typing import FIND, SEARCH, field_text
from steps import Case, run_cases, with_new_profile


ROUNDS = 5
SETTLE_SECONDS = 2  # For the animation of macOS after the page has said that it is in fullscreen.
WORD, ACCENT = "heron", "né"


def keys_of(case: Case, page: str, since: float) -> list[str]:
    return [item["data"]["key"] for item in case.site.events(page, "keydown", since=since)]


def keyboard_and_panel(case: Case) -> dict:
    nodes = list(walk(case.desktop.tree(case.browser.running())))
    return {"panel is open": any(node.get("identifier") == SEARCH for node in nodes),
            "keyboard": [{key: node.get(key) for key in ("role", "identifier", "label", "value")}
                         for node in nodes if node.get("focused")]}


def press_escape_after_failure(case: Case) -> None:
    """Closes a panel that stayed open. Records who had the keyboard and whether Escape arrived."""
    before = keyboard_and_panel(case)
    case.desktop.key("escape")
    wait_until(lambda: not keyboard_and_panel(case)["panel is open"], 3, 0.2)
    found = {"before": before, "after": keyboard_and_panel(case)}
    case.save("escape-after-failure.json", found)
    if before["panel is open"]:
        case.check("Escape closes the panel of an address that did not open", not found["after"]["panel is open"], found)


def open_at_once(case: Case, page: str, name: str) -> tuple[bool, list[str]]:
    """Types the address of a new page together with Command-T. Whether it opens, and the keys that `page` got."""
    return address_at_once(case, page, name, case.browser.click_page(page, "heading"))


def address_at_once(case: Case, page: str, name: str, clicked: float,
                    milliseconds: float = 10) -> tuple[bool, list[str]]:
    """Types an address that opens nothing if one character is missing. 127.0.1 would still be 127.0.0.1."""
    case.desktop.press_and_type("t", "cmd", f"{case.site.other_origin}/titled.html?name={name}\n", milliseconds)
    opened = bool(case.site.wait(name, "load", since=clicked, timeout=10))
    if not opened:
        case.look(f"{name}-did-not-open")
        press_escape_after_failure(case)
    return opened, keys_of(case, page, clicked)


def find_at_once(case: Case, page: str, word: str) -> tuple[str | None, list[str]]:
    """Types a word together with Command-F. What the find field shows, and the keys that `page` got."""
    clicked = case.browser.click_page(page, "heading")
    case.desktop.press_and_type("f", "cmd", word)
    wait_until(lambda: field_text(case, page, FIND) == word, 5, 0.2)
    text = field_text(case, page, FIND)
    case.look("find")
    case.desktop.key("escape")
    return text, keys_of(case, page, clicked)


def with_tabs(count: int) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        page = name_of(count)
        start_with(case, count, count)
        text, keys = find_at_once(case, page, WORD)
        case.check("a word typed with Command-F is in the find field", text == WORD, text)
        case.check("the page gets no letter of that word", not keys, keys)
        text, keys = find_at_once(case, page, ACCENT)
        case.check("a dead key typed with Command-F gives its letter in the find field", text == ACCENT, text)
        case.check("the page gets no dead key", not keys, keys)
        lost, seen = [], {}
        for number in range(ROUNDS):
            name = f"early-{number}"
            opened, keys = open_at_once(case, page, name)
            if keys:
                seen[page] = keys
            if opened:
                page = name
            else:
                lost.append(name)
        case.check("an address typed with Command-T opens every time", not lost, lost)
        case.check("the page gets no letter of an address", not seen, seen)
    return action


def in_fullscreen(case: Case) -> None:
    """The page leaves fullscreen because of Command-T, and its window can have the keyboard until then."""
    page, name = "fullscreen", "early-fullscreen"
    open_player(case, page, "player.html")
    clicked = case.browser.click_page(page, "toggle")
    entered = wait_until(lambda: (case.site.state(page) or {}).get("fullscreen"), 8)
    time.sleep(SETTLE_SECONDS)
    case.look("fullscreen")
    if not case.check("control: the page is in fullscreen", entered):
        return
    opened, keys = address_at_once(case, page, name, clicked)
    case.look("afterwards")
    case.check("an address typed with Command-T opens", opened)
    case.check("the page in fullscreen gets no letter of it", not keys, keys)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "typing at once with one tab": with_tabs(1),
        "typing at once with 1,000 tabs": with_tabs(1000),
        "typing at once in fullscreen": with_new_profile(in_fullscreen)})
    if takes_player_sites(browser, evidence):
        run_cases(browser, evidence, {
            "typing at once in fullscreen from WebKit": with_player_site(in_fullscreen)})
    if not browser.knows_setting(SETTING):
        return
    browser.hidden_settings = (SETTING,)
    run_cases(browser, evidence, {
        "typing at once in a fullscreen window of its own": with_new_profile(in_fullscreen)})
