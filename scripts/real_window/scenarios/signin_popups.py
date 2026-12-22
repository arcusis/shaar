# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A sign-in window of another site: size, order, keyboard, its message to the page and its own closing (#3974).

0.3.4 opens it smaller than the page asked (#3949) and without the keyboard (#4063).
"""

from __future__ import annotations

from pathlib import Path
import time
from urllib.parse import urlencode

from browser import Browser, BrowserError
from desktop import center, near_colour, wait_until
from evidence import Evidence
from scenarios.windows import WindowCase
from steps import Case, run_cases


POPUP_SIZE = (460, 520)
POPUP_COLOUR = (24, 136, 96)
# The app adds a border of 8 points on both sides and a strip for the title.
LARGEST_BORDER = (24, 90)


class SignInCase(WindowCase):
    """Each case opens a page of its own."""

    def begin(self) -> None:
        Case.begin(self)

    def popup(self) -> dict | None:
        return next((item for item in self.new_windows() if item["layer"] == 0), None)

    def open_page(self, page: str) -> None:
        query = urlencode({"name": page, "popupOrigin": self.site.other_origin})
        self.browser.open(f"/signin-opener.html?{query}", page)

    def open_popup(self, page: str, button: str, popup: str) -> dict:
        """What the new page reports once it is ready."""
        self.shoot("before")
        started = self.browser.click_page(page, button)
        ready = self.site.wait(popup, "popup-ready", since=started, timeout=15)
        wait_until(self.popup, 10)
        time.sleep(2)
        return ready["data"] if ready else {}

    def typed(self, page: str, event: str, text: str) -> bool:
        """Types without a click first. Whether the page's field then holds this text."""
        started = time.monotonic()
        self.desktop.type(text)
        return bool(wait_until(lambda: any(item["data"].get("value") == text
                                           for item in self.site.events(page, event, since=started)), 6))

    def click_code_field(self, popup: str, window: dict) -> None:
        origin, state = self.browser.origin(popup, center(window["frame"])), self.site.state(popup, timeout=3)
        if not origin or not state:
            raise BrowserError("The sign-in window does not answer the mouse")
        x, y = center(state["boxes"]["code"])
        self.desktop.click(origin[0] + x, origin[1] + y)
        time.sleep(0.3)


def shows_popup(case: SignInCase, image: Path, window: dict | None) -> bool:
    """Looks near the lower right corner, away from the form."""
    if not window:
        return False
    frame = window["frame"]
    corner = frame["x"] + frame["width"] - 30, frame["y"] + frame["height"] - 30
    return near_colour(case.desktop.pixels(image, [corner])[0], POPUP_COLOUR, 35)


def check_window(case: SignInCase, opener: int, state: dict | None) -> None:
    window = case.popup()
    image = case.look("popup-open")
    order = [item["id"] for item in case.browser.large_windows()]
    in_front = window and {window["id"], opener} <= set(order) and order.index(window["id"]) < order.index(opener)
    case.check("the popup window is in front of the opener", in_front,
               {"order": order, "popup": window and window["id"], "opener": opener})
    case.check("the popup content is drawn on screen", shows_popup(case, image, window), window and window["frame"])
    inner = state and (state["innerWidth"], state["innerHeight"])
    case.check("the popup page has the requested size", inner == POPUP_SIZE, {"asked": POPUP_SIZE, "got": inner})
    outer = window and (window["frame"]["width"], window["frame"]["height"])
    case.check("the native popup window matches the requested size",
               outer and all(asked <= got <= asked + border
                             for asked, got, border in zip(POPUP_SIZE, outer, LARGEST_BORDER)),
               {"asked": POPUP_SIZE, "got": outer})


def check_first_typing(case: SignInCase, page: str, popup: str, code: str, state: dict | None) -> None:
    case.check("the popup has initial keyboard focus", state and state["focused"], state and state["focused"])
    started = time.monotonic()
    arrived = case.typed(popup, "code-input", code)
    case.shoot("typed")
    case.check("typing without clicking reaches the popup input", arrived)
    leaked = [item["event"] for event in ("field-input", "keydown") for item in case.site.events(page, event, started)]
    case.check("typing into the popup leaves the opener input empty", not leaked, leaked)
    window = case.popup()
    if not arrived and window:  # The message, the closing and the way back are questions of their own.
        case.click_code_field(popup, window)
        case.typed(popup, "code-input", code)


def check_return(case: SignInCase, page: str, popup: str, code: str) -> None:
    """Return sends the form. The popup then tells its opener and closes itself."""
    submitted = time.monotonic()
    case.desktop.key("return")
    message = case.site.wait(page, "postmessage", since=submitted, timeout=10)
    gone = wait_until(lambda: not case.popup(), 10)
    stopped = wait_until(lambda: not case.site.state(popup, timeout=1), 6)
    time.sleep(0.6)
    case.look("after-close")
    received = message["data"] if message else {}
    case.check("the opener receives cross-origin postMessage with the exact nonce",
               received.get("origin") == case.site.other_origin
               and received.get("data") == {"type": "signin-token", "nonce": code}, received)
    case.check("the popup closes itself via window.close()", gone and stopped,
               {"window gone": bool(gone), "page stopped": bool(stopped)})
    case.check("focus returns to the opener after the popup closes", case.typed(page, "field-input", "back-again"))
    case.shoot("typed-in-the-opener")
    case.check("Command-L opens the address field afterwards", case.browser.address_field_opens())


def sign_in(case: SignInCase) -> None:
    page, popup, code = "signin-opener", "signin-popup", "one-time-code"
    case.open_page(page)
    opener = case.browser.window()["id"]
    ready = case.open_popup(page, "open-signin", popup)
    case.check("the popup loads on the sign-in origin with window.opener",
               ready.get("origin") == case.site.other_origin and ready.get("hasOpener") is True, ready)
    state = case.site.state(popup)
    check_window(case, opener, state)
    check_first_typing(case, page, popup, code, state)
    check_return(case, page, popup, code)


def without_opener(case: SignInCase) -> None:
    """The same page without a way back to its opener, so the message above says something."""
    page, popup = "noopener-opener", "noopener-popup"
    case.open_page(page)
    ready = case.open_popup(page, "open-noopener", popup)
    case.look("popup-open")
    case.check("control: noopener popup opens on the sign-in origin",
               ready.get("origin") == case.site.other_origin, ready)
    case.check("control: noopener popup has window.opener === null", ready.get("hasOpener") is False, ready)
    state, window = case.site.state(popup, timeout=3), case.popup()
    if window and not (state and state["focused"]):
        case.click_code_field(popup, window)
    started = time.monotonic()
    case.desktop.type("blocked-code")
    time.sleep(0.3)
    case.desktop.key("return")
    submitted = case.site.wait(popup, "popup-submit", since=started, timeout=5)
    case.check("control: noopener popup submits with hasOpener === false",
               submitted and submitted["data"].get("hasOpener") is False, submitted and submitted["data"])
    time.sleep(1.5)
    leaked = [item["data"] for item in case.site.events(page, "postmessage", since=started)]
    case.check("control: noopener popup cannot postMessage to the opener", submitted and not leaked, leaked)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"sign-in popup": sign_in, "sign-in popup noopener control": without_opener},
              SignInCase)
