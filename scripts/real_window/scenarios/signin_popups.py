# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Cross-origin sign-in popup: z-order, requested size, focus, typing, postMessage and self-close (#3974)."""

from __future__ import annotations

from pathlib import Path
import time
from urllib.parse import urlencode

from browser import Browser, BrowserError
from desktop import DesktopError, center, wait_until
from evidence import Evidence


POPUP_SIZE = (460, 520)
POPUP_COLOUR = (24, 136, 96)
COLOUR_TOLERANCE = 35
SETTLE_SECONDS = 2.0


def ordinary_windows(browser: Browser) -> list[dict]:
    """Visible ordinary browser windows, front to back."""
    return [
        item
        for item in browser.windows()
        if item["layer"] == 0 and item["frame"]["width"] > 200 and item["frame"]["height"] > 150
    ]


def near_colour(pixel: list[int], expected: tuple[int, int, int]) -> bool:
    return len(pixel) == 3 and all(abs(got - want) <= COLOUR_TOLERANCE for got, want in zip(pixel, expected))


class SignInCase:
    def __init__(self, browser: Browser, evidence: Evidence, name: str):
        self.browser, self.evidence, self.name = browser, evidence, name
        self.desktop, self.site = browser.desktop, browser.site
        self.shots = 0

    def check(self, name: str, passed: object, detail: object = "") -> bool:
        return self.evidence.check(self.name, name, bool(passed), detail)

    def shoot(self, label: str) -> Path:
        self.shots += 1
        path = self.evidence.path(self.name, f"{self.shots:02}-{label}.png")
        self.desktop.screenshot(path)
        return path

    def save_state(self, label: str) -> None:
        self.evidence.save(self.name, f"{label}-windows.json", ordinary_windows(self.browser))
        if self.browser.running():
            self.evidence.save(self.name, f"{label}-tree.json", self.desktop.tree(self.browser.pid))

    def popup_drawn(self, image: Path, window: dict | None) -> tuple[bool, list[int]]:
        if not window:
            return False, []
        frame = window["frame"]
        # Sample near the lower right of the popup, away from the form controls.
        point = (frame["x"] + frame["width"] - 30, frame["y"] + frame["height"] - 30)
        pixel = self.desktop.pixels(image, [point])[0]
        return near_colour(pixel, POPUP_COLOUR), pixel


def cross_origin_signin(case: SignInCase) -> None:
    opener_page = "signin-opener"
    popup_page = "signin-popup"
    popup_origin = case.site.other_origin

    path = "/signin-opener.html?" + urlencode({"name": opener_page, "popupOrigin": popup_origin})
    case.browser.open(path, opener_page)
    before_windows = ordinary_windows(case.browser)
    if not before_windows:
        raise BrowserError("No opener browser window found")
    opener_window = before_windows[0]
    existing_ids = {item["id"] for item in before_windows}

    case.shoot("before")
    started = case.browser.click_page(opener_page, "open-signin")
    time.sleep(0.4)
    case.shoot("during")

    ready = case.site.wait(popup_page, "popup-ready", since=started, timeout=15)
    popup_window = wait_until(
        lambda: next((item for item in ordinary_windows(case.browser) if item["id"] not in existing_ids), None),
        10,
    )
    time.sleep(SETTLE_SECONDS)
    after_image = case.shoot("popup-open")
    case.save_state("popup-open")

    # Verify cross-origin load and window.opener presence.
    case.check(
        "the popup loads on the sign-in origin with window.opener",
        ready and ready["data"].get("origin") == popup_origin and ready["data"].get("hasOpener") is True,
        ready and ready["data"],
    )

    # Verify z-order: popup window must appear before opener window in CGWindowList.
    ordered = ordinary_windows(case.browser)
    ordered_ids = [item["id"] for item in ordered]
    popup_index = ordered_ids.index(popup_window["id"]) if popup_window and popup_window["id"] in ordered_ids else -1
    opener_index = ordered_ids.index(opener_window["id"]) if opener_window["id"] in ordered_ids else -1
    case.check(
        "the popup window is in front of the opener",
        popup_index >= 0 and opener_index >= 0 and popup_index < opener_index,
        {"order": ordered_ids, "popup_id": popup_window and popup_window["id"], "opener_id": opener_window["id"]},
    )

    # Verify popup pixels are actually drawn.
    drawn, pixel = case.popup_drawn(after_image, popup_window)
    case.check("the popup content is drawn on screen", drawn, {"pixel": pixel, "frame": popup_window and popup_window["frame"]})

    # Verify requested inner size and native window frame.
    popup_state = case.site.state(popup_page, timeout=5)
    got_inner = popup_state and (popup_state["innerWidth"], popup_state["innerHeight"])
    case.check(
        "the popup page has the requested size",
        got_inner == POPUP_SIZE,
        {"asked": POPUP_SIZE, "got": got_inner},
    )
    frame = popup_window["frame"] if popup_window else None
    # Shaar wraps the popup viewport in 8px left/right border padding (+16px width) and a title strip.
    native_ok = bool(
        frame
        and POPUP_SIZE[0] <= frame["width"] <= POPUP_SIZE[0] + 24
        and POPUP_SIZE[1] <= frame["height"] <= POPUP_SIZE[1] + 90
    )
    case.check(
        "the native popup window matches the requested size",
        native_ok,
        {"asked": POPUP_SIZE, "frame": frame},
    )

    # Verify initial focus and typing WITHOUT clicking the popup first.
    case.check(
        "the popup has initial keyboard focus",
        bool(popup_state and popup_state.get("focused")),
        {"popup_focused": popup_state and popup_state.get("focused"), "ready": ready and ready["data"]},
    )

    nonce_popup = f"oauth-{int(time.time() * 10) % 100000}"
    typed_at = time.monotonic()
    case.desktop.type(nonce_popup)
    typed_event = wait_until(
        lambda: next(
            (ev for ev in reversed(case.site.events(popup_page, "code-input", since=typed_at))
             if ev["data"].get("value") == nonce_popup),
            None,
        ),
        6,
    )
    time.sleep(0.4)
    case.shoot("typed-in-popup")

    opener_leaks = case.site.events(opener_page, "field-input", since=typed_at)
    opener_keys = case.site.events(opener_page, "keydown", since=typed_at)
    latest_popup_inputs = case.site.events(popup_page, "code-input", since=typed_at)
    case.check(
        "typing without clicking reaches the popup input",
        bool(typed_event),
        {"expected": nonce_popup, "got": latest_popup_inputs[-1]["data"] if latest_popup_inputs else None},
    )
    case.check(
        "typing into the popup leaves the opener input empty",
        not opener_leaks and not opener_keys,
        {"opener_inputs": [ev["data"] for ev in opener_leaks], "opener_keys": [ev["data"] for ev in opener_keys]},
    )

    # If initial focus failed (already recorded as FAIL above), click the popup input so the
    # independent postMessage, window.close(), and focus-return checks still produce signal.
    if not typed_event and popup_window:
        click_popup_input(case, popup_page, popup_window)
        retry_at = time.monotonic()
        case.desktop.type(nonce_popup)
        wait_until(
            lambda: next(
                (ev for ev in reversed(case.site.events(popup_page, "code-input", since=retry_at))
                 if ev["data"].get("value") == nonce_popup),
                None,
            ),
            5,
        )
        time.sleep(0.3)
        case.shoot("typed-after-click")

    # Submit the popup form by pressing Return: sends postMessage to opener and calls window.close().
    submitted_at = time.monotonic()
    case.desktop.key("return")
    post_msg = case.site.wait(opener_page, "postmessage", since=submitted_at, timeout=10)
    popup_gone = wait_until(
        lambda: not any(item["id"] not in existing_ids for item in ordinary_windows(case.browser)),
        10,
    )
    page_stopped = wait_until(lambda: not case.site.state(popup_page, timeout=1), 6)
    time.sleep(0.6)
    case.shoot("after-close")
    case.save_state("after-close")

    expected_payload = {"type": "signin-token", "nonce": nonce_popup}
    case.check(
        "the opener receives cross-origin postMessage with the exact nonce",
        bool(
            post_msg
            and post_msg["data"].get("origin") == popup_origin
            and post_msg["data"].get("data") == expected_payload
        ),
        post_msg and post_msg["data"],
    )
    case.check(
        "the popup closes itself via window.close()",
        bool(popup_gone and page_stopped),
        {"remaining_windows": [item["id"] for item in ordinary_windows(case.browser)], "stopped": bool(page_stopped)},
    )

    # Verify focus returns to the opener without clicking it first.
    nonce_opener = f"return-{int(time.time() * 10) % 100000}"
    return_typed_at = time.monotonic()
    case.desktop.type(nonce_opener)
    opener_typed = wait_until(
        lambda: next(
            (ev for ev in reversed(case.site.events(opener_page, "field-input", since=return_typed_at))
             if ev["data"].get("value") == nonce_opener),
            None,
        ),
        6,
    )
    case.shoot("opener-focused")
    latest_opener_inputs = case.site.events(opener_page, "field-input", since=return_typed_at)
    case.check(
        "focus returns to the opener after the popup closes",
        bool(opener_typed),
        {"expected": nonce_opener, "got": latest_opener_inputs[-1]["data"] if latest_opener_inputs else None},
    )
    case.check("Command-L opens the address field afterwards", case.browser.address_field_opens())


def noopener_control(case: SignInCase) -> None:
    opener_page = "noopener-opener"
    popup_page = "noopener-popup"
    popup_origin = case.site.other_origin

    path = "/signin-opener.html?" + urlencode({"name": opener_page, "popupOrigin": popup_origin})
    case.browser.open(path, opener_page)
    existing_ids = {item["id"] for item in ordinary_windows(case.browser)}

    case.shoot("before")
    started = case.browser.click_page(opener_page, "open-noopener")
    time.sleep(0.4)
    case.shoot("during")

    ready = case.site.wait(popup_page, "popup-ready", since=started, timeout=15)
    time.sleep(1.5)
    case.shoot("after")
    case.save_state("after")

    case.check(
        "control: noopener popup opens on the sign-in origin",
        bool(ready and ready["data"].get("origin") == popup_origin),
        ready and ready["data"],
    )
    case.check(
        "control: noopener popup has window.opener === null",
        bool(ready and ready["data"].get("hasOpener") is False),
        ready and ready["data"],
    )

    # Attempt to type and submit: verify the form actually submitted with hasOpener === false,
    # and confirm no postMessage reaches the opener. Click the control popup input if it lacks
    # initial focus so this negative control isolates window.opener === null.
    control_state = case.site.state(popup_page, timeout=3)
    control_window = next((item for item in ordinary_windows(case.browser) if item["id"] not in existing_ids), None)
    if (not control_state or not control_state.get("focused")) and control_window:
        click_popup_input(case, popup_page, control_window)
    submit_at = time.monotonic()
    case.desktop.type("blocked-nonce")
    time.sleep(0.3)
    case.desktop.key("return")
    submitted = case.site.wait(popup_page, "popup-submit", since=submit_at, timeout=5)
    case.check(
        "control: noopener popup submits with hasOpener === false",
        bool(submitted and submitted["data"].get("hasOpener") is False),
        submitted and submitted["data"],
    )
    time.sleep(1.5)
    leaked_msg = case.site.events(opener_page, "postmessage", since=submit_at)
    case.check(
        "control: noopener popup cannot postMessage to the opener",
        bool(submitted) and not leaked_msg,
        [ev["data"] for ev in leaked_msg],
    )

    # Clean up any extra popup window or tab opened by the control.
    close_extra_windows(case.browser, existing_ids)
    case.shoot("closed")


def click_popup_input(case: SignInCase, popup_page: str, popup_window: dict) -> None:
    """Clicks #code inside a specific popup window using real mouse coordinates."""
    frame = popup_window["frame"]
    origin = case.browser.origin(popup_page, center(frame))
    state = case.site.state(popup_page, timeout=3)
    if origin and state and "code" in state["boxes"]:
        local = state["boxes"]["code"]
        case.desktop.click(origin[0] + local["x"] + local["width"] / 2, origin[1] + local["y"] + local["height"] / 2)
        time.sleep(0.3)


def close_extra_windows(browser: Browser, existing_ids: set[int]) -> None:
    """Closes any popup windows not present before a case started."""
    for _ in range(3):
        extras = [item for item in ordinary_windows(browser) if item["id"] not in existing_ids]
        if not extras:
            return
        browser.desktop.click(*center(extras[0]["frame"]))
        time.sleep(0.3)
        browser.desktop.key("w", "cmd")
        wait_until(
            lambda: not any(item["id"] == extras[0]["id"] for item in ordinary_windows(browser)),
            5,
        )


def run(browser: Browser, evidence: Evidence) -> None:
    for name, action in (
        ("sign-in popup", cross_origin_signin),
        ("sign-in popup noopener control", noopener_control),
    ):
        baseline_ids = {item["id"] for item in ordinary_windows(browser)}
        case = SignInCase(browser, evidence, name)
        try:
            action(case)
        except (BrowserError, DesktopError) as error:
            case.shoot("stopped")
            case.save_state("stopped")
            evidence.check(name, "the case runs to its end", False, str(error))
        finally:
            close_extra_windows(browser, baseline_ids)
        with browser.site.changed:
            saved_events = [item for item in browser.site.reports if item["event"] != "mousemove"]
            browser.site.reports.clear()
        evidence.save(name, "page-events.json", saved_events)
        browser.give_keyboard_back()
        browser.close_tab()
