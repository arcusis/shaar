# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Verify Sources > Workspace > Add folder and Overrides > Select folder reach the native permission sheet (#1597)."""

from __future__ import annotations

from pathlib import Path
import time

from browser import Browser, BrowserError
from desktop import center, remove, wait_until
from evidence import Evidence
from scenarios.devtools_network_rules import ALLOW_BUTTON, find_control, has_frame, node_texts
from scenarios.session import press_key
from steps import Case, app_nodes, go_to, run_cases, with_new_profile


WORKSPACE_DIR = Path.home() / "Shaar-devtools-workspace-proof"
OVERRIDES_DIR = Path.home() / "Shaar-devtools-overrides-proof"
SHEET_TITLE = "Let DevTools edit files?"


def open_sources_tab(case: Case) -> None:
    press_key(case.browser, "i", "cmd+alt")
    time.sleep(2.5)
    case.desktop.key("p", "cmd+shift")
    time.sleep(0.6)
    case.desktop.type("Show Sources")
    time.sleep(0.4)
    case.desktop.key("return")
    time.sleep(1.0)


def open_sources_subtab(case: Case, command: str) -> None:
    case.desktop.key("p", "cmd+shift")
    time.sleep(0.6)
    case.desktop.type(command)
    time.sleep(0.4)
    case.desktop.key("return")
    time.sleep(1.0)


def pick_folder_and_confirm(case: Case, folder: Path, label: str) -> bool:
    def chooser_ready() -> dict | None:
        nodes = app_nodes(case)
        return (
            find_control(nodes, "Select", roles=("AXButton",))
            or find_control(nodes, "Open", roles=("AXButton",))
        )
    if not wait_until(chooser_ready, 10, 0.25):
        case.look(f"{label}-chooser-missing")
        raise BrowserError(f"{label}: folder chooser did not appear")
    go_to(case, folder)
    case.desktop.key("return")

    def allow_sheet() -> tuple[dict, bool] | None:
        nodes = app_nodes(case)
        allow = find_control(nodes, ALLOW_BUTTON, roles=("AXButton",))
        if not allow:
            return None
        has_title = any(
            SHEET_TITLE in text for node in nodes for text in node_texts(node)
        )
        return (allow, has_title)

    found = wait_until(allow_sheet, 12, 0.3)
    case.look(f"{label}-permission-sheet")
    if not found:
        return False
    allow_btn, has_title = found
    case.check(f"{label}: permission sheet shows Let DevTools edit files?", has_title)
    case.desktop.click(*center(allow_btn["frame"]))
    time.sleep(1.0)
    return True


def find_button_containing(nodes: list[dict], needle: str) -> dict | None:
    lower = needle.lower()
    for node in nodes:
        if node.get("role") != "AXButton" or not has_frame(node):
            continue
        if any(lower in t.lower() for t in node_texts(node)):
            return node
    return None


def workspace_and_overrides_sheets(case: Case) -> None:
    remove(WORKSPACE_DIR)
    remove(OVERRIDES_DIR)
    WORKSPACE_DIR.mkdir(parents=True, exist_ok=True)
    OVERRIDES_DIR.mkdir(parents=True, exist_ok=True)
    (WORKSPACE_DIR / "index.js").write_text("console.log(1);\n", encoding="utf-8")

    case.browser.open("/plain.html?name=sources-folders", "sources-folders", "l")
    open_sources_tab(case)

    # 1. Sources > Workspace > Add folder
    open_sources_subtab(case, "Show Filesystem")
    add_btn = wait_until(
        lambda: find_button_containing(app_nodes(case), "Add folder"), 8, 0.3
    )
    if not add_btn:
        # Fallback: click Workspace tab directly in Sources navigator
        ws_tab = find_control(app_nodes(case), "Workspace", roles=("AXRadioButton", "AXTab"))
        if ws_tab:
            case.desktop.click(*center(ws_tab["frame"]))
            time.sleep(0.5)
            add_btn = wait_until(
                lambda: find_button_containing(app_nodes(case), "Add folder"), 8, 0.3
            )
    case.look("workspace-pane")
    if not case.check("Sources > Workspace shows Add folder button", add_btn is not None):
        return
    case.desktop.click(*center(add_btn["frame"]))
    ws_ok = pick_folder_and_confirm(case, WORKSPACE_DIR, "workspace")
    case.check("Sources > Workspace > Add folder reaches Allow permission sheet", ws_ok)

    # 2. Sources > Overrides > Select folder for overrides
    open_sources_subtab(case, "Show Overrides")
    ov_btn = wait_until(
        lambda: find_button_containing(app_nodes(case), "Select folder for overrides"), 8, 0.3
    )
    if not ov_btn:
        ov_tab = find_control(app_nodes(case), "Overrides", roles=("AXRadioButton", "AXTab"))
        if ov_tab:
            case.desktop.click(*center(ov_tab["frame"]))
            time.sleep(0.5)
            ov_btn = wait_until(
                lambda: find_button_containing(app_nodes(case), "Select folder for overrides"), 8, 0.3
            )
    case.look("overrides-pane")
    if not case.check("Sources > Overrides shows Select folder for overrides button", ov_btn is not None):
        return
    case.desktop.click(*center(ov_btn["frame"]))
    ov_ok = pick_folder_and_confirm(case, OVERRIDES_DIR, "overrides")
    case.check("Sources > Overrides > Select folder reaches Allow permission sheet", ov_ok)


def run(browser: Browser, evidence: Evidence) -> None:
    try:
        run_cases(
            browser,
            evidence,
            {"DevTools Sources Workspace and Overrides permission sheets": with_new_profile(workspace_and_overrides_sheets)},
        )
    finally:
        remove(WORKSPACE_DIR)
        remove(OVERRIDES_DIR)
