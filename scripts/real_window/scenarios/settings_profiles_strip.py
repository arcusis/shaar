# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Real-window Settings > Profiles & Spaces strip under Always Show Scroll Bars.

Captures real macOS WindowServer screenshots (screencapture -l) of Settings > Profiles & Spaces
across light and dark appearance, 5 and 12 profiles, usual (860x640) and smallest (780x560)
window sizes, and real Hebrew app language (-AppleLanguages he) scrolled to the middle.
"""

from __future__ import annotations

import json
from pathlib import Path
import subprocess
import time
import uuid

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.session import open_settings
from steps import Case, run_cases, use_language


PROFILES = (
    ("Personal", "ocean", "house"),
    ("Work", "rose", "briefcase"),
    ("Studio", "forest", "paintpalette"),
    ("Research", "lavender", "book"),
    ("Finance", "ocean", "creditcard"),
    ("Travel", "forest", "airplane"),
    ("Reading", "lavender", "newspaper"),
    ("Design", "rose", "pencil.and.ruler"),
    ("Testing", "ocean", "hammer"),
    ("Archive", "forest", "tray.full"),
    ("Music", "lavender", "music.note"),
    ("Notes", "rose", "note.text"),
)

HEBREW_PROFILES = (
    ("אישי", "ocean", "house"),
    ("עבודה", "rose", "briefcase"),
    ("סטודיו", "forest", "paintpalette"),
    ("מחקר", "lavender", "book"),
    ("כספים", "ocean", "creditcard"),
    ("נסיעות", "forest", "airplane"),
    ("קריאה", "lavender", "newspaper"),
    ("עיצוב", "rose", "pencil.and.ruler"),
    ("בדיקות", "ocean", "hammer"),
    ("ארכיון", "forest", "tray.full"),
    ("מוזיקה", "lavender", "music.note"),
    ("פתקים", "rose", "note.text"),
)


def make_workspace(count: int, hebrew: bool = False) -> dict:
    source = HEBREW_PROFILES if hebrew else PROFILES
    items = source[:count]
    win_id = str(uuid.uuid4()).upper()
    profiles: list[dict] = []
    spaces: list[dict] = []
    for idx, (name, tint, symbol) in enumerate(items):
        pid = str(uuid.uuid4()).upper()
        sid = str(uuid.uuid4()).upper()
        profiles.append({"id": pid, "name": name, "tint": tint, "symbol": symbol})
        tabs: list[dict] = []
        selected_tab: str | None = None
        if idx == 0:
            tid = str(uuid.uuid4()).upper()
            tabs.append({"id": tid, "title": "about:blank", "url": "about:blank", "isPinned": False})
            selected_tab = tid
        space: dict = {
            "id": sid,
            "name": name,
            "tint": tint,
            "symbol": symbol,
            "profileID": pid,
            "tabs": tabs,
            "folders": [],
            "splits": [],
        }
        if selected_tab:
            space["selectedTabID"] = selected_tab
        spaces.append(space)

    catalog_spaces = [{**s, "tabs": []} for s in spaces]
    for space in catalog_spaces:
        space.pop("selectedTabID", None)

    return {
        "version": 2,
        "focusedWindowID": win_id,
        "windows": [
            {
                "id": win_id,
                "pins": [],
                "session": {
                    "version": 4,
                    "profiles": profiles,
                    "spaces": spaces,
                    "selectedSpaceID": spaces[0]["id"],
                    "favorites": [],
                    "favoritePages": [],
                    "closedTabs": [],
                },
            }
        ],
        "catalog": {
            "profiles": profiles,
            "spaces": catalog_spaces,
            "favorites": [],
        },
    }


def resize_front_window(pid: int, width: int, height: int) -> None:
    script = f"""
    tell application "System Events"
      tell (first process whose unix id is {pid})
        set frontmost to true
        set size of window 1 to {{{width}, {height}}}
      end tell
    end tell
    """
    subprocess.run(["osascript", "-e", script], check=True, timeout=15)
    time.sleep(0.8)


def settings_window_id(browser: Browser, expected_width: int, expected_height: int) -> int:
    windows = [w for w in browser.ordinary_windows()
               if w["frame"]["width"] >= 500 and w["frame"]["height"] >= 400]
    if not windows:
        raise BrowserError("No Settings window found")
    chosen = min(
        windows,
        key=lambda w: abs(w["frame"]["width"] - expected_width) + abs(w["frame"]["height"] - expected_height),
    )
    return int(chosen["id"])


def capture_settings_window(browser: Browser, path: Path, expected_width: int, expected_height: int) -> bool:
    path.parent.mkdir(parents=True, exist_ok=True)
    wid = settings_window_id(browser, expected_width, expected_height)
    subprocess.run(["screencapture", "-x", "-o", f"-l{wid}", str(path)], check=True, timeout=30)
    return path.is_file() and path.stat().st_size > 1000


def run_capture_session(
    case: Case,
    profile_count: int,
    appearance: str,
    language: str,
    shots: tuple[tuple[str, int, int, bool], ...],
) -> None:
    browser = case.browser
    if browser.running():
        browser.bring_to_front()
        if not browser.quit():
            browser.stop()
    browser.reset_profile()
    app_support = browser.data_directories()[0]
    app_support.mkdir(parents=True, exist_ok=True)
    workspace = make_workspace(profile_count, hebrew=(language == "he"))
    (app_support / "workspace.json").write_text(json.dumps(workspace), encoding="utf-8")

    bundle_id = browser.info["CFBundleIdentifier"]
    subprocess.run(["defaults", "write", bundle_id, "settingsAppearance", appearance], check=True)
    use_language(browser, language)
    browser.launch()
    try:
        open_settings(browser, "profiles")
        time.sleep(0.8)
        for filename, width, height, scroll_middle in shots:
            resize_front_window(browser.pid, width, height)
            if scroll_middle:
                fwd = wait_until(lambda: browser.element("settings.profiles.scrollForward"), 5)
                case.check(f"{filename}: forward scroll button present", bool(fwd))
                if fwd and "frame" in fwd:
                    browser.desktop.click(*center(fwd["frame"]))
                    time.sleep(0.8)
            out_path = case.evidence.path("settings profiles strip", filename)
            ok = capture_settings_window(browser, out_path, width, height)
            case.check(f"{filename}: captured real window", ok, str(out_path))
    finally:
        if browser.running():
            browser.bring_to_front()
            if not browser.quit():
                browser.stop()


def capture_all(case: Case) -> None:
    subprocess.run(["defaults", "write", "-g", "AppleShowScrollBars", "Always"], check=True)
    try:
        run_capture_session(case, 5, "light", "en", (
            ("4611-real-5-usual-light.png", 860, 640, False),
            ("4611-real-5-min-light.png", 780, 560, False),
        ))
        run_capture_session(case, 5, "dark", "en", (
            ("4611-real-5-usual-dark.png", 860, 640, False),
            ("4611-real-5-min-dark.png", 780, 560, False),
        ))
        run_capture_session(case, 12, "light", "en", (
            ("4611-real-12-usual-light.png", 860, 640, False),
            ("4611-real-12-min-light.png", 780, 560, False),
        ))
        run_capture_session(case, 12, "dark", "en", (
            ("4611-real-12-usual-dark.png", 860, 640, False),
            ("4611-real-12-min-dark.png", 780, 560, False),
        ))
        run_capture_session(case, 12, "light", "he", (
            ("4611-real-12-hebrew-middle-light.png", 860, 640, True),
        ))
        run_capture_session(case, 12, "dark", "he", (
            ("4611-real-12-hebrew-middle-dark.png", 860, 640, True),
        ))
    finally:
        subprocess.run(["defaults", "write", "-g", "AppleShowScrollBars", "WhenScrolling"], check=False)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"settings profiles strip": capture_all})
