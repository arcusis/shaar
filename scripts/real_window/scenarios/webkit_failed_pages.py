# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""An https address that cannot be loaded, typed into a tab of the macOS web engine (#4096).

Shaar has to say so. While secure connections are required, which is the default, it once showed nothing.
Then only https pages open in that engine, and the test server has no certificate that macOS trusts. So
that case uses two public pages, each opened once. Only the macOS web engine has this message: Chromium
shows an error page of its own.
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from page_engine import (GRID, SITE, WEBKIT, can_go_back, check_engine, check_text, go_back, grid, has_text, notice,
                         open_player, takes_player_sites, with_player_site)
from scenarios.webkit_public_sites import loaded_page, visible_part
from steps import Case, run_cases


MESSAGE = "This page could not be opened"
UNKNOWN = "nowhere.invalid"  # No name below .invalid can ever exist.
PUBLIC_BEFORE, PUBLIC_AFTER = "example.com", "example.org"
Page = Callable[[Case, str], object]  # Checks, under this name, that the page is on screen.


def bad_addresses(case: Case) -> dict[str, str]:
    return {"a server without TLS": f"https://{SITE}:{case.site.server_port}/film",
            "an unknown name": f"https://{UNKNOWN}/film"}


def check_message(case: Case, kind: str, address: str) -> None:
    """The place of the message must also look different from before: an old page may have text there."""
    before = case.shoot("before")
    case.browser.enter_address(address, "l")
    wait_until(lambda: case.browser.element(MESSAGE), 30, 0.5)
    time.sleep(1)
    message, image = case.browser.element(MESSAGE), case.look("message")
    if not case.check(f"the message appears for {kind}", bool(message), address):
        return
    points = grid(message["frame"], *GRID)
    shown, earlier = case.desktop.pixels(image, points), case.desktop.pixels(before, points)
    case.check(f"the message is drawn for {kind}", has_text(shown) and shown != earlier, message["frame"])
    case.check(f"the message offers to reload after {kind}", bool(case.browser.element("Reload page")))


def check_message_gone(case: Case, when: str) -> None:
    case.check(f"the message is gone {when}", wait_until(lambda: not case.browser.element(MESSAGE), 10) is True)


def failed_pages(open_before: Page, check_before: Page, open_after: Page) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        open_before(case, "control: the page before is in the macOS web engine")
        bad = bad_addresses(case)
        for kind, address in bad.items():
            check_message(case, kind, address)
            case.check(f"Back can be used after {kind}", can_go_back(case))
            go_back(case)
            check_message_gone(case, f"after Back from {kind}")
            check_before(case, f"Back returns to the page before {kind}")
        # The next address is typed while the message is still there.
        check_message(case, "an unknown name again", bad["an unknown name"])
        open_after(case, "a good address loads after the message")
        check_message_gone(case, "once a page has loaded")
    return action


# Pages of the test server

def open_local(page: str) -> Page:
    def action(case: Case, check: str) -> None:
        open_player(case, page, shortcut="l")
        check_engine(case, check, page, WEBKIT)
    return action


def check_local(page: str) -> Page:
    return lambda case, check: check_engine(case, check, page, WEBKIT)


# Public pages

def visible_sample(frame: dict, screen: dict) -> dict | None:
    sample = visible_part(frame, screen, edge=0)
    if sample["width"] > 0 and sample["height"] > 0:
        return sample
    return None


def public_text(case: Case) -> dict | None:
    """The first text of the page that is inside the window. What it says does not matter: it can change any day."""
    page, window = loaded_page(case), case.browser.window()
    if not page or not window:
        return None
    viewport = visible_sample(window["frame"], case.desktop.screen())
    if not viewport:
        return None
    seen = visible_part(page["frame"], viewport)
    return next((node for node in walk(page) if node.get("role") == "AXStaticText"
                 and (node.get("value") or "").strip() and is_inside(node["frame"], seen)), None)


def is_inside(frame: dict, area: dict) -> bool:
    x, y = center(frame)
    return area["x"] < x < area["x"] + area["width"] and area["y"] < y < area["y"] + area["height"]


def check_public(site: str) -> Page:
    def action(case: Case, check: str) -> None:
        wait_until(lambda: public_text(case), 30, 0.5)
        time.sleep(1)
        text, image, address = public_text(case), case.look("public-page"), case.browser.shown_address()
        sample = text and visible_sample(text["frame"], case.desktop.screen())
        drawn = bool(sample) and has_text(case.desktop.pixels(image, grid(sample, *GRID)))
        detail = {"text": text and text["frame"], "address": address}
        if text and site in address:
            check_text(case, check, drawn, WEBKIT, detail)
        else:
            case.check(check, False, detail)
    return action


def open_public(site: str) -> Page:
    def action(case: Case, check: str) -> None:
        case.browser.enter_address(f"https://{site}/", "l")
        if not wait_until(lambda: public_text(case), 30, 0.5):
            raise BrowserError(f"{site} did not load")
        check_public(site)(case, check)
        case.check(f"{site} is in the macOS web engine", bool(notice(case)))
    return action


def run(browser: Browser, evidence: Evidence) -> None:
    if not takes_player_sites(browser, evidence):
        return
    public = failed_pages(open_public(PUBLIC_BEFORE), check_public(PUBLIC_BEFORE), open_public(PUBLIC_AFTER))
    local = failed_pages(open_local("before"), check_local("before"), open_local("after"))
    run_cases(browser, evidence, {
        "failed pages with secure connections required":
            with_player_site(public, UNKNOWN, PUBLIC_BEFORE, PUBLIC_AFTER, secure_only=True),
        "failed pages with plain http allowed": with_player_site(local, UNKNOWN),
    })
