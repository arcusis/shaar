# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page that asks for a passkey opens a window of the engine, and cancelling it tells the page (#296).

Without the passkeys of the Mac, that window is the only way to a phone or a security key. No passkey can
be made or used here, because the runner has neither. Without Bluetooth the window can begin with a page
about Bluetooth, with the choices behind it, and the QR code for a phone stays untested.
"""

from __future__ import annotations

from collections.abc import Callable
import re
import time

from browser import Browser, BrowserError
from desktop import center, same_frame, wait_until, walk
from evidence import Evidence
from scenarios.bluetooth_question import forget_the_answer
from scenarios.dialogs import PromptCase, keyboard_reaches, run_prompt_cases, texts
from scenarios.payments import over_page, payment_windows as new_windows
from scenarios.permissions import allow_system_prompt


PAGE = "passkeys"
SITE = "localhost"  # An address with numbers cannot have passkeys.
WAYS_ON = re.compile(r"QR code|phone|security key", re.IGNORECASE)
PHONE = re.compile(r"phone", re.IGNORECASE)
QR_CODE = re.compile(r"QR code", re.IGNORECASE)
BLUETOOTH_REFUSED = re.compile(r"permission to use Bluetooth")
BLUETOOTH_OFF = re.compile(r"Turn on Bluetooth")
ANOTHER_WAY = re.compile("^Save another way$")
QR_CHECK = "the window shows a QR code for the phone"


def passkey_window(case: PromptCase, existing: set[int]) -> dict | None:
    """The window that opened for the question, as the element tree describes it, once it has text."""
    frames = [item["frame"] for item in new_windows(case, existing)]
    return next((node for node in case.desktop.tree(case.browser.pid).get("children", [])
                 if node.get("role") == "AXWindow" and texts(node)
                 and any(same_frame(node["frame"], frame) for frame in frames)), None)


def button(window: dict, wanted: re.Pattern) -> dict | None:
    return next((node for node in walk(window) if node.get("role") == "AXButton" and "frame" in node
                 and any(wanted.search(node.get(key) or "") for key in ("title", "label"))), None)


def says(window: dict | None, wanted: re.Pattern) -> bool:
    return bool(window) and any(wanted.search(text) for text in texts(window))


def ask(case: PromptCase, question: str, shot: str, bluetooth: Callable[[], object]) -> tuple[float, set[int], dict]:
    """Clicks the page's button and waits for the window, which must lie over the page.

    macOS can ask whether the app may use Bluetooth at the same moment. Its question would take the next click.
    """
    page_window = case.browser.window()
    existing = {item["id"] for item in case.browser.windows()}
    started = case.click_page(PAGE, question)
    wait_until(lambda: passkey_window(case, existing), 15, 0.5)
    time.sleep(2)  # The window can go on from a waiting sign to the question.
    bluetooth()
    case.shoot(shot)
    case.save(f"{shot}-tree.json", case.desktop.tree(case.browser.pid))
    shown = passkey_window(case, existing)
    case.check(f"{shot}: a window opens over the page", shown and over_page(shown, page_window),
               {"window": shown and shown["frame"], "answer": answer(case, started, 0)})
    if not shown:
        raise BrowserError("No window asks for the passkey")
    return started, existing, shown


def past_bluetooth(case: PromptCase, shot: str, window: dict, existing: set[int]) -> dict:
    """Creating a passkey can begin with a page about Bluetooth. The choices are behind its "Save another way"."""
    if not says(window, BLUETOOTH_REFUSED):
        return window
    other = button(window, ANOTHER_WAY)
    if not other:
        raise BrowserError(f"The page about Bluetooth offers no other way: {texts(window)}")
    case.desktop.click(*center(other["frame"]))

    def choices() -> dict | None:
        shown = passkey_window(case, existing)
        return shown if shown and not says(shown, BLUETOOTH_REFUSED) else None

    shown = wait_until(choices, 5) or window
    case.shoot(f"{shot}-another-way")
    return shown


def answer(case: PromptCase, since: float, timeout: float) -> dict | None:
    told = case.site.wait(PAGE, "passkey", since=since, timeout=timeout)
    return told and told["data"]


def press_cancel(case: PromptCase, window: dict) -> None:
    cancel = button(window, re.compile("^Cancel$"))
    if not cancel:
        raise BrowserError(f"The window has no Cancel: {texts(window)}")
    case.desktop.click(*center(cancel["frame"]))


def press_escape(case: PromptCase, window: dict) -> None:
    case.desktop.key("escape")


def expect_refusal(case: PromptCase, shot: str, started: float, existing: set[int]) -> None:
    told = answer(case, started, 8)
    case.check(f"{shot}: the page hears the no", told and told.get("error") == "NotAllowedError", told)
    gone = wait_until(lambda: not new_windows(case, existing), 5)
    case.shoot(f"{shot}-ended")
    case.check(f"{shot}: the window is gone", gone, new_windows(case, existing))
    case.check(f"{shot}: the page has the keyboard again", keyboard_reaches(case, PAGE))


def open_page(case: PromptCase) -> None:
    case.open(f"{case.site.other_origin}/passkeys.html?name={PAGE}", PAGE)


def refused(question: str) -> Callable[[PromptCase], None]:
    def action(case: PromptCase) -> None:
        open_page(case)
        for way, end in {"Cancel button": press_cancel, "Escape key": press_escape}.items():
            started, existing, window = ask(case, question, way, case.refuse_system_prompts)
            window = past_bluetooth(case, way, window, existing)
            said = texts(window)
            case.check(f"{way}: the window names the site", any(SITE in text for text in said), said)
            case.check(f"{way}: the window offers a phone or a security key", says(window, WAYS_ON), said)
            case.check(f"{way}: the page waits for the answer", not answer(case, started, 1))
            end(case, window)
            expect_refusal(case, way, started, existing)
        case.check("the address field still opens", case.browser.address_field_opens())
    return action


def phone(case: PromptCase) -> None:
    """Chooses the phone. The code needs Bluetooth, which the other cases refused, so macOS must ask again."""
    def allow() -> object:
        return allow_system_prompt(case, "phone")

    case.browser.stop()
    forgotten = forget_the_answer(case.browser)
    case.browser.start_clean()
    open_page(case)
    started, existing, window = ask(case, "sign-in", "phone", allow)
    offer = button(window, PHONE)
    if offer:
        case.desktop.click(*center(offer["frame"]))
        allow()
        time.sleep(2)
        case.shoot("phone-chosen")
        window = passkey_window(case, existing) or window
    if says(window, BLUETOOTH_OFF):
        case.not_tested(QR_CHECK, f"this Mac has no Bluetooth that is on: {texts(window)}")
    elif offer or says(window, QR_CODE):
        case.check(QR_CHECK, says(window, QR_CODE), texts(window))
    else:
        case.not_tested(QR_CHECK, f"no phone is offered (macOS could ask for Bluetooth: {forgotten}): {texts(window)}")
    press_cancel(case, window)
    expect_refusal(case, "phone", started, existing)


def run(browser: Browser, evidence: Evidence) -> None:
    run_prompt_cases(browser, evidence, {
        "creating a passkey": refused("create"),
        "signing in with a passkey": refused("sign-in"),
        "passkey on a phone": phone,
    })
