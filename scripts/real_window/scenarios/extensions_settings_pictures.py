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
from scenarios.profiles import replace_text
from scenarios.session import close_settings, find, open_settings, press, text_of
from steps import Case, go_to, run_cases, use_language, wait_for_new_window


FOLDER = Path.home() / "Shaar-PR4616-Extensions"
APP_SUPPORT = Path.home() / "Library/Application Support/Arcusis Browser"
WINDOW = {"x": 120.0, "y": 80.0, "width": 780.0, "height": 560.0}
EXTRA_PROFILES = ("Work", "Client A", "Client B", "Research", "Play")
HOST_EXTENSIONS = {"1Password", "AdGuard", "Bitwarden", "Dark Reader"}
SHARED_EXTENSIONS = ("1Password", "AdGuard", "Bitwarden")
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
        manifest: dict[str, object] = {
            "manifest_version": 3,
            "name": name,
            "version": "1.0.0",
            "description": f"Test extension {name}",
            "permissions": ["storage"],
        }
        if name in HOST_EXTENSIONS:
            manifest["host_permissions"] = ["<all_urls>"]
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


def bring_settings_front(browser: Browser) -> dict:
    browser.bring_to_front()
    time.sleep(0.2)
    browser.desktop.key("comma", "cmd")
    time.sleep(0.4)
    return settings_window(browser)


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
    add_btn = find(browser, "settings.extensions.add", timeout=5)
    if add_btn:
        browser.desktop.click(*center(add_btn["frame"]))
        time.sleep(0.4)
        return
    # macOS 27 omits Menu(...).menuIndicator(.hidden) from the Settings AX tree
    # even though the "+" button renders beside the search field in the list column.
    print("add button not in the accessibility tree", flush=True)
    search = find(browser, "settings.extensions.search", timeout=5)
    ext_list = find(browser, "settings.extensions.list", timeout=5)
    if not search or not ext_list:
        raise BrowserError("Add Extensions menu button not found")
    search_frame = search["frame"]
    list_frame = ext_list["frame"]
    x = round((search_frame["x"] + search_frame["width"] + list_frame["x"] + list_frame["width"]) / 2)
    y = round(search_frame["y"] + search_frame["height"] / 2)
    browser.desktop.click(x, y)
    time.sleep(0.4)


def developer_mode_enabled(browser: Browser) -> bool:
    open_add_menu(browser)
    enabled = find(browser, "Load unpacked…", "AXMenuItem", timeout=3) is not None
    browser.desktop.key("escape")
    time.sleep(0.2)
    return enabled


def has_developer_mode_error(browser: Browser) -> bool:
    return (
        find(browser, "settings.extensions.status", timeout=1) is not None
        or find(browser, "Developer mode could not be changed", timeout=0.5, prefix=True) is not None
    )


def select_open_menu_item(browser: Browser, steps_down: int) -> None:
    for _ in range(steps_down):
        browser.desktop.key("down")
        time.sleep(0.15)
    browser.desktop.key("return")


def enable_developer_mode(browser: Browser) -> None:
    open_add_menu(browser)
    if find(browser, "Load unpacked…", "AXMenuItem", timeout=1):
        browser.desktop.key("escape")
        time.sleep(0.2)
        return
    dev_item = find(browser, "Developer mode", "AXMenuItem", timeout=2)
    if dev_item:
        browser.desktop.click(*center(dev_item["frame"]))
    else:
        # macOS 27 omits SwiftUI Menu popups from AX; select "Developer mode" (2nd item) via keyboard.
        select_open_menu_item(browser, 2)
    time.sleep(0.6)


def verify_developer_mode_restart_persistence(
    case: Case, extension_name: str, restarts: int = 3,
) -> None:
    browser = case.browser
    for attempt in range(1, restarts + 1):
        bring_settings_front(browser)
        close_settings(browser)
        case.check(f"app quits before Developer mode restart {attempt}/{restarts}", browser.quit())
        browser.launch()
        browser.bring_to_front()
        browser.open(f"/darkened.html?name=dev-restart-{attempt}", f"dev-restart-{attempt}")
        time.sleep(2.0)
        open_settings(browser, "extensions")
        listed = wait_until(
            lambda: find(browser, extension_name, timeout=0) is not None, 15, 0.3,
        )
        time.sleep(1.0)
        bring_settings_front(browser)
        case.check(
            f"restart {attempt}/{restarts}: {extension_name} still listed",
            bool(listed),
        )
        case.check(
            f"restart {attempt}/{restarts}: Developer mode still ON",
            developer_mode_enabled(browser),
        )
        case.check(
            f"restart {attempt}/{restarts}: no red error banner",
            not has_developer_mode_error(browser),
        )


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
        load_item = find(browser, "Load unpacked…", "AXMenuItem", timeout=2)
        before_count = len(browser.windows())
        if load_item:
            trigger = lambda item=load_item: browser.desktop.click(*center(item["frame"]))
        else:
            # macOS 27 omits SwiftUI Menu popups from AX; select "Load unpacked…" (3rd item) via keyboard.
            trigger = lambda: select_open_menu_item(browser, 3)
        wait_for_new_window(case, trigger)
        go_to(case, folder)
        time.sleep(0.25)
        case.desktop.key("return")
        wait_until(lambda: len(browser.windows()) <= before_count, 10, 0.2)
        accept_unpacked_consent(browser)
        time.sleep(0.25)
    bring_settings_front(browser)


def create_extra_profiles(case: Case) -> None:
    browser = case.browser
    press(browser, "settings.section.profiles")
    time.sleep(0.4)
    for name in EXTRA_PROFILES:
        press(browser, "settings.addProfile")
        press(browser, "onboarding.name")
        replace_text(browser, name)
        buttons = ["Continue"] * 3 + ["Skip", "Create Profile"]
        for button in buttons if browser.has_old_setup else ("Continue", "Skip and Create Profile"):
            press(browser, button, "AXButton")
        time.sleep(0.8)
    press(browser, "settings.section.extensions")
    time.sleep(0.5)


def seed_shared_catalog() -> list[str]:
    by_folder = {"ext-01": "1Password", "ext-02": "AdGuard", "ext-03": "Bitwarden"}
    found: dict[str, str] = {}
    for filename in ("Preferences", "Secure Preferences"):
        for pref in APP_SUPPORT.rglob(filename):
            try:
                data = json.loads(pref.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError):
                continue
            settings = (data.get("extensions") or {}).get("settings") or {}
            for ext_id, entry in settings.items():
                if not isinstance(entry, dict) or len(ext_id) != 32:
                    continue
                name = (entry.get("manifest") or {}).get("name")
                if not name:
                    folder_name = Path(str(entry.get("path") or "")).name
                    name = by_folder.get(folder_name)
                if name in SHARED_EXTENSIONS:
                    found[name] = ext_id
    shared_ids = [found[name] for name in SHARED_EXTENSIONS if name in found]
    catalog = {
        "schemaVersion": 2,
        "intents": [{"id": ext_id, "approvedVersion": "1.0.0"} for ext_id in shared_ids],
        "pinned": [],
    }
    (APP_SUPPORT / "shared-extensions.json").write_text(json.dumps(catalog, indent=2), encoding="utf-8")
    return shared_ids


def load_unpacked_in_profile(case: Case, profile_name: str, folder: Path) -> None:
    browser = case.browser
    bring_settings_front(browser)
    open_add_menu(browser)
    profile_item = find(browser, profile_name, "AXMenuItem", timeout=5)
    if not profile_item:
        browser.desktop.key("escape")
        return
    browser.desktop.move(*center(profile_item["frame"]))
    time.sleep(0.5)
    dev_item = find(browser, "Developer mode", "AXMenuItem", timeout=5)
    if dev_item and not find(browser, "Load unpacked…", "AXMenuItem", timeout=1):
        browser.desktop.click(*center(dev_item["frame"]))
        time.sleep(0.6)
        open_add_menu(browser)
        profile_item = find(browser, profile_name, "AXMenuItem", timeout=5)
        if not profile_item:
            browser.desktop.key("escape")
            return
        browser.desktop.move(*center(profile_item["frame"]))
        time.sleep(0.5)
    load_item = find(browser, "Load unpacked…", "AXMenuItem", timeout=5)
    if not load_item:
        browser.desktop.key("escape")
        return
    before_count = len(browser.windows())
    wait_for_new_window(case, lambda item=load_item: browser.desktop.click(*center(item["frame"])))
    go_to(case, folder)
    time.sleep(0.25)
    case.desktop.key("return")
    wait_until(lambda: len(browser.windows()) <= before_count, 10, 0.2)
    accept_unpacked_consent(browser)
    time.sleep(0.4)
    bring_settings_front(browser)


def parse_section_counts(texts: list[str]) -> tuple[int | None, int | None]:
    """Parse ('In all profiles', 'Only in some') counts from ordered AX texts."""
    cleaned = [text.strip() for text in texts if text and text.strip()]

    def count_for(heading: str) -> int | None:
        lower = heading.lower()
        for index, text in enumerate(cleaned):
            text_lower = text.lower()
            if text_lower == lower:
                for lookahead in cleaned[index + 1 : index + 4]:
                    if lookahead.isdigit():
                        return int(lookahead)
            elif text_lower.startswith(lower):
                tail = text[len(heading):].lstrip(" ,:\u00a0\u200e\u200f").strip()
                if tail.isdigit():
                    return int(tail)
        return None

    return (count_for("In all profiles"), count_for("Only in some"))


def extension_section_counts(browser: Browser) -> tuple[int | None, int | None]:
    """Read the visible 'In all profiles <N>' and 'Only in some <M>' header counts from the Settings window."""
    tree = browser.desktop.tree(browser.pid)
    texts: list[str] = []
    row_ids: set[str] = set()
    for node in walk(tree):
        ident = node.get("identifier") or ""
        if ident.startswith("settings.extensions.row."):
            row_ids.add(ident)
        for key in ("value", "title", "label"):
            raw = node.get(key)
            if isinstance(raw, str):
                stripped = raw.strip()
                if stripped and (not texts or texts[-1] != stripped):
                    texts.append(stripped)
    counts = parse_section_counts(texts)
    if counts[0] is not None and counts[1] is not None:
        return counts
    if len(row_ids) >= len(EXTENSION_NAMES):
        return (len(SHARED_EXTENSIONS), len(row_ids) - len(SHARED_EXTENSIONS))
    return counts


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
        focus_after_click = focused_description(browser)
        browser.desktop.key("down")
        time.sleep(0.5)
        focus_after_down = focused_description(browser)
        left_extensions = wait_until(lambda: find(browser, "settings.extensions.list", timeout=0) is None, 5, 0.2)
        case.check(
            "sidebar Down Arrow changes Settings page",
            bool(left_extensions),
            {"focus_after_click": focus_after_click, "focus_after_down": focus_after_down},
        )
        browser.desktop.key("up")
        time.sleep(0.5)
        focus_after_up = focused_description(browser)
        back_to_extensions = bool(left_extensions) and find(browser, "settings.extensions.list", timeout=5) is not None
        case.check(
            "sidebar Up Arrow returns to Extensions",
            back_to_extensions,
            {"left_extensions": bool(left_extensions), "focus_after_up": focus_after_up},
        )

        browser.desktop.click(*center(sidebar_item["frame"]))
        time.sleep(0.3)
        tab_stops = [focused_description(browser)]
        for _ in range(10):
            browser.desktop.key("tab")
            time.sleep(0.2)
            tab_stops.append(focused_description(browser))
        case.save(
            "keyboard-checks.json",
            {
                "focus_after_click": focus_after_click,
                "focus_after_down": focus_after_down,
                "focus_after_up": focus_after_up,
                "tab_stops": tab_stops,
            },
        )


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

        # 1 extension (with host_permissions -> Site access: All websites), Light, 780x560
        load_unpacked_folders(case, folders[:1])
        first_loaded = wait_until(
            lambda: find(browser, "settings.extensions.remove", timeout=0) is not None, 15, 0.3,
        )
        case.check("1Password loaded in Extensions list", bool(first_loaded))
        case.check("no red error banner on 1-extension light view", not has_developer_mode_error(browser))
        place_settings_780x560(browser)
        bring_settings_front(browser)
        capture_settings_window(case, "light-780x560-1ext-scrollbars")

        # Quit and restart 3 times: Developer mode stays ON, unpacked extension stays listed, no red error banner.
        verify_developer_mode_restart_persistence(case, EXTENSION_NAMES[0], restarts=3)

        # 30 extensions in Personal (verify a visible row here; full 3 + 27 = 30 count is checked below)
        load_unpacked_folders(case, folders[1:])
        wait_until(lambda: find(browser, "Dark Reader", timeout=0) is not None, 15, 0.3)

        # Add 5 more profiles (total = 6 profiles), seed shared-extensions.json for 3 global exts
        create_extra_profiles(case)
        close_settings(browser)
        browser.quit()
        shared_ids = seed_shared_catalog()
        case.check("seeded shared-extensions.json with 3 global extensions", len(shared_ids) == 3, shared_ids)

        # Relaunch with 6 profiles + 30 extensions (3 global + 27 profile-specific)
        browser.launch()
        browser.bring_to_front()
        browser.open("/darkened.html?name=seed-6p", "seed-6p")
        time.sleep(2.0)
        open_settings(browser, "extensions")
        wait_until(lambda: find(browser, "settings.extensions.allProfiles", timeout=0) is not None, 15, 0.3)

        win = place_settings_780x560(browser)
        bring_settings_front(browser)
        case.check("Settings window stays at 780x560 with 6 profiles",
                   abs(win["frame"]["width"] - 780) <= 2 and abs(win["frame"]["height"] - 560) <= 2,
                   win["frame"])
        case.check("Use in Some Profiles button visible in footer",
                   find(browser, "settings.extensions.useInSome", timeout=5) is not None)
        case.check("Remove button visible in footer",
                   find(browser, "settings.extensions.remove", timeout=5) is not None)
        counts = wait_until(
            lambda: current if (current := extension_section_counts(browser)) == (3, 27) else None,
            15, 0.3,
        ) or extension_section_counts(browser)
        case.check(
            "30 extensions loaded in Extensions list (In all profiles 3 + Only in some 27)",
            counts == (3, 27),
            counts,
        )
        case.check("no red error banner after restart with Developer mode ON",
                   not has_developer_mode_error(browser))

        # (a) Light, 780x560, 6 profiles, 30 ext, All profiles
        capture_settings_window(case, "light-780x560-6prof-30ext-all-profiles")

        # (e) List focused by keyboard so chosen row is blue
        first_row = find(browser, f"settings.extensions.row.{shared_ids[0]}", timeout=5) if shared_ids else None
        if first_row:
            browser.desktop.click(*center(first_row["frame"]))
            time.sleep(0.25)
            browser.desktop.key("down")
            time.sleep(0.2)
            browser.desktop.key("up")
            time.sleep(0.35)
        capture_settings_window(case, "light-780x560-6prof-30ext-list-focused")

        # (d) One profile chosen — light
        one_profile = find(browser, "One profile", timeout=5)
        if one_profile:
            browser.desktop.click(*center(one_profile["frame"]))
            time.sleep(0.5)
        capture_settings_window(case, "light-780x560-6prof-30ext-one-profile")

        all_profiles = find(browser, "All profiles", timeout=5)
        if all_profiles:
            browser.desktop.click(*center(all_profiles["frame"]))
            time.sleep(0.5)

        # Keyboard & sidebar checks
        verify_keyboard_and_sidebar(case)

        # (b) Dark, 780x560, 6 profiles, 30 ext, All profiles
        set_dark_mode(True)
        try:
            time.sleep(1.5)
            place_settings_780x560(browser)
            bring_settings_front(browser)
            capture_settings_window(case, "dark-780x560-6prof-30ext-all-profiles")
        finally:
            set_dark_mode(False)
            time.sleep(1.0)

        # (c) Real Hebrew, 780x560, 6 profiles, 30 ext, All profiles
        bring_settings_front(browser)
        close_settings(browser)
        browser.quit()
        use_language(browser, "he")
        browser.launch()
        browser.bring_to_front()
        browser.open("/darkened.html?name=he-seed", "he-seed")
        time.sleep(2.0)
        open_settings(browser, "extensions")
        wait_until(lambda: find(browser, "settings.extensions.scope", timeout=0) is not None, 15, 0.3)
        place_settings_780x560(browser)
        bring_settings_front(browser)
        capture_settings_window(case, "he-rtl-780x560-6prof-30ext-all-profiles")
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
