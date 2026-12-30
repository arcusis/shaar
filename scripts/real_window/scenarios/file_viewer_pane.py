# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Real-window scenario for the Library File Viewer Pane (#4612).

Exercises opening FileViewerPaneHostView side-by-side from Library > Downloads,
pressing Cmd+F inside the preview pane, dark mode, narrow-window collapse and
restore, and Hebrew RTL layout.
"""

from __future__ import annotations

from pathlib import Path
import subprocess
import time

from browser import Browser
from desktop import center, remove, wait_until, walk
from evidence import Evidence
from scenarios.install_notice import start_in_hebrew
from steps import Case, run_cases, wait_for_file


DOWNLOADS = Path.home() / "Downloads"


def set_dark_mode(enabled: bool) -> None:
    value = "true" if enabled else "false"
    subprocess.run(
        [
            "osascript",
            "-e",
            f'tell application "System Events" to tell appearance preferences to set dark mode to {value}',
        ],
        check=False,
        capture_output=True,
    )
    time.sleep(1.0)


def open_library_drawer(case: Case) -> None:
    button = next(
        node
        for node in case.browser.elements("sidebar-space-footer")
        if node.get("label") in ("Downloads", "הורדות", "Library", "ספרייה")
    )
    case.desktop.click(*center(button["frame"]))
    time.sleep(2.0)


def library_row(case: Case, name: str) -> tuple[float, float] | None:
    node = next(
        (
            n
            for n in walk(case.desktop.tree(case.browser.pid))
            if n.get("value") == name and "frame" in n
        ),
        None,
    )
    return center(node["frame"]) if node else None


def file_viewer_pane_node(case: Case) -> dict | None:
    return next(
        (
            n
            for n in walk(case.desktop.tree(case.browser.pid))
            if n.get("label") in ("File viewer", "מציג קבצים") and "frame" in n
        ),
        None,
    )


def library_pane_and_rtl(case: Case) -> None:
    dl_name = "harbour notes.txt"
    remove(DOWNLOADS / dl_name)
    case.browser.open("/downloads.html?name=viewer-dl", "viewer-dl")
    case.browser.click_page("viewer-dl", "first")
    wait_for_file(DOWNLOADS / dl_name, 15)
    time.sleep(1.5)

    # 1. Open Library > Downloads drawer and single-click the downloaded file to open FileViewerPaneHostView
    open_library_drawer(case)
    row = wait_until(lambda: library_row(case, dl_name), 10, 0.5)
    case.check("Library Downloads lists downloaded file", bool(row), dl_name)
    if row:
        case.desktop.click(*row)
        time.sleep(1.5)
    pane = wait_until(lambda: file_viewer_pane_node(case), 10, 0.5)
    case.shoot("pane-side-by-side-light")
    case.check("FileViewerPaneHostView opens side-by-side beside the page", bool(pane))

    # 2. Click inside the preview pane and press Cmd+F -> pane stays open and shows find notice
    if pane:
        case.desktop.click(*center(pane["frame"]))
        time.sleep(0.5)
        case.desktop.key("f", "cmd")
        time.sleep(1.0)
        case.shoot("pane-after-cmd-f")
        still_open = file_viewer_pane_node(case)
        case.check("Cmd+F inside FileViewerPane keeps the preview open", bool(still_open))

    # 3. Dark mode capture with FileViewerPaneHostView open side-by-side
    try:
        set_dark_mode(True)
        case.shoot("pane-side-by-side-dark")
    finally:
        set_dark_mode(False)

    # 4. Narrow window closes pane cleanly and restores wide
    windows = case.browser.windows()
    if windows:
        frame = windows[0]["frame"]
        narrow = {"x": frame["x"], "y": frame["y"], "width": 640, "height": frame["height"]}
        case.desktop.place_window(case.browser.pid, frame, narrow)
        time.sleep(1.0)
        case.shoot("narrow-window")
        current = case.browser.windows()[0]["frame"]
        wide = {
            "x": current["x"],
            "y": current["y"],
            "width": max(1280, frame["width"]),
            "height": frame["height"],
        }
        case.desktop.place_window(case.browser.pid, current, wide)
        time.sleep(1.0)

    # 5. Real Hebrew RTL capture with FileViewerPaneHostView open side-by-side
    start_in_hebrew(case)
    time.sleep(2.0)
    open_library_drawer(case)
    he_row = wait_until(lambda: library_row(case, dl_name), 10, 0.5)
    if he_row:
        case.desktop.click(*he_row)
        time.sleep(1.5)
    he_pane = wait_until(lambda: file_viewer_pane_node(case), 10, 0.5)
    case.shoot("pane-side-by-side-hebrew-rtl")
    case.check("Hebrew RTL FileViewerPaneHostView opens side-by-side", bool(he_pane))
    remove(DOWNLOADS / dl_name)


def run(browser: Browser, evidence: Evidence) -> None:
    try:
        run_cases(
            browser,
            evidence,
            {
                "library-pane-and-rtl": library_pane_and_rtl,
            },
        )
    finally:
        set_dark_mode(False)
