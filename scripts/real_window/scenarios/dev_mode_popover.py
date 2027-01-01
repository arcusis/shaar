# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Dev Mode popover (normal, active simulation, dark, Hebrew) and unpacked extension reload in Settings."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import subprocess
import time

from browser import Browser, BrowserError
from desktop import center, remove, wait_until, walk
from evidence import Evidence
from scenarios.private_settings import SECTION, open_settings, settings_window, window_texts
from site_controls import body, entry, inside, panel, scroll_to, shown_panel
from steps import Case, app_nodes, go_to, run_cases, wait_for_control, wait_for_new_window, with_new_profile
from tabs import open_page, quit_app


PAGE = "dev-mode"
PATH = f"/titled.html?name={PAGE}"
DEV_BUTTON = "browser.developmentMode"
SHARE_BUTTON = "browser.chrome.share"
SMALL_WINDOW = {"width": 760, "height": 520}
SHOWN_AT_THE_LOWER_EDGE = 100
EXT_FOLDER = Path.home() / "Shaar unpacked dev ext"


def write_manifest(version: str) -> None:
    EXT_FOLDER.mkdir(parents=True, exist_ok=True)
    manifest = {"manifest_version": 3, "name": "Acme Dev Helper", "version": version}
    (EXT_FOLDER / "manifest.json").write_text(json.dumps(manifest), encoding="utf-8")


def extension_id_for_folder(folder: Path) -> str:
    canonical = str(folder.resolve())
    digest = hashlib.sha256(canonical.encode("utf-8")).digest()[:16]
    return "".join(chr(97 + (byte >> 4)) + chr(97 + (byte & 0x0F)) for byte in digest)


def open_dev_popover(case: Case) -> dict:
    wait_for_control(case, DEV_BUTTON)
    case.browser.click_control(DEV_BUTTON)
    if not wait_until(lambda: panel(case), 8):
        raise BrowserError("The Dev Mode button did not open its popover")
    time.sleep(0.8)
    node = panel(case)
    if not node:
        raise BrowserError("The Dev Mode popover closed immediately")
    return node


def settings_node(case: Case, text: str) -> dict | None:
    window = settings_window(case)
    if not window:
        return None
    tree = case.desktop.tree(case.browser.pid)
    ax_win = next((child for child in tree.get("children", [])
                   if child.get("role") == "AXWindow" and child.get("title") == "Settings"), None)
    if not ax_win:
        return None
    return next((node for node in walk(ax_win) if "frame" in node
                 and text in (node.get("identifier"), node.get("label"), node.get("title"))), None)


def click_settings(case: Case, text: str) -> None:
    node = wait_until(lambda: settings_node(case, text), 8)
    if not node:
        raise BrowserError(f"Settings has no {text!r}")
    case.desktop.click(*center(node["frame"]))
    time.sleep(0.5)


def scroll_settings_down(case: Case) -> None:
    window = settings_window(case)
    if not window:
        return
    frame = window["frame"]
    point = (frame["x"] + frame["width"] * 0.65, frame["y"] + frame["height"] * 0.5)
    case.desktop.scroll(*point, -900)
    time.sleep(0.6)


def accept_install_consent(case: Case) -> None:
    confirm = wait_until(
        lambda: next((node for node in app_nodes(case) if node.get("role") == "AXCheckBox"
                      and "frame" in node
                      and "I understand" in str(node.get("label") or node.get("title") or "")), None),
        3,
    )
    if confirm:
        case.desktop.click(*center(confirm["frame"]))
        time.sleep(0.4)
    button = wait_until(
        lambda: next((node for node in app_nodes(case) if node.get("role") == "AXButton"
                      and "frame" in node and node.get("enabled")
                      and node.get("label") == "Add extension"), None),
        10,
    )
    if button:
        case.desktop.click(*center(button["frame"]))
        time.sleep(1.5)


def check_balanced_margins(case: Case, node: dict) -> bool:
    area = body(node)
    rows = [item["frame"] for item in walk(node)
            if item.get("role") == "AXButton" and "frame" in item and item["frame"]["width"] >= 200]
    if not case.check("Dev Mode has a full-width action row", rows):
        return False
    row = max(rows, key=lambda frame: frame["width"])
    left = row["x"] - area["x"]
    right = (area["x"] + area["width"]) - (row["x"] + row["width"])
    case.check("popover left and right margins match within 1pt",
               abs(left - right) <= 1,
               {"left": left, "right": right, "row": row, "body": area})
    return True


def normal_and_active_simulation(case: Case) -> None:
    open_page(case, PATH, PAGE, "l")
    node = open_dev_popover(case)
    case.look("popover-normal")
    if not check_balanced_margins(case, node):
        return
    toggle, _ = entry(node, "Disable cache", "AXCheckBox")
    case.desktop.click(*center(toggle))
    time.sleep(0.8)
    case.look("popover-active-simulation")
    button = wait_for_control(case, DEV_BUTTON)
    case.check("active simulation marks Dev Mode toolbar button",
               button.get("value") == "Simulations active", button)


def dark_mode_popover(case: Case) -> None:
    quit_app(case)
    subprocess.run(["defaults", "write", case.browser.info["CFBundleIdentifier"],
                    "settingsAppearance", "dark"], check=True)
    case.browser.launch()
    open_page(case, PATH, PAGE)
    open_dev_popover(case)
    case.look("popover-dark")


def hebrew_popover(case: Case) -> None:
    quit_app(case)
    subprocess.run(["defaults", "write", case.browser.info["CFBundleIdentifier"],
                    "BrowserLanguage.selection", "he"], check=True)
    case.browser.launch()
    open_page(case, PATH, PAGE)
    node = open_dev_popover(case)
    case.look("popover-hebrew")
    check_balanced_margins(case, node)


def settings_unpacked_reload(case: Case) -> None:
    remove(EXT_FOLDER)
    write_manifest("0.4.2")
    ext_id = extension_id_for_folder(EXT_FOLDER)
    try:
        open_page(case, PATH, PAGE, "l")
        open_settings(case)
        click_settings(case, f"{SECTION}developer")
        scroll_settings_down(case)
        click_settings(case, "settings.extensions.developerMode")
        wait_until(lambda: settings_node(case, "settings.extensions.loadUnpacked"), 8)
        wait_for_new_window(case, lambda: click_settings(case, "settings.extensions.loadUnpacked"))
        go_to(case, EXT_FOLDER)
        time.sleep(0.5)
        case.desktop.key("return")
        accept_install_consent(case)
        open_settings(case)
        scroll_settings_down(case)
        loaded = wait_until(lambda: "Acme Dev Helper" in window_texts(case, "Settings")
                            and "0.4.2" in window_texts(case, "Settings"), 12)
        case.look("settings-unpacked-v042")
        case.check("unpacked extension v0.4.2 is shown", loaded)
        controls = case.check("Reload, Open, and Remove buttons are shown",
                   bool(settings_node(case, f"settings.extensions.unpacked.reload.{ext_id}"))
                   and bool(settings_node(case, f"settings.extensions.unpacked.open.{ext_id}"))
                   and bool(settings_node(case, f"settings.extensions.unpacked.remove.{ext_id}")))

        if not controls:
            return
        write_manifest("0.5.0")
        click_settings(case, f"settings.extensions.unpacked.reload.{ext_id}")
        accept_install_consent(case)
        open_settings(case)
        scroll_settings_down(case)
        reloaded = wait_until(lambda: "0.5.0" in window_texts(case, "Settings"), 12)
        case.look("settings-unpacked-v050")
        case.check("Reload updates displayed manifest version to 0.5.0", reloaded)
    finally:
        remove(EXT_FOLDER)


def low_screen_edit_origins_and_hebrew_share(case: Case) -> None:
    open_page(case, PATH, PAGE, "l")
    screen = case.desktop.visible_area()
    lower_edge = screen["y"] + screen["height"]
    target = {"x": screen["x"] + 100, "y": lower_edge - SHOWN_AT_THE_LOWER_EDGE, **SMALL_WINDOW}
    case.desktop.place_window(case.browser.pid, case.browser.window()["frame"], target)
    time.sleep(0.8)
    open_dev_popover(case)
    preview, _ = scroll_to(case, "Preview")
    case.desktop.click(*center(preview))
    time.sleep(0.6)
    address_open = wait_until(
        lambda: any(item.get("identifier") == "dev.originAddress" for item in walk(shown_panel(case))),
        5,
    )
    case.look("low-screen-edit-origins")
    case.check("Edit origins field stays open after low-screen popover growth", address_open)
    case.desktop.key("escape")
    time.sleep(0.4)

    quit_app(case)
    subprocess.run(["defaults", "write", case.browser.info["CFBundleIdentifier"],
                    "BrowserLanguage.selection", "he"], check=True)
    case.browser.launch()
    open_page(case, PATH, PAGE)
    case.desktop.place_window(case.browser.pid, case.browser.window()["frame"], target)
    time.sleep(0.8)
    wait_for_control(case, SHARE_BUTTON)
    case.browser.click_control(SHARE_BUTTON)
    if not wait_until(lambda: panel(case), 8):
        raise BrowserError("The Share button did not open the Share panel on a low screen")
    time.sleep(0.8)
    share_node = shown_panel(case)
    seen = body(share_node)
    case.look("low-screen-share-hebrew")
    case.check("Hebrew Share panel fits on low screen", inside(seen, screen),
               {"screen": screen, "panel": seen})
    has_scroller = any(item.get("role") == "AXScrollBar" for item in walk(share_node))
    case.check("Hebrew Share panel fits without scrolling", not has_scroller)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {name: with_new_profile(action) for name, action in {
        "Dev Mode popover normal and active simulation": normal_and_active_simulation,
        "Dev Mode popover in dark mode": dark_mode_popover,
        "Dev Mode popover in Hebrew": hebrew_popover,
        "Low screen Dev Mode edit origins and Hebrew Share panel": low_screen_edit_origins_and_hebrew_share,
        "Settings Developer unpacked extension reload": settings_unpacked_reload,
    }.items()})
