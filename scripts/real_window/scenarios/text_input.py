# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Hebrew, accents made with dead keys, and Japanese, typed key by key into a page, the address field
and the find bar; and copy and paste between the page and the address field."""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser, BrowserError
from desktop import DesktopError, wait_until
from evidence import Evidence
from keyboard import HEBREW, US, input_source, pasteboard, press, press_each, write_pasteboard
from scenarios.shortcuts import Bench, HOME, PAGE


JAPANESE = ("com.apple.inputmethod.Kotoeri.RomajiTyping", "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese")
HEBREW_KEYS, HEBREW_TEXT = "akuo", "שלום"
ACCENTS = (("alt+e", "e"), ("alt+u", "u"), ("alt+n", "n"), ("alt+`", "a"))
ACCENTED = "éüñà"
MIXED = "Shalom שלום é 日本 100%"


class TextCase(Bench):
    def __init__(self, browser: Browser, evidence: Evidence):
        super().__init__(browser, evidence, "text input", PAGE)

    def check(self, name: str, passed: bool, detail: object = "") -> bool:
        return self.evidence.check(self.case, name, passed, detail)

    def build_small(self) -> None:
        """Only the page with the fields; the first run of the scenario made the profile."""
        self.open_tab(HOME)

    def rest_text(self) -> None:
        """Closes what a stopped case left open."""
        for _ in range(3):
            view = self.view()
            if view.shows("Find in page"):
                self.browser.click_control("Done")
            elif view.address_field() is not None:
                self.press("escape")
            else:
                return
            time.sleep(0.5)

    def empty(self, place: str) -> None:
        """An empty field with the keyboard."""
        if place == "address field":
            self.open_address()
        elif place == "find bar":
            self.press("cmd+f")
            if not wait_until(lambda: self.view().shows("Find in page"), 5):
                raise BrowserError("The find bar did not open")
            time.sleep(0.4)
            # Whether Command-F moves the keyboard here is checked on its own in find_bar_focus.
            self.browser.click_control("Find in page")
        else:
            self.click_page(place)
        self.press("cmd+a")
        self.press("delete")
        time.sleep(0.2)
        if self.text(place):
            raise BrowserError(f"The {place} is not empty: {self.text(place)!r}")

    def text(self, place: str) -> str:
        view = self.view()
        if place == "address field":
            return view.address_field() or ""
        if place == "find bar":
            return (view.node("Find in page") or {}).get("value", "")
        value = view.pages[HOME][place]
        return "" if value in ("<br>", "\n") else value

    def leave(self, place: str) -> None:
        if place in ("address field", "find bar"):
            self.rest_text()

    def compositions(self, started: float) -> list[str]:
        return [item["data"]["data"] for item in self.site.events(HOME, "compositionend", started)]


PLACES = ("field", "area", "rich", "address field", "find bar")


def hebrew(case: TextCase, place: str) -> None:
    press_each(case.desktop, HEBREW_KEYS)


def accents(case: TextCase, place: str) -> None:
    for dead, letter in ACCENTS:
        case.press(dead)
        case.press(letter)


def hiragana(case: TextCase, place: str) -> None:
    press_each(case.desktop, "aiueo")
    time.sleep(0.5)
    case.shoot(f"Japanese being typed, {place}")
    case.press("return")


def kanji(case: TextCase, place: str) -> None:
    press_each(case.desktop, "nihon")
    time.sleep(0.4)
    case.press("space")
    time.sleep(0.6)
    case.shoot(f"Japanese being converted, {place}")
    case.press("return")  # Takes the word from the list.
    time.sleep(0.4)
    case.press("return")  # Ends the composition.


def typed(case: TextCase, language: str, action: Callable[[TextCase, str], None], expected: str) -> None:
    for place in PLACES:
        name = f"{language}, {place}"
        try:
            case.rest_text()
            case.empty(place)
            started = time.time()
            action(case, place)
            wait_until(lambda: case.text(place) == expected, 3)
            time.sleep(0.5)
            case.shoot(name)
            case.check(name, case.text(place) == expected, {"typed": case.text(place), "expected": expected,
                                                          "compositions": case.compositions(started)})
            if place == "address field":
                case.check(f"{name}: the field stays open", case.view().address_field() is not None)
            case.leave(place)
        except (BrowserError, DesktopError) as error:
            case.shoot(f"{name} stopped")
            case.check(name, False, f"not reached: {error}")


def find_bar_focus(case: TextCase) -> None:
    """Command-F while a field of the page has the keyboard, as after typing in a form."""
    case.rest_text()
    case.empty("field")
    case.press("cmd+f")
    wait_until(lambda: case.view().shows("Find in page"), 5)
    time.sleep(1)
    case.desktop.type("needle")
    time.sleep(0.7)
    case.shoot("typing after Command-F")
    typed_texts = {"find bar": case.text("find bar"), "page": case.text("field")}
    case.check("after Command-F the typed text goes to the find bar", typed_texts == {"find bar": "needle", "page": ""},
               typed_texts)
    case.rest_text()


def copy_and_paste(case: TextCase) -> None:
    case.empty("field")
    case.desktop.type(MIXED)
    case.press("cmd+a")
    case.press("cmd+c")
    time.sleep(0.4)
    case.check("copy in the page", pasteboard(case.desktop)["text"] == MIXED, pasteboard(case.desktop)["text"])
    case.empty("address field")
    case.press("cmd+v")
    time.sleep(0.5)
    case.shoot("pasted into the address field")
    case.check("paste from the page into the address field", case.text("address field") == MIXED,
               case.text("address field"))
    case.press("cmd+a")
    case.press("cmd+x")
    time.sleep(0.4)
    case.check("cut in the address field", case.text("address field") == "" and
               pasteboard(case.desktop)["text"] == MIXED, case.text("address field"))
    case.leave("address field")

    case.open_address()
    address = case.text("address field")
    case.press("cmd+c")
    time.sleep(0.4)
    case.shoot("address copied")
    case.check("the open address field has its text selected, so it can be copied at once",
               pasteboard(case.desktop)["text"] == address, pasteboard(case.desktop)["text"][:80])
    case.desktop.type("x")
    time.sleep(0.4)
    case.check("typing replaces the old address", case.text("address field") == "x", case.text("address field"))
    case.leave("address field")
    case.open_address()
    case.press("cmd+a")
    case.press("cmd+c")
    time.sleep(0.4)
    case.leave("address field")
    case.empty("area")
    case.press("cmd+v")
    time.sleep(0.5)
    case.shoot("pasted into the page")
    case.check("paste from the address field into the page", case.text("area") == address, case.text("area"))

    styled = "<b>bold</b>"
    case.empty("rich")
    write_pasteboard(case.desktop, "bold", styled)
    case.press("cmd+v")
    time.sleep(0.5)
    rich = case.text("rich")
    case.check("paste keeps the style in a rich field", "bold" in rich and "<" in rich, rich)
    case.empty("rich")
    case.press("cmd+alt+shift+v")
    time.sleep(0.5)
    case.check("Paste and Match Style drops the style", case.text("rich") == "bold", case.text("rich"))
    case.empty("address field")
    case.press("cmd+v")
    time.sleep(0.5)
    case.check("the address field takes styled text as plain text", case.text("address field") == "bold",
               case.text("address field"))
    case.leave("address field")


def run(browser: Browser, evidence: Evidence) -> None:
    case = TextCase(browser, evidence)
    case.build_small()
    with input_source(browser.desktop, HEBREW) as current:
        case.check("the Hebrew layout is selected", current == HEBREW, current)
        typed(case, "Hebrew", hebrew, HEBREW_TEXT)
    case.check("the US layout is selected", browser.desktop.call("input-source")["current"] == US)
    typed(case, "dead keys", accents, ACCENTED)
    # The same keys under another layout give other text, so the checks above see the layout.
    typed(case, "control: Hebrew keys with a US layout", hebrew, HEBREW_KEYS)
    try:
        with input_source(browser.desktop, *JAPANESE) as current:
            if current == JAPANESE[-1]:
                typed(case, "Japanese hiragana", hiragana, "あいうえお")
                typed(case, "Japanese kanji", kanji, "日本")
            else:
                evidence.not_tested(case.case, "Japanese", f"macOS selected {current} instead")
    except DesktopError as error:
        evidence.not_tested(case.case, "Japanese", error)
    try:
        find_bar_focus(case)
        copy_and_paste(case)
    except (BrowserError, DesktopError) as error:
        case.shoot("copy and paste stopped")
        case.check("copy and paste runs to its end", False, str(error))
