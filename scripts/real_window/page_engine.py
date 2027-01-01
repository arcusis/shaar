# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Steps that need to know which engine shows a page.

127.0.0.1 and localhost are the same test server, but two sites for the browser. A new profile gets
the first one as a site for the macOS web engine, picked by hand in Settings as a person does it. The
second one stays in Chromium. The app needs no list entry and no test hook for this.
"""

from __future__ import annotations

from collections.abc import Callable
import re
import time
from urllib.parse import urlencode

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.session import (close_settings, find, open_settings, press_in_settings, press_key, reveal,
                               switch_state)
from steps import Case, run_cases, with_new_profile
import webkit_control


CHROMIUM, WEBKIT = "chromium", "webkit"
SITE = "127.0.0.1"
NEW_SITE, SECURE_ONLY = "settings.protectedVideo.newSite", "settings.httpsOnlyMode"
USE_CHROMIUM = "Use Chromium for This Site"  # Only the notice of a page in the macOS web engine has it.
OFFER = "Open in macOS Web Engine"  # Only the notice of a listed or chosen site that stayed in Chromium has it.
SETTLE_SECONDS = 2.5  # A page that has to move leaves Chromium within a second and then loads again.
COLOURS = ("f2c14e", "7fd1ae", "f78fb3", "8ecae6", "c3a6ff", "ffb38a", "b5e48c", "d98cd9", "4fb0c0", "c9a05c", "9fb0f0",
           "e07a7a")
COLOUR_TOLERANCE = 6
GRID = (48, 36)  # Points across and down the window.
LEAST_SHARE = 0.1  # Of these points. One page of three in Split View still covers more.
SENTENCE = "The heron waits at the lock gate"  # On engine.html.
LEAST_CONTRAST = 200  # Of 765, between the letters of a text and what is behind them.
SAME_PLACE = 0.75  # The notice above the pages moves their text a little.
Points = set[tuple[float, float]]
given_colours: dict[str, str] = {}


def colour_of(page: str) -> str:
    """Pages that are opened after each other get different colours."""
    return given_colours.setdefault(page, COLOURS[len(given_colours) % len(COLOURS)])


def page_url(origin: str, page: str, file: str = "engine.html", **query: str) -> str:
    return f"{origin}/{file}?" + urlencode({"name": page, "colour": colour_of(page), **query})


def open_url(case: Case, url: str, page: str, shortcut: str = "t") -> dict:
    """Opens an address and waits until its page reports."""
    started = time.monotonic()
    case.browser.enter_address(url, shortcut)
    return case.browser.loaded_state(page, started)


def open_player(case: Case, page: str, file: str = "engine.html", shortcut: str = "t") -> dict:
    """Opens a page of the site that belongs in the macOS web engine."""
    return open_url(case, page_url(case.site.origin, page, file), page, shortcut)


def open_ordinary(case: Case, page: str, file: str = "engine.html", shortcut: str = "t", **query: str) -> dict:
    """Opens a page of the site that stays in Chromium."""
    return open_url(case, page_url(case.site.other_origin, page, file, **query), page, shortcut)


def shown_engine(case: Case, page: str) -> str | None:
    """The engine that the page on screen reports now, or None when the page is hidden or gone."""
    asked = time.monotonic()
    case.site.wait(page, "state", since=asked, timeout=3)
    time.sleep(0.4)  # Two tabs can show the same page. Each one reports four times a second.
    states = [item["state"] for item in case.site.events(page, "state", since=asked)]
    engines = {state["engine"] for state in states if not state["hidden"]}
    return engines.pop() if len(engines) == 1 else None


def visible_part(page: dict, window: dict, edge: float = 10) -> dict:
    """The frame of a page has the length of the whole document."""
    left, top = max(page["x"], window["x"]) + edge, max(page["y"], window["y"]) + edge
    right = min(page["x"] + page["width"], window["x"] + window["width"]) - edge
    bottom = min(page["y"] + page["height"], window["y"] + window["height"]) - edge
    return {"x": left, "y": top, "width": right - left, "height": bottom - top}


def visible_sample(frame: dict, screen: dict) -> dict | None:
    sample = visible_part(frame, screen, edge=0)
    if sample["width"] > 0 and sample["height"] > 0:
        return sample
    return None


def grid(frame: dict, columns: int, rows: int) -> list[tuple[float, float]]:
    return [(frame["x"] + (column + 0.5) * frame["width"] / columns, frame["y"] + (row + 0.5) * frame["height"] / rows)
            for row in range(rows) for column in range(columns)]


def has_colour(pixel: list[int], state: dict | None) -> bool:
    colour = [int(value) for value in re.findall(r"\d+", (state or {}).get("background") or "")[:3]]
    return len(colour) == 3 and all(abs(got - want) <= COLOUR_TOLERANCE for got, want in zip(pixel, colour))


def pictured(case: Case, name: str, *pages: str) -> dict[str, Points]:
    """Where a picture of the screen shows each page: the points in the window that have its colour.

    A page can report that it is visible, and be in the element tree, while its place in the window is empty.
    """
    window = case.browser.window()
    if not window:
        raise BrowserError("The app has no window")
    return coloured(case, name, window["frame"], *pages)


def coloured(case: Case, name: str, frame: dict, *pages: str) -> dict[str, Points]:
    states = {page: case.site.state(page) for page in pages}
    points = grid(frame, *GRID)
    pixels = case.desktop.pixels(case.shoot(name), points)
    return {page: {point for point, pixel in zip(points, pixels) if has_colour(pixel, state)}
            for page, state in states.items()}


def share(points: Points) -> float:
    return round(len(points) / (GRID[0] * GRID[1]), 2)


def has_text(pixels: list[list[int]]) -> bool:
    """Whether these points of a picture show letters. Some are then much darker than others."""
    brightness = [sum(pixel) for pixel in pixels]
    return max(brightness) - min(brightness) > LEAST_CONTRAST


def shows_sentence(case: Case, name: str, pid: int) -> bool:
    """Whether the picture has the letters of engine.html. Its background can be there without them."""
    def sentence():
        return case.desktop.find(pid, role="AXStaticText", value=SENTENCE)

    wait_until(sentence, 10)
    time.sleep(1)
    text = sentence()
    image = case.look(name, pid)
    sample = text and visible_sample(text["frame"], case.desktop.screen())
    return bool(sample) and has_text(case.desktop.pixels(image, grid(sample, *GRID)))


def check_text(case: Case, check: str, shown: bool, engine: str, detail: object = "") -> None:
    """The hosted Mac with macOS 27 draws no letters in any WebKit page. That says nothing about Shaar."""
    if engine == WEBKIT and not shown:
        with webkit_control.shown(case.desktop.helper.parent, page_url(case.site.origin, "plain-window")) as pid:
            plain = shows_sentence(case, "plain-window", pid)
        case.browser.bring_to_front()
        if not plain:
            case.not_tested(check, "a plain WebKit window shows no text on this Mac either")
            return
    case.check(check, shown, detail)


def is_drawn(points: Points) -> bool:
    return share(points) >= LEAST_SHARE


def check_engine(case: Case, check: str, page: str, expected: str,
                 plain_page_is_drawn: Callable[[], bool] | None = None) -> bool:
    """The page is on screen in this engine, and still is after the time that a change would take.

    A Mac that does not draw a plain WebKit page after the same steps says nothing about Shaar."""
    wait_until(lambda: shown_engine(case, page) == expected, 15, 0.3)
    time.sleep(SETTLE_SECONDS)
    shown, points = shown_engine(case, page), pictured(case, "on-screen", page)[page]
    if plain_page_is_drawn and shown == expected and not is_drawn(points) and not plain_page_is_drawn():
        case.not_tested(check, "a plain WebKit window does not show the page on this Mac either")
        return False
    return case.check(check, shown == expected and is_drawn(points),
                      {"expected": expected, "shown": shown, "share of the window in the picture": share(points)})


def check_same_place(case: Case, checks: dict[str, tuple[str, Points]]) -> None:
    """Compares one picture with the points that belonged to each page, or to the page before it, earlier."""
    now = pictured(case, "same-place", *(page for page, _ in checks.values()))
    for check, (page, before) in checks.items():
        kept = len(before & now[page]) / max(1, len(before))
        case.check(check, is_drawn(before) and kept >= SAME_PLACE,
                   {"before": share(before), "now": share(now[page]), "kept": round(kept, 2)})


def notice(case: Case) -> dict | None:
    return case.browser.element(USE_CHROMIUM)


def reload(case: Case, page: str) -> bool:
    started = time.monotonic()
    press_key(case.browser, "r", "cmd")
    return bool(case.site.wait(page, "load", since=started, timeout=15))


def go_back(case: Case) -> None:
    case.browser.click_control("browser.chrome.back")


def can_go_back(case: Case) -> bool:
    return bool((case.browser.element("browser.chrome.back") or {}).get("enabled"))


def require_secure_connections(case: Case, required: bool) -> None:
    """Works in the open settings. The test server has no certificate, so most cases cannot require them."""
    reveal(case.browser, SECURE_ONLY)
    if switch_state(case, SECURE_ONLY, "secure-connections") != required:
        press_in_settings(case.browser, SECURE_ONLY)


def typed_site(case: Case) -> str | None:
    return (case.browser.element(NEW_SITE) or {}).get("value")


def add_site(case: Case, site: str = SITE) -> None:
    """Types the site into Your sites. A site that is added there opens in the macOS web engine."""
    case.desktop.click(*center(reveal(case.browser, NEW_SITE)["frame"]))
    case.desktop.type(site)
    if not wait_until(lambda: typed_site(case) == site, 5):
        raise BrowserError(f"The field for a new site shows {typed_site(case)!r} and not {site!r}")
    case.desktop.key("return")
    reveal(case.browser, f"Remove {site}", "AXButton")
    case.look("your-sites")


def takes_player_sites(browser: Browser, evidence: Evidence) -> bool:
    """Whether Settings has the field for a site that opens in the macOS web engine. 0.3.4 does not have it, and one
    failure says so for the whole scenario. No case that needs such a site can run then."""
    found = []

    def look(case: Case) -> None:
        open_settings(case.browser, "privacy")
        found.append(case.check("Settings has a field for a new site", find(case.browser, NEW_SITE)))
        close_settings(case.browser)

    run_cases(browser, evidence, {"sites for the macOS web engine": with_new_profile(look)})
    return any(found)


def with_player_site(action: Callable[[Case], None], *more_sites: str,
                     secure_only: bool = False) -> Callable[[Case], None]:
    """Starts the case with a new profile in which only 127.0.0.1 and these sites open in the macOS web engine."""
    def start(case: Case) -> None:
        case.browser.start_clean()
        open_settings(case.browser, "privacy")
        require_secure_connections(case, secure_only)
        for site in (SITE, *more_sites):
            add_site(case, site)
        close_settings(case.browser)
        action(case)
    return start
