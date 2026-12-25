# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The payment sheet opens over the page, and cancelling it returns AbortError (#3938).

No payment can complete: Google Pay runs in its test environment, nobody is signed in, and the sheet
is only ever cancelled.
"""

from __future__ import annotations

from pathlib import Path
import subprocess
import time

from browser import Browser, BrowserError
from desktop import PROMPT_OWNERS, center, same_frame, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase, run_prompt_cases


PAGE = "checkout"
SHEET_LOADS = 30  # The sheet is a page of Google. It has no button before it has loaded.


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
    case.save(f"{shot}-tree.json", case.desktop.tree(case.browser.pid))
    case.save(f"{shot}-windows.json", case.browser.windows())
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


def refuse_bluetooth(case: PromptCase) -> None:
    """Google's sign-in page makes macOS ask for Bluetooth, once per Mac and some seconds after it opens.

    The question must be gone before the sheet is cancelled, or it takes the click.
    """
    if case.browser.info["CFBundleIdentifier"] not in asked_for_bluetooth():
        wait_until(lambda: any(item["owner"] in PROMPT_OWNERS for item in case.desktop.windows()), 15, 0.5)
        time.sleep(1)
    case.refuse_system_prompts()


def asked_for_bluetooth() -> list[str]:
    """The apps for which macOS has an answer about Bluetooth."""
    query = "select client from access where service = 'kTCCServiceBluetoothAlways'"
    database = Path.home() / "Library/Application Support/com.apple.TCC/TCC.db"
    done = subprocess.run(["sudo", "sqlite3", "-readonly", database, query], capture_output=True, text=True)
    return done.stdout.split()


def cancel_payment(case: PromptCase, name: str, way: str) -> None:
    """Opens the sheet, cancels it in one way, and expects the page to be told."""
    window = case.browser.window()
    started, existing, sheet = open_sheet(case, name, way)
    refuse_bluetooth(case)
    refused = [item["data"] for item in case.site.events(PAGE, "payment", since=started)]
    case.check(f"{way}: the payment sheet opens over the page", sheet and over_page(sheet, window) and not refused,
               {"sheet": sheet and sheet["frame"], "answer": refused})
    if not sheet:
        raise BrowserError("There is no payment sheet to cancel")
    if way == "Escape key":
        case.desktop.key("escape")
    else:
        button = wait_until(lambda: cancel_button(case), SHEET_LOADS, 1)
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
    run_prompt_cases(browser, evidence, {
        "Google Pay sheet": payment_case("google-pay", ("Close button", "Escape key")),
        "Google Pay sheet with contact details": payment_case("google-pay-contact", ("Cancel button", "Escape key")),
    })
