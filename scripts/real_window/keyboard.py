# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Key presses by physical key, keyboard layouts and the pasteboard.

A key is named by what it types on a US keyboard. With another layout the same physical key is
pressed, as a person does who knows where Command-W is.
"""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
import time

from desktop import Desktop


CODES = {
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12,
    "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23,
    "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34,
    "p": 35, "return": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44,
    "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "escape": 53,
    "f12": 111, "left": 123, "right": 124, "down": 125, "up": 126,
}
US = "com.apple.keylayout.US"
HEBREW = "com.apple.keylayout.Hebrew"


def press(desktop: Desktop, keys: str) -> None:
    """A key press such as "cmd+shift+n". The modifiers go down first and come up last."""
    *modifiers, key = keys.split("+")
    desktop.call("chord", CODES[key], "+".join(modifiers))


def press_each(desktop: Desktop, keys: str) -> None:
    """Types a run of plain keys through the current layout."""
    for key in keys:
        press(desktop, "space" if key == " " else key)


@contextlib.contextmanager
def input_source(desktop: Desktop, *identifiers: str) -> Iterator[str]:
    """Switches to the last of these input sources and back to the US layout afterwards."""
    current = ""
    try:
        for identifier in identifiers:
            current = desktop.call("input-source", identifier)["current"]
        yield current
    finally:
        desktop.call("input-source", US)


def pasteboard(desktop: Desktop) -> dict:
    return desktop.call("pasteboard")


def write_pasteboard(desktop: Desktop, text: str, html: str | None = None) -> None:
    desktop.call("pasteboard", text, *([html] if html else []))
    time.sleep(0.1)
