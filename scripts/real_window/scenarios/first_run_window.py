# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The first-run window's green panel reaches the top edge, in both languages and appearances."""

from __future__ import annotations

import itertools
from pathlib import Path
import subprocess
import time

from browser import Browser
from evidence import Evidence


CASE = "first-run window"
OWN_LAUNCH = True
TURNS = 5
PANEL_WIDTH = 280
SKIP = {"en": "Skip Setup", "he": "דילוג על ההגדרה"}


def is_green(color: list[int]) -> bool:
    """The panel's dark green. A window background is grey, so its channels are equal."""
    red, green, _ = color
    return red < 90 and green > red + 12


def prepare(browser: Browser, language: str, appearance: str) -> None:
    browser.reset_profile()
    domain = browser.info["CFBundleIdentifier"]
    subprocess.run(["defaults", "write", domain, "BrowserLanguage.selection", language], check=True)
    subprocess.run(["defaults", "write", domain, "settingsAppearance", appearance], check=True)


def crop(image: Path, frame: dict) -> None:
    """Keeps the window only, at the screen's own pixels."""
    subprocess.run(["sips", "--cropToHeightWidth", str(int(frame["height"])), str(int(frame["width"])),
                    "--cropOffset", str(int(frame["y"])), str(int(frame["x"])), image,
                    "--out", image.with_name(f"{image.stem}-window.png")], check=True, capture_output=True)


def check_panel(browser: Browser, evidence: Evidence, name: str, language: str) -> None:
    image = evidence.path(CASE, f"{name}.png")
    browser.desktop.screenshot(image)
    frame = browser.window()["frame"]
    crop(image, frame)
    left = frame["x"] + (frame["width"] - PANEL_WIDTH if language == "he" else 0)
    # Between the window buttons and the panel's inner edge, from the top edge down past the title bar.
    columns = [left + offset for offset in (90, 140, 190)]
    points = [(x, frame["y"] + row) for row in (3, 10, 20, 30, 34, 60) for x in columns]
    colors = browser.desktop.pixels(image, points)
    evidence.check(CASE, f"the green panel reaches the top edge ({name})", all(map(is_green, colors)),
                   {"frame": frame, "colors": colors})


def run(browser: Browser, evidence: Evidence) -> None:
    for turn, language, appearance in itertools.product(range(1, TURNS + 1), SKIP, ("light", "dark")):
        name = f"{language}-{appearance}-{turn}"
        prepare(browser, language, appearance)
        browser.launch()
        check_panel(browser, evidence, name, language)
        browser.click_control(SKIP[language])
        time.sleep(2)
        closed = not browser.element(SKIP[language])
        evidence.check(CASE, f"setup closes on the first click ({name})", closed)
        browser.quit()
        if browser.running():
            browser.stop()
