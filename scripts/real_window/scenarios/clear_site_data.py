# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Clear Cache and Clear Site Data really delete, and Settings says so, with and without an open page (#4122).

In 0.3.4 Settings says that the data could not be cleared while no page is open. With a page open it reports
success, but the app then only keeps the open tabs from using the cache for ten seconds. A new tab therefore
looks at what is left. The site controls clear in another way, and there 0.3.4 has no known fault.

In 0.3.4 the address panel sometimes opens without the keyboard after Settings closed. The typed address is
lost then (#4026), which fails a check of its own.
"""

from __future__ import annotations

from collections.abc import Callable
from http.cookies import SimpleCookie
import itertools
import json
import time
from urllib.parse import urlsplit

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from scenarios.clear_history import close_every_tab
from scenarios.session import close_settings, find, nodes, open_settings, press, press_in_settings, text_of
from site_server import Handler, listed
from steps import Case, run_cases, with_new_profile
from tabs import check_addresses, open_page, quit_app, tab_count


VALUE = "heron"
COOKIE = "real_window_kept"
WEEK = 604800
CLEARED = {"Clear Cache": "Cache cleared.", "Clear Site Data": "Site data cleared."}
FAILURES = ("Could not", "Shaar could not")
ANSWER_LIMIT = 75  # Seconds. The app itself gives up after 60.
SITE_CONTROLS = "Show site controls for this page"
CLEAR_COOKIES = "Delete the cookies this page uses, then reload"
CLEAR_ALL_SITE_DATA = "Delete cookies and stored data for this site in this profile"


class KeptHandler(Handler):
    """Adds a cookie and a file that the browser may keep for a week."""

    numbers = itertools.count(1)

    def do_GET(self) -> None:
        path = urlsplit(self.path).path
        if path == "/keep":
            value = listed(self.query().get("value"), (VALUE,))
            if not value:
                self.send_error(400)
                return
            self.respond(b"", headers={"Set-Cookie": f"{COOKIE}={value}; Max-Age={WEEK}; HttpOnly; Path=/"})
        elif path == "/kept-cookie":
            cookie = SimpleCookie(self.headers.get("Cookie", "")).get(COOKIE)
            self.respond(json.dumps({"cookie": cookie and cookie.value}).encode(), "application/json")
        elif path == "/numbered-file":
            self.respond(str(next(self.numbers)).encode(), headers={"Cache-Control": f"max-age={WEEK}"})
        else:
            super().do_GET()


def reported(case: Case, page: str, since: float) -> dict:
    found = case.site.wait(page, "kept", since=since, timeout=10)
    if not found:
        raise BrowserError(f"{page} did not say what the browser holds for it")
    return found["data"]


def visit(case: Case, page: str, keep: str = "") -> dict:
    """Opens the page in a new tab. What the browser holds for the site then."""
    started = time.monotonic()
    check_addresses(case, [open_page(case, f"/kept.html?name={page}" + (f"&keep={keep}" if keep else ""), page)])
    return reported(case, page, started)


def fill(case: Case) -> dict:
    """Gives the site a cookie, stored data and a cached file, and shows that a second page gets all three."""
    first, second = visit(case, "first", keep=VALUE), visit(case, "second")
    if not case.check("control: a second page gets the cookie, the stored data and the cached file",
                      second == first and first["cookie"] == first["storage"] == VALUE, [first, second]):
        raise BrowserError("The browser keeps nothing that could be cleared")
    return second


# Settings

def answer(case: Case, button: str) -> str | None:
    """What Settings says once it is done."""
    return next((text for text in map(text_of, nodes(case.browser))
                 if text == CLEARED[button] or text.startswith(FAILURES)), None)


def clear_in_settings(case: Case, button: str) -> dict:
    """Presses the button, confirms, and waits for the answer. The button is off while Settings loads."""
    open_settings(case.browser, "privacy")
    if not wait_until(lambda: (find(case.browser, f"{button}…", "AXButton") or {}).get("enabled"), 20, 0.5):
        raise BrowserError(f"{button} stays off in Settings")
    press_in_settings(case.browser, f"{button}…", "AXButton")
    started = time.monotonic()
    press(case.browser, button, "AXButton")
    said = wait_until(lambda: answer(case, button), ANSWER_LIMIT, 0.5)
    seconds = round(time.monotonic() - started, 1)
    case.look(button.replace(" ", "-").lower())
    close_settings(case.browser)
    return {"said": said, "seconds": seconds}


def clear_both(case: Case, before: dict, prepare: Callable[[Case], None]) -> None:
    """Clears the cache, then the site data. Each time a new tab shows what is left."""
    prepare(case)
    said = clear_in_settings(case, "Clear Cache")
    case.check("Settings says that the cache is cleared", said["said"] == CLEARED["Clear Cache"], said)
    after = visit(case, "after-cache")
    case.check("the cached file is gone", after["file"] > before["file"], {"before": before, "after": after})
    case.check("clearing the cache keeps the cookie and the stored data",
               after["cookie"] == after["storage"] == VALUE, after)

    prepare(case)
    said = clear_in_settings(case, "Clear Site Data")
    case.check("Settings says that the site data is cleared", said["said"] == CLEARED["Clear Site Data"], said)
    after = visit(case, "after-site-data")
    case.check("the cookie is gone", after["cookie"] is None, after)
    case.check("the stored data is gone", after["storage"] is None, after)


def close_pages(case: Case) -> None:
    close_every_tab(case)
    case.check("control: no page is open", tab_count(case.browser) == 0, tab_count(case.browser))


def restart_without_pages(case: Case) -> None:
    close_every_tab(case)
    quit_app(case)
    case.browser.launch()
    case.check("control: no page is open after the start", tab_count(case.browser) == 0, tab_count(case.browser))


def check_page_is_open(case: Case) -> None:
    case.check("control: a page is open", tab_count(case.browser) > 0, tab_count(case.browser))


def all_pages_closed(case: Case) -> None:
    clear_both(case, fill(case), close_pages)


def started_without_pages(case: Case) -> None:
    """The engine may hold work back until a first page has loaded, so this differs from closing the pages."""
    before = fill(case)
    restart_without_pages(case)
    kept = visit(case, "restarted")
    case.check("control: all three survive a restart", kept == before, {"before": before, "after": kept})
    clear_both(case, before, restart_without_pages)


def page_open(case: Case) -> None:
    clear_both(case, fill(case), check_page_is_open)


# Site controls

def clear_in_site_controls(case: Case, action: str) -> None:
    """Runs the action for the page in front. The panel closes on success and stays open with a text otherwise."""
    case.browser.click_control(SITE_CONTROLS)
    press(case.browser, action, "AXButton")
    closed = bool(wait_until(lambda: not case.browser.element(action), 20, 0.5))
    case.look("site-controls")
    said = [text for text in map(text_of, nodes(case.browser)) if text.startswith(FAILURES)]
    case.check("the site controls report no failure", closed and not said, {"closed": closed, "said": said})
    if not closed:
        case.desktop.key("escape")


def clear_cookies(case: Case) -> None:
    fill(case)
    started = time.monotonic()
    clear_in_site_controls(case, CLEAR_COOKIES)
    after = reported(case, "second", started)
    case.check("the page reloads without its cookie", after["cookie"] is None, after)
    case.check("the stored data stays", after["storage"] == VALUE, after)


def clear_all_site_data(case: Case) -> None:
    fill(case)
    clear_in_site_controls(case, CLEAR_ALL_SITE_DATA)
    after = visit(case, "after-all-site-data")
    case.check("the cookie is gone", after["cookie"] is None, after)
    case.check("the stored data is gone", after["storage"] is None, after)


def run(browser: Browser, evidence: Evidence) -> None:
    browser.site.RequestHandlerClass = KeptHandler
    try:
        run_cases(browser, evidence, {name: with_new_profile(action) for name, action in {
            "clear with all pages closed": all_pages_closed,
            "clear after a start without pages": started_without_pages,
            "clear with a page open": page_open,
            "clear cookies in the site controls": clear_cookies,
            "clear all site data in the site controls": clear_all_site_data,
        }.items()})
    finally:
        browser.site.RequestHandlerClass = Handler
