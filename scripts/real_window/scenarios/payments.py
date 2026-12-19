# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The payment sheet opens over the page, and cancelling it returns AbortError (#3938).

No payment can complete: the test wallet refuses, and the Google Pay case uses its test environment
and is only ever cancelled.
"""

from __future__ import annotations

import json
import struct
import time
import zlib

from browser import Browser, BrowserError
from desktop import center, same_frame, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_cases
from site_server import Handler


PAGE = "checkout"


def square_png(size: int) -> bytes:
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    rows = (b"\0" + b"\x20\x60\xc0" * size) * size
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


class WalletHandler(Handler):
    """Publishes a payment app the way a wallet's own site does, so Chromium can offer it."""

    requests: list[str] = []

    def do_HEAD(self) -> None:
        self.do_GET()

    def do_GET(self) -> None:
        origin = f"http://{self.headers['Host']}"
        files = {
            "/wallet": (b"", "text/plain", {"Link": f'<{origin}/wallet-method.json>; rel="payment-method-manifest"'}),
            "/wallet-method.json": (json.dumps({"default_applications": [f"{origin}/wallet-app.json"],
                                                "supported_origins": [origin]}).encode(), "application/json", {}),
            "/wallet-app.json": (json.dumps({
                "name": "Real window test wallet", "short_name": "Test wallet", "start_url": "/",
                "icons": [{"src": "/wallet.png", "sizes": "192x192", "type": "image/png"}],
                "serviceworker": {"src": "/wallet-worker.js", "scope": "/wallet-scope/", "use_cache": False},
                "payment": {"supported_delegations": []},
            }).encode(), "application/manifest+json", {}),
            "/wallet.png": (square_png(192), "image/png", {}),
        }
        if "report" not in self.path:
            self.requests.append(f"{self.command} {self.path}")
        if self.path not in files:
            return super().do_GET()
        body, kind, headers = files[self.path]
        self.respond(b"" if self.command == "HEAD" else body, kind, headers)


def payment_windows(case: PromptCase, existing: set[int]) -> list[dict]:
    return [item for item in case.browser.windows() if item["id"] not in existing]


def cancel_button(case: PromptCase) -> dict | None:
    """The sheet's own Cancel or close button, never one of the browser's."""
    main = case.browser.window()
    for window in case.desktop.tree(case.browser.pid).get("children", []):
        if window.get("role") != "AXWindow" or main and same_frame(window["frame"], main["frame"]):
            continue
        for node in walk(window):
            named = {"Cancel", "Cancel payment", "Close"} & {node.get("title"), node.get("label")}
            if node.get("role") == "AXButton" and named:
                return node
    return None


def open_sheet(case: PromptCase, name: str, shot: str) -> tuple[float, set[int], dict | None]:
    existing = {item["id"] for item in case.browser.windows()}
    started = case.click_page(PAGE, name)
    opened = wait_until(lambda: payment_windows(case, existing), 10)
    time.sleep(3)
    case.shoot(shot)
    case.evidence.save(case.case, f"{shot}-tree.json", case.desktop.tree(case.browser.pid))
    case.evidence.save(case.case, f"{shot}-windows.json", case.browser.windows())
    case.evidence.save(case.case, f"{shot}-requests.json", WalletHandler.requests)
    opened = payment_windows(case, existing) if opened else []
    return started, existing, max(opened, key=lambda item: item["frame"]["height"], default=None)


def expect_cancelled(case: PromptCase, way: str, started: float, existing: set[int]) -> None:
    result = case.site.wait(PAGE, "payment", since=started, timeout=8)
    time.sleep(1)
    case.shoot(f"{way}-cancelled")
    case.check(f"{way}: the page gets AbortError", result and result["data"].get("error") == "AbortError",
               result and result["data"])
    case.check(f"{way}: the sheet is gone", not payment_windows(case, existing), payment_windows(case, existing))


def over_page(sheet: dict, window: dict) -> bool:
    """The sheet's middle lies in the part of the window that shows the page."""
    x, y = center(sheet["frame"])
    frame = window["frame"]
    return frame["x"] + 200 < x < frame["x"] + frame["width"] and frame["y"] + 40 < y < frame["y"] + frame["height"]


def cancel_payment(case: PromptCase, name: str, way: str) -> None:
    """Opens the sheet, cancels it in one way, and expects the page to be told."""
    window = case.browser.window()
    started, existing, sheet = open_sheet(case, name, way)
    case.refuse_system_prompts()  # Google's sign-in page looks for passkeys on nearby phones.
    refused = [item["data"] for item in case.site.events(PAGE, "payment", since=started)]
    case.check(f"{way}: the payment sheet opens over the page", sheet and over_page(sheet, window) and not refused,
               {"sheet": sheet and sheet["frame"], "answer": refused})
    if not sheet:
        raise BrowserError("There is no payment sheet to cancel")
    if way == "Escape key":
        case.desktop.key("escape")
    else:
        button = cancel_button(case)
        case.check(f"{way}: the sheet has one", button)
        if not button:
            raise BrowserError(f"The sheet has no {way}")
        case.desktop.click(*center(button["frame"]))
    expect_cancelled(case, way, started, existing)


def payment_case(name: str, ways: tuple[str, ...]):
    def action(case: PromptCase) -> None:
        case.browser.open(f"/payments.html?name={PAGE}", PAGE)
        for way in ways:
            cancel_payment(case, name, way)
        case.check("the address field still opens", case.browser.address_field_opens())
    return action


def run(browser: Browser, evidence: Evidence) -> None:
    browser.site.RequestHandlerClass = WalletHandler
    try:
        run_cases(browser, evidence, {
            "payment sheet": payment_case("test-wallet", ("Cancel button", "Escape key")),
            "Google Pay sheet": payment_case("google-pay", ("Close button", "Escape key")),
            "Google Pay sheet with contact details":
                payment_case("google-pay-contact", ("Cancel button", "Escape key")),
        })
    finally:
        browser.site.RequestHandlerClass = Handler
