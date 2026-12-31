# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Password fields keep macOS Secure Event Input enabled across normal user transitions (#4630).

Engine 82 gates Secure Event Input on key window and first responder. These six counter-tests verify
that legitimate user focus in a password field still enables Secure Event Input in every normal path.
"""

from __future__ import annotations

import json
from pathlib import Path
import tempfile
import time

from browser import Browser, BrowserError
from desktop import center, remove, wait_until, walk
from evidence import Evidence
from scenarios.dev_mode_popover import click_settings, scroll_settings_down, settings_node
from scenarios.extensions_settings_pictures import accept_unpacked_consent
from scenarios.links_and_mini_windows import open_link
from scenarios.open_from_other_apps import close_mini_windows, mini_windows
from scenarios.private_settings import SECTION, open_settings as open_settings_window
from scenarios.session import close_settings, find, nodes, press, text_of
from steps import (
    Case,
    another_app_active,
    go_to,
    run_cases,
    wait_for_control,
    wait_for_new_window,
    with_new_profile,
)


PW_PAGE = "pw-main"
OTHER_TAB = "other-tab"
MINI_PW = "pw-mini"
EXT_HOST = "pw-ext-host"
EXT_NAME = "Password Panel Probe"


def focus_password(case: Case, page: str) -> None:
    clicked = case.browser.click_page(page, "pw")
    if not case.site.wait(page, "focus", since=clicked, timeout=5):
        raise BrowserError(f"{page} password field did not receive focus")


def is_secure_enabled(case: Case) -> bool:
    state = case.desktop.secure_input()
    return bool(state.get("enabled")) if isinstance(state, dict) else bool(state)


def secure_on(case: Case, timeout: float = 5.0) -> bool:
    return bool(wait_until(lambda: is_secure_enabled(case), timeout, 0.1))


def secure_off(case: Case, timeout: float = 5.0) -> bool:
    return bool(wait_until(lambda: not is_secure_enabled(case), timeout, 0.1))


def make_password_extension(root: Path) -> Path:
    folder = root / "password-panel-probe"
    folder.mkdir(parents=True, exist_ok=True)
    manifest = {
        "manifest_version": 3,
        "name": EXT_NAME,
        "version": "1.0.0",
        "description": "Test extension with a password field inside its popup panel",
        "action": {
            "default_popup": "popup.html",
            "default_title": EXT_NAME,
        },
    }
    popup_html = (
        "<!DOCTYPE html>\n"
        "<html lang=\"en\">\n"
        "<meta charset=\"utf-8\">\n"
        f"<title>{EXT_NAME}</title>\n"
        "<style>\n"
        "  body { margin: 16px; width: 280px; font: 16px system-ui; }\n"
        "  input { height: 40px; width: 240px; font: inherit; }\n"
        "</style>\n"
        f"<h1>{EXT_NAME}</h1>\n"
        "<input id=\"ext-pw\" type=\"password\" aria-label=\"Extension Password\" autocomplete=\"off\">\n"
        "</html>\n"
    )
    (folder / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    (folder / "popup.html").write_text(popup_html, encoding="utf-8")
    return folder


def extension_popup_area(browser: Browser) -> dict | None:
    return next(
        (
            node for node in nodes(browser)
            if node.get("role") == "AXWebArea"
            and EXT_NAME in text_of(node)
            and node.get("frame", {}).get("width", 9999) < 600
        ),
        None,
    )


def extension_password_field(area: dict) -> dict | None:
    for node in walk(area):
        if "frame" not in node:
            continue
        role = node.get("role") or ""
        label = text_of(node)
        if role in ("AXTextField", "AXSecureTextField") or "Extension Password" in label:
            return node
    return None


def load_unpacked_extension_via_developer_settings(case: Case, ext_folder: Path) -> None:
    open_settings_window(case)
    click_settings(case, f"{SECTION}developer")
    scroll_settings_down(case)
    if not settings_node(case, "settings.extensions.loadUnpacked"):
        click_settings(case, "settings.extensions.developerMode")
        if not wait_until(lambda: settings_node(case, "settings.extensions.loadUnpacked"), 8, 0.2):
            raise BrowserError("Load unpacked button did not appear after enabling Developer mode")
    wait_for_new_window(case, lambda: click_settings(case, "settings.extensions.loadUnpacked"))
    go_to(case, ext_folder)
    time.sleep(0.5)
    case.desktop.key("return")
    accept_unpacked_consent(case.browser)
    close_settings(case.browser)


def click_password(case: Case) -> None:
    case.browser.open(f"/password-input.html?name={PW_PAGE}", PW_PAGE, "l")
    focus_password(case, PW_PAGE)
    case.check("click into password field enables Secure Event Input", secure_on(case))


def app_switch_and_back(case: Case) -> None:
    case.browser.open(f"/password-input.html?name={PW_PAGE}", PW_PAGE, "l")
    focus_password(case, PW_PAGE)
    if not secure_on(case):
        raise BrowserError("Secure Event Input was not enabled before app switch")
    shaar_pid = case.browser.pid
    with another_app_active(case, "corner") as other:
        frontmost = case.desktop.session()["frontmostPID"]
        case.check(
            "control: another app is frontmost before checking Secure Event Input",
            frontmost != shaar_pid,
            {"frontmostPID": frontmost, "shaarPID": shaar_pid, "otherPID": other.pid},
        )
        case.check(
            "switching to another app disables Secure Event Input",
            secure_off(case),
            case.desktop.secure_input(),
        )
    case.browser.bring_to_front()
    wait_until(lambda: case.desktop.session()["frontmostPID"] == shaar_pid, 5, 0.1)
    case.check(
        "app switch and back with field focused restores Secure Event Input",
        secure_on(case),
        case.desktop.secure_input(),
    )
    typed = time.monotonic()
    case.desktop.type("x")
    received = case.site.wait(PW_PAGE, "input", since=typed, timeout=5)
    case.check(
        "typed character arrives in password field after app switch",
        bool(received and received["data"].get("value") == "x"),
        received["data"] if received else "no input event received",
    )


def address_panel_and_back(case: Case) -> None:
    case.browser.open(f"/password-input.html?name={PW_PAGE}", PW_PAGE, "l")
    focus_password(case, PW_PAGE)
    if not secure_on(case):
        raise BrowserError("Secure Event Input was not enabled before opening address panel")
    case.desktop.key("l", "cmd")
    wait_for_control(case, "command-search")
    case.check("opening address panel disables Secure Event Input", secure_off(case))
    case.browser.close_address_field()
    case.check("address panel and back restores Secure Event Input", secure_on(case))


def extension_panel_password(case: Case) -> None:
    browser = case.browser
    browser.open(f"/titled.html?name={EXT_HOST}", EXT_HOST, "l")
    temp_root = Path(tempfile.mkdtemp(prefix="shaar-pw-ext-"))
    try:
        ext_folder = make_password_extension(temp_root)
        load_unpacked_extension_via_developer_settings(case, ext_folder)
        browser.bring_to_front()

        press(browser, "Extensions for ", "AXButton", prefix=True)
        press(browser, EXT_NAME)
        area = wait_until(lambda: extension_popup_area(browser), 10, 0.2)
        close_button = find(browser, f"Close {EXT_NAME} extension", "AXButton", timeout=10)
        if not area or not close_button:
            raise BrowserError(f"{EXT_NAME} extension panel did not open")

        field = wait_until(
            lambda: extension_password_field(extension_popup_area(browser) or {}),
            5,
            0.2,
        )
        if not field:
            raise BrowserError(f"#ext-pw password field not found in {EXT_NAME} extension panel")

        case.desktop.click(*center(field["frame"]))
        case.check(
            "password field in extension panel enables Secure Event Input",
            secure_on(case),
        )

        press(browser, f"Close {EXT_NAME} extension", "AXButton")
        wait_until(lambda: extension_popup_area(browser) is None, 5, 0.2)
        case.check(
            "closing extension panel disables Secure Event Input",
            secure_off(case),
        )
    finally:
        remove(temp_root)


def mini_window_password(case: Case) -> None:
    started = open_link(case, MINI_PW, "password-input.html")
    if not case.site.wait(MINI_PW, "load", since=started, timeout=20) or not wait_until(
            lambda: mini_windows(case), 10):
        raise BrowserError("Mini window did not open for password-input.html")
    time.sleep(0.5)
    focus_password(case, MINI_PW)
    case.check("password field in Mini window enables Secure Event Input", secure_on(case))
    close_mini_windows(case)


def tab_switch_and_back(case: Case) -> None:
    case.browser.open(f"/password-input.html?name={PW_PAGE}", PW_PAGE, "l")
    focus_password(case, PW_PAGE)
    if not secure_on(case):
        raise BrowserError("Secure Event Input was not enabled before tab switch")
    case.browser.open(f"/titled.html?name={OTHER_TAB}", OTHER_TAB)
    case.check("switching to another tab disables Secure Event Input", secure_off(case))
    case.desktop.key("[", "cmd+shift")
    case.check("tab switch and back restores Secure Event Input", secure_on(case))


CASES = {
    "click into password field": click_password,
    "app switch and back with field focused": app_switch_and_back,
    "address panel and back": address_panel_and_back,
    "password field in extension panel": extension_panel_password,
    "password field in Mini window": mini_window_password,
    "tab switch and back": tab_switch_and_back,
}


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in CASES.items()})
