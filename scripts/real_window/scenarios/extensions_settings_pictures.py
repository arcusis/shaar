# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Real-window captures and keyboard checks for Settings -> Extensions (Design C)."""

from __future__ import annotations

import json
from pathlib import Path
import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, remove, wait_until, walk
from evidence import Evidence
from scenarios.session import close_settings, find, open_settings, press, text_of
from steps import Case, go_to, run_cases, use_language, wait_for_new_window


FOLDER = Path.home() / "Shaar-PR4616-Extensions"
WINDOW = {"x": 120.0, "y": 80.0, "width": 780.0, "height": 560.0}
EXTENSION_NAMES = (
    "1Password", "AdGuard", "Bitwarden", "Dark Reader", "Grammarly",
    "Honey", "KeePassXC", "LastPass", "Loom", "MetaMask",
    "Momentum", "Notion Web Clipper", "Octotree", "Pocket", "Privacy Badger",
    "Raindrop.io", "React Developer Tools", "Refined GitHub", "Return YouTube Dislike", "SponsorBlock",
    "Stylus", "Tampermonkey", "Todoist", "uBlock Origin", "Vimium",
    "Wappalyzer", "Wayback Machine", "Web Developer", "Zotero Connector", "Zulip",
)


def make_unpacked_extensions() -> list[Path]:
    remove(FOLDER)
    FOLDER.mkdir(parents=True)
    paths: list[Path] = []
    for index, name in enumerate(EXTENSION_NAMES, start=1):
        folder = FOLDER / f"ext-{index:02d}"
        folder.mkdir()
        manifest = {
            "manifest_version": 3,
            "name": name,
            "version": "1.0.0",
            "description": f"Test extension {name}",
            "permissions": ["storage"],
        }
        (folder / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
        paths.append(folder)
    return paths


def set_dark_mode(enabled: bool) -> None:
    value = "true" if enabled else "false"
    subprocess.run(
        ["osascript", "-e", f'tell application "System Events" to tell appearance preferences to set dark mode to {value}'],
        check=True, timeout=15,
    )


def settings_window(browser: Browser) -> dict:
    """The Settings window, distinct from the main browser window."""
    def match() -> dict | None:
        windows = browser.windows()
        for item in windows:
            title = item.get("title") or ""
            if "Settings" in title or "הגדרות" in title:
                return item
        if len(windows) >= 2:
            return min(windows, key=lambda item: item["frame"]["width"] * item["frame"]["height"])
        return None

    found = wait_until(match, 15, 0.2)
    if not found:
        raise BrowserError("Settings window not found")
    return found


def place_settings_780x560(browser: Browser) -> dict:
    win = settings_window(browser)
    browser.desktop.place_window(browser.pid, win["frame"], WINDOW)
    time.sleep(0.8)
    return settings_window(browser)


def capture_settings_window(case: Case, name: str) -> Path:
    win = settings_window(case.browser)
    case.desktop.move(20, 20)
    time.sleep(0.6)
    target = case.path(f"{name}.png")
    target.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run(["screencapture", "-x", "-o", f"-l{win['id']}", target], check=True, timeout=30)
    case.check(f"{name} screenshot written", target.is_file() and target.stat().st_size > 1000, str(target))
    return target


def open_add_menu(browser: Browser) -> None:
    add_btn = find(browser, "settings.extensions.add", timeout=10)
    if not add_btn:
        raise BrowserError("Add Extensions menu button not found")
    browser.desktop.click(*center(add_btn["frame"]))
    time.sleep(0.4)


def enable_developer_mode(browser: Browser) -> None:
    open_add_menu(browser)
    if find(browser, "Load unpacked…", "AXMenuItem", timeout=1):
        browser.desktop.key("escape")
        time.sleep(0.2)
        return
    dev_item = find(browser, "Developer mode", "AXMenuItem", timeout=5)
    if not dev_item:
        raise BrowserError("Developer mode menu item not found in Add Extensions menu")
    browser.desktop.click(*center(dev_item["frame"]))
    time.sleep(0.6)


def bring_settings_front(browser: Browser) -> dict:
    browser.desktop.key("comma", "cmd")
    time.sleep(0.35)
    return settings_window(browser)


def accept_unpacked_consent(browser: Browser) -> None:
    consent = find(browser, "Add extension", "AXButton", timeout=10)
    if not consent:
        return
    if not consent.get("enabled"):
        ack = find(browser, "I understand and want to continue", timeout=3)
        if ack:
            browser.desktop.click(*center(ack["frame"]))
            time.sleep(0.2)
            consent = find(browser, "Add extension", "AXButton", timeout=5)
    if consent:
        browser.desktop.click(*center(consent["frame"]))
        wait_until(lambda: find(browser, "Add extension", "AXButton", timeout=0) is None, 10, 0.2)
        time.sleep(0.3)


def load_unpacked_folders(case: Case, folders: list[Path]) -> None:
    browser = case.browser
    for folder in folders:
        bring_settings_front(browser)
        open_add_menu(browser)
        load_item = find(browser, "Load unpacked…", "AXMenuItem", timeout=5)
        if not load_item:
            raise BrowserError(f"Load unpacked menu item missing before {folder.name}")
        before_count = len(browser.windows())
        wait_for_new_window(case, lambda item=load_item: browser.desktop.click(*center(item["frame"])))
        go_to(case, folder)
        time.sleep(0.25)
        case.desktop.key("return")
        wait_until(lambda: len(browser.windows()) <= before_count, 10, 0.2)
        accept_unpacked_consent(browser)
        time.sleep(0.25)
    bring_settings_front(browser)


def focused_description(browser: Browser) -> str:
    tree = browser.desktop.tree(browser.pid)
    for node in walk(tree):
        if node.get("focused"):
            role = node.get("role") or ""
            ident = node.get("identifier") or ""
            label = text_of(node)
            return f"{role}({ident or label})"
    return "none"


def verify_keyboard_and_sidebar(case: Case) -> None:
    browser = case.browser
    ext_list = find(browser, "settings.extensions.list", timeout=10)
    case.check("extensions list is visible", ext_list is not None)
    if ext_list:
        browser.desktop.click(*center(ext_list["frame"]))
        time.sleep(0.3)
        browser.desktop.type("da")
        time.sleep(0.6)
        dark_reader = find(browser, "Dark Reader", timeout=5)
        case.check("type-to-select chooses Dark Reader", dark_reader is not None)

    sidebar_item = find(browser, "settings.section.extensions", timeout=10)
    if sidebar_item:
        browser.desktop.click(*center(sidebar_item["frame"]))
        time.sleep(0.3)
        browser.desktop.key("down")
        time.sleep(0.5)
        left_extensions = wait_until(lambda: find(browser, "settings.extensions.list", timeout=0) is None, 5, 0.2)
        case.check("sidebar Down Arrow changes Settings page", bool(left_extensions))
        browser.desktop.key("up")
        time.sleep(0.5)
        back_to_extensions = find(browser, "settings.extensions.list", timeout=5)
        case.check("sidebar Up Arrow returns to Extensions", back_to_extensions is not None)

        browser.desktop.click(*center(sidebar_item["frame"]))
        time.sleep(0.3)
        tab_stops = [focused_description(browser)]
        for _ in range(10):
            browser.desktop.key("tab")
            time.sleep(0.2)
            tab_stops.append(focused_description(browser))
        case.save("keyboard-checks.json", {"tab_stops": tab_stops})

    toolbar_switch = find(browser, "settings.extensions.showInToolbar", timeout=5)
    if toolbar_switch:
        browser.desktop.click(*center(toolbar_switch["frame"]))
        time.sleep(0.4)
    capture_settings_window(case, "light-780x560-30ext-details-focus")


def capture_all(case: Case) -> None:
    browser = case.browser
    folders = make_unpacked_extensions()
    previous_scrollbars = subprocess.run(
        ["defaults", "read", "-g", "AppleShowScrollBars"], capture_output=True, text=True,
    )
    subprocess.run(["defaults", "write", "-g", "AppleShowScrollBars", "Always"], check=True)
    try:
        # Boot the Chromium profile first so Developer mode & loadUnpacked succeed.
        browser.open("/darkened.html?name=seed", "seed")
        time.sleep(2.0)

        open_settings(browser, "extensions")
        place_settings_780x560(browser)
        enable_developer_mode(browser)

        # 1 extension, Light mode, 780x560, Always scrollbars
        load_unpacked_folders(case, folders[:1])
        first_loaded = wait_until(
            lambda: find(browser, "settings.extensions.remove", timeout=0) is not None, 15, 0.3,
        )
        case.check("1Password loaded in Extensions list", bool(first_loaded))
        place_settings_780x560(browser)
        bring_settings_front(browser)
        capture_settings_window(case, "light-780x560-1ext-scrollbars")

        # 30 extensions, Light mode, 780x560, Always scrollbars
        load_unpacked_folders(case, folders[1:])
        # NSTableView virtualizes off-screen rows; verify a later visible row (Notion Web Clipper)
        # is present before taking the 30-extension scrolled-top capture.
        many_loaded = wait_until(
            lambda: find(browser, "Notion Web Clipper", timeout=0) is not None, 15, 0.3,
        )
        case.check("30 extensions loaded in Extensions list", bool(many_loaded))
        place_settings_780x560(browser)
        bring_settings_front(browser)
        capture_settings_window(case, "light-780x560-30ext-scrollbars")

        # Keyboard & sidebar checks + details focus capture
        verify_keyboard_and_sidebar(case)

        # Dark mode, 780x560, 30 extensions
        set_dark_mode(True)
        try:
            time.sleep(1.5)
            place_settings_780x560(browser)
            capture_settings_window(case, "dark-780x560-30ext")
        finally:
            set_dark_mode(False)
            time.sleep(1.0)

        # Real Hebrew (-AppleLanguages "(he)"), 780x560, 30 extensions
        close_settings(browser)
        browser.quit()
        use_language(browser, "he")
        browser.launch()
        browser.open("/darkened.html?name=he-seed", "he-seed")
        time.sleep(2.0)
        open_settings(browser, "extensions")
        wait_until(lambda: find(browser, "1Password", timeout=0) is not None, 15, 0.3)
        place_settings_780x560(browser)
        capture_settings_window(case, "he-rtl-780x560-30ext")
    finally:
        if previous_scrollbars.returncode == 0 and previous_scrollbars.stdout.strip():
            subprocess.run(
                ["defaults", "write", "-g", "AppleShowScrollBars", previous_scrollbars.stdout.strip()],
                check=False,
            )
        else:
            subprocess.run(["defaults", "delete", "-g", "AppleShowScrollBars"], check=False)
        remove(FOLDER)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"extensions settings pictures": capture_all})
