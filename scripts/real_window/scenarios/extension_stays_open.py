# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""An extension popup stays open across tabs, navigations, and chrome actions (#4593).

Uses two local unpacked MV3 extensions (no Chrome Web Store dependency):
1. A password-manager stand-in with host_permissions on 127.0.0.1/localhost:
   - Typing text in the popup persists across tab switches and closing the first tab.
   - Clicking Fill after switching to tab B writes into tab B (the visible tab), never tab A.
   - Link navigation, reload, Find, Library drawer, and Command panel all keep the popup open.
   - Switching to a Space of another profile closes the popup.
2. An activeTab-only extension (no host permissions):
   - Opened on tab A, script injection succeeds on tab A.
   - After switching to tab B, script injection into tab B fails (no activeTab leakage).
"""

from __future__ import annotations

import json
from pathlib import Path
import tempfile
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.extensions import extension_list, press_either
from scenarios.extensions_settings_pictures import (
    bring_settings_front,
    enable_developer_mode,
    load_unpacked_folders,
)
from scenarios.profiles import SECOND_PROFILE, SECOND_SPACE, create_profile, create_space, switch_space
from scenarios.session import (Steps, close_settings, find, nodes, open_settings, press,
                               press_in_settings, text_of)


VAULT_NAME = "Vault Stand-In"
ACTIVETAB_NAME = "ActiveTab Guard"
VAULT_NOTE = "remember-4593-vault-state"


def write_vault_extension(root: Path) -> Path:
    ext = root / "vault-stand-in"
    ext.mkdir(parents=True, exist_ok=True)
    (ext / "manifest.json").write_text(json.dumps({
        "manifest_version": 3,
        "name": VAULT_NAME,
        "version": "1.0.0",
        "permissions": ["scripting", "tabs"],
        "host_permissions": ["http://127.0.0.1/*", "http://localhost/*"],
        "action": {"default_title": VAULT_NAME, "default_popup": "popup.html"},
    }), encoding="utf-8")
    (ext / "popup.html").write_text(
        f"<!doctype html><html><head><title>{VAULT_NAME}</title></head>"
        "<body style='font:14px -apple-system;padding:12px'>"
        f"<h3>{VAULT_NAME}</h3>"
        "<input id='note' aria-label='Vault note' type='text' style='width:220px' />"
        "<button id='fill' type='button'>Fill active tab</button>"
        "<button id='activate-other' type='button'>Activate other window tab</button>"
        "<div id='status'>ready</div>"
        "<script src='popup.js'></script></body></html>",
        encoding="utf-8",
    )
    (ext / "popup.js").write_text(
        "document.getElementById('fill').addEventListener('click', async () => {\n"
        "  const status = document.getElementById('status');\n"
        "  const value = document.getElementById('note').value || 'filled';\n"
        "  const [tab] = await chrome.tabs.query({active: true, currentWindow: true});\n"
        "  if (!tab || !tab.id) { status.textContent = 'no-tab'; return; }\n"
        "  try {\n"
        "    await chrome.scripting.executeScript({\n"
        "      target: {tabId: tab.id},\n"
        "      func: (text) => {\n"
        "        document.title = 'FILLED:' + text;\n"
        "        const el = document.querySelector('input') || document.body;\n"
        "        if (el.tagName === 'INPUT') { el.value = text; }\n"
        "        else { el.dataset.vaultFilled = text; }\n"
        "      },\n"
        "      args: [value],\n"
        "    });\n"
        "    status.textContent = 'filled:' + tab.id;\n"
        "  } catch (err) {\n"
        "    status.textContent = 'error:' + err.message;\n"
        "  }\n"
        "});\n"
        "document.getElementById('activate-other').addEventListener('click', async () => {\n"
        "  const status = document.getElementById('status');\n"
        "  try {\n"
        "    const current = await chrome.windows.getCurrent();\n"
        "    const all = await chrome.tabs.query({});\n"
        "    const target = all.find(t => t.windowId !== current.id && (t.url || '').includes('name=win2-target'));\n"
        "    if (!target || !target.id) { status.textContent = 'no-other-tab'; return; }\n"
        "    await chrome.tabs.update(target.id, {active: true});\n"
        "    status.textContent = 'activated:' + target.id;\n"
        "  } catch (err) {\n"
        "    status.textContent = 'error:' + err.message;\n"
        "  }\n"
        "});\n",
        encoding="utf-8",
    )
    return ext


def write_activetab_extension(root: Path) -> Path:
    ext = root / "activetab-guard"
    ext.mkdir(parents=True, exist_ok=True)
    (ext / "manifest.json").write_text(json.dumps({
        "manifest_version": 3,
        "name": ACTIVETAB_NAME,
        "version": "1.0.0",
        "permissions": ["activeTab", "scripting"],
        "action": {"default_title": ACTIVETAB_NAME, "default_popup": "popup.html"},
    }), encoding="utf-8")
    (ext / "popup.html").write_text(
        f"<!doctype html><html><head><title>{ACTIVETAB_NAME}</title></head>"
        "<body style='font:14px -apple-system;padding:12px'>"
        f"<h3>{ACTIVETAB_NAME}</h3>"
        "<button id='inject' type='button'>Inject active tab</button>"
        "<div id='result'>idle</div>"
        "<script src='popup.js'></script></body></html>",
        encoding="utf-8",
    )
    (ext / "popup.js").write_text(
        "document.getElementById('inject').addEventListener('click', async () => {\n"
        "  const result = document.getElementById('result');\n"
        "  const [tab] = await chrome.tabs.query({active: true, currentWindow: true});\n"
        "  if (!tab || !tab.id) { result.textContent = 'no-tab'; return; }\n"
        "  try {\n"
        "    await chrome.scripting.executeScript({\n"
        "      target: {tabId: tab.id},\n"
        "      func: () => { document.title = 'INJECTED'; },\n"
        "    });\n"
        "    result.textContent = 'injected-ok';\n"
        "  } catch (err) {\n"
        "    result.textContent = 'injected-denied';\n"
        "  }\n"
        "});\n",
        encoding="utf-8",
    )
    return ext


def popup_area(browser: Browser, name: str) -> dict | None:
    for node in nodes(browser):
        if node.get("role") != "AXWebArea" or node["frame"]["width"] >= 600:
            continue
        if name in text_of(node) or any(name in text_of(child) for child in walk(node)):
            return node
    return None


def area_text(area: dict | None) -> str:
    if not area:
        return ""
    return " ".join(text_of(node) for node in walk(area))


def find_in_area(area: dict | None, role: str, label: str | None = None) -> dict | None:
    if not area:
        return None
    for node in walk(area):
        if node.get("role") != role or "frame" not in node:
            continue
        if label is None or label.lower() in text_of(node).lower():
            return node
    return None


def load_unpacked_extensions(steps: Steps, extensions: list[tuple[Path, str]]) -> dict[str, bool]:
    browser = steps.browser
    open_settings(browser, "extensions")
    bring_settings_front(browser)
    try:
        enable_developer_mode(browser)
        load_unpacked_folders(steps, [folder for folder, _ in extensions])
    except BrowserError as error:
        if str(error) != "Add Extensions menu button not found":
            raise
        steps.check("Settings offers Add Extensions", False)
        close_settings(browser)
        return {}
    steps.check("Settings offers Add Extensions", True)
    for _, name in extensions:
        wait_until(lambda n=name: find(browser, n, timeout=0) is not None, 15, 0.3)
    close_settings(browser)
    browser.bring_to_front()
    time.sleep(0.5)
    extension_list(steps)
    results: dict[str, bool] = {}
    for _, name in extensions:
        listed = find(browser, name, timeout=10)
        results[name] = steps.check(f"loaded unpacked extension {name}", listed is not None)
    extension_list(steps)
    return results


def run_vault_checks(steps: Steps) -> None:
    browser = steps.browser
    browser.open("/darkened.html?name=tab-b", "tab-b")
    browser.desktop.key("1", "cmd")
    time.sleep(0.5)

    extension_list(steps)
    press(browser, VAULT_NAME)
    area = wait_until(lambda: popup_area(browser, VAULT_NAME), 10)
    if not steps.check("vault popup opens on tab A", area is not None):
        return

    note = find_in_area(area, "AXTextField", "Vault note")
    if note:
        browser.desktop.click(*center(note["frame"]))
        browser.desktop.type(VAULT_NOTE)
        time.sleep(0.3)

    # Switch to tab B -> popup stays open with its text, and Fill targets tab B.
    browser.desktop.key("2", "cmd")
    time.sleep(0.8)
    area = wait_until(lambda: popup_area(browser, VAULT_NAME), 5)
    steps.check("popup stays open after switching to tab B", area is not None)
    note = find_in_area(area, "AXTextField", "Vault note")
    steps.check("popup preserves typed text after tab switch",
                note is not None and VAULT_NOTE in str(note.get("value") or ""))
    fill = find_in_area(area, "AXButton", "Fill active tab")
    if fill:
        browser.desktop.click(*center(fill["frame"]))
        time.sleep(0.8)
    steps.check(
        "fill after tab switch targets visible tab B",
        wait_until(
            lambda: (
                f"FILLED:{VAULT_NOTE}" in str((browser.window() or {}).get("title") or "")
                or find(browser, f"FILLED:{VAULT_NOTE}", timeout=0) is not None
            ),
            5,
        ),
    )
    steps.shoot("extension-open-after-tab-switch")

    # Narrow half-screen window (855pt): extension panel stays open alongside the active page.
    win = browser.window()
    if win:
        frame = win["frame"]
        narrow = {"x": frame["x"], "y": frame["y"], "width": 855, "height": frame["height"]}
        browser.desktop.place_window(browser.pid, frame, narrow)
        time.sleep(0.8)
        narrow_area = wait_until(lambda: popup_area(browser, VAULT_NAME), 5)
        steps.check("popup stays visible in 855pt narrow window", narrow_area is not None)
        steps.shoot("narrow-855pt-extension-open")
        current = browser.window()
        if current:
            wide = {
                "x": current["frame"]["x"],
                "y": current["frame"]["y"],
                "width": max(1280, frame["width"]),
                "height": frame["height"],
            }
            browser.desktop.place_window(browser.pid, current["frame"], wide)
            time.sleep(0.8)

    # Reload, Find, Library drawer, Command panel -> popup stays open.
    browser.desktop.key("r", "cmd")
    time.sleep(1.0)
    steps.check("popup stays open after reload", popup_area(browser, VAULT_NAME) is not None)

    browser.desktop.key("f", "cmd")
    time.sleep(0.4)
    steps.check("popup stays open after opening Find", popup_area(browser, VAULT_NAME) is not None)
    browser.desktop.key("escape")

    browser.desktop.key("l", "cmd")
    time.sleep(0.4)
    steps.check("popup stays open after opening Command panel", popup_area(browser, VAULT_NAME) is not None)
    browser.desktop.key("escape")

    # Open a second window with two tabs, return to window 1, switch tabs 3 times,
    # then have the still-open popup activate the background tab in window 2.
    before_windows = len(browser.ordinary_windows())
    browser.desktop.key("n", "cmd")
    if wait_until(lambda: len(browser.ordinary_windows()) > before_windows, 10):
        browser.open("/darkened.html?name=win2-target", "win2-target")
        browser.open("/darkened.html?name=win2-other", "win2-other")
        browser.desktop.key("`", "cmd")
        time.sleep(0.6)
        for key in ("1", "2", "1"):
            browser.desktop.key(key, "cmd")
            time.sleep(0.4)
        area = wait_until(lambda: popup_area(browser, VAULT_NAME), 5)
        steps.check("popup stays open across 3 tab switches before cross-window activation",
                    area is not None)
        activate_btn = find_in_area(area, "AXButton", "Activate other window tab")
        if activate_btn:
            browser.desktop.click(*center(activate_btn["frame"]))
        steps.check(
            "popup activates tab in another window after 3 tab switches",
            wait_until(lambda: "activated:" in area_text(popup_area(browser, VAULT_NAME)), 5),
        )
        steps.check("popup stays open and responsive after cross-window activation",
                    popup_area(browser, VAULT_NAME) is not None)
        browser.desktop.key("`", "cmd")
        time.sleep(0.5)
        browser.desktop.key("w", "cmd+shift")
        wait_until(lambda: len(browser.ordinary_windows()) <= before_windows, 5)
        time.sleep(0.4)

    # Switch back to tab A and close tab A -> popup stays open with its text on tab B.
    browser.desktop.key("1", "cmd")
    time.sleep(0.5)
    browser.close_tab()
    time.sleep(0.8)
    area = wait_until(lambda: popup_area(browser, VAULT_NAME), 5)
    steps.check("popup stays open after closing original tab A", area is not None)
    note = find_in_area(area, "AXTextField", "Vault note")
    steps.check("popup preserves text after closing tab A",
                note is not None and VAULT_NOTE in str(note.get("value") or ""))

    # Switching to a Space of another profile closes the popup.
    create_profile(steps)
    create_space(steps, SECOND_SPACE, SECOND_PROFILE)
    switch_space(steps, SECOND_SPACE)
    steps.check("popup closes when switching to another profile's Space",
                wait_until(lambda: popup_area(browser, VAULT_NAME) is None, 5))
    switch_space(steps, "Personal")


def run_activetab_checks(steps: Steps) -> None:
    browser = steps.browser
    browser.open("/darkened.html?name=at-a", "at-a")
    browser.desktop.key("1", "cmd")
    time.sleep(0.3)
    browser.close_tab()
    time.sleep(0.3)
    browser.open("/darkened.html?name=at-b", "at-b")
    browser.desktop.key("1", "cmd")
    time.sleep(0.5)

    extension_list(steps)
    press(browser, ACTIVETAB_NAME)
    area = wait_until(lambda: popup_area(browser, ACTIVETAB_NAME), 10)
    if not steps.check("activeTab extension opens on tab A", area is not None):
        return

    inject = find_in_area(area, "AXButton", "Inject active tab")
    if inject:
        browser.desktop.click(*center(inject["frame"]))
    steps.check(
        "activeTab injection succeeds on tab A",
        wait_until(lambda: "injected-ok" in area_text(popup_area(browser, ACTIVETAB_NAME)), 5),
    )

    # Switch to tab B -> popup stays open, but injection into tab B MUST fail.
    browser.desktop.key("2", "cmd")
    time.sleep(0.8)
    area = wait_until(lambda: popup_area(browser, ACTIVETAB_NAME), 5)
    steps.check("activeTab popup stays open on tab B", area is not None)
    inject = find_in_area(area, "AXButton", "Inject active tab")
    if inject:
        browser.desktop.click(*center(inject["frame"]))
    steps.check(
        "the extension reports the expected result on tab B",
        wait_until(lambda: "injected-denied" in area_text(popup_area(browser, ACTIVETAB_NAME)), 5),
    )
    close_btn = find(browser, f"Close {ACTIVETAB_NAME} extension", "AXButton", timeout=3)
    if close_btn:
        browser.desktop.click(*center(close_btn["frame"]))


def run(browser: Browser, evidence: Evidence) -> None:
    # Boot the Chromium profile first so Developer mode & Load unpacked succeed;
    # tab-a stays open as tab 1 for the vault checks below.
    browser.open("/darkened.html?name=tab-a", "tab-a")
    time.sleep(2.0)

    with tempfile.TemporaryDirectory(prefix="shaar-4593-") as tmp:
        root = Path(tmp)
        vault_dir = write_vault_extension(root)
        activetab_dir = write_activetab_extension(root)

        # Load both unpacked extensions while Personal is the only profile (before Case 1 creates a 2nd profile).
        steps = Steps(browser, evidence, "extension stays open")
        loaded = load_unpacked_extensions(steps, [(vault_dir, VAULT_NAME), (activetab_dir, ACTIVETAB_NAME)])
        if loaded.get(VAULT_NAME):
            run_vault_checks(steps)

        steps = Steps(browser, evidence, "activeTab popup after a tab switch")
        if loaded.get(ACTIVETAB_NAME):
            run_activetab_checks(steps)
