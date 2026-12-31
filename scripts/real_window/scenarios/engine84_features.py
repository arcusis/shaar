# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Engine 84 real-window feature proofs (#4619, #4634, DevTools OpenInNewTab)."""

from __future__ import annotations

import contextlib
from collections.abc import Iterator
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import center, remove, wait_until
from evidence import Evidence
from scenarios.dev_mode_popover import click_settings, scroll_settings_down, settings_node
from scenarios.extensions_settings_pictures import accept_unpacked_consent, bring_settings_front
from scenarios.page_menu import page_menu
from scenarios.private_settings import SECTION, open_settings as open_settings_window
from scenarios.session import close_settings, press_key
from steps import Case, app_nodes, go_to, run_cases, wait_for_new_window, with_new_profile
from tabs import tab_count


LSREGISTER = (
    "/System/Library/Frameworks/CoreServices.framework/Frameworks/"
    "LaunchServices.framework/Support/lsregister"
)
UNKNOWN_KEY = "shaar_intentional_unknown_key"
ZERM_SERVICE = "Read Aloud with Zerm"


def node_texts(node: dict) -> tuple[str, ...]:
    return tuple(
        str(node[k]).strip()
        for k in ("label", "title", "value", "description", "identifier")
        if node.get(k)
    )


def has_frame(node: dict) -> bool:
    frame = node.get("frame")
    return bool(frame and frame.get("width", 0) > 0 and frame.get("height", 0) > 0)


def find_by_id_prefix(nodes: list[dict], prefix: str) -> dict | None:
    for node in nodes:
        ident = str(node.get("identifier") or "")
        if ident.startswith(prefix) and has_frame(node):
            return node
    return None


def make_error_extension(root: Path) -> Path:
    folder = root / "error-probe-ext"
    folder.mkdir(parents=True, exist_ok=True)
    manifest = {
        "manifest_version": 3,
        "name": "Error Probe Extension",
        "version": "1.0.0",
        "description": "Unpacked extension with a runtime error for Engine 84 proof.",
        "background": {"service_worker": "background.js"},
        "permissions": [UNKNOWN_KEY],
    }
    (folder / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
    (folder / "background.js").write_text(
        f"console.error({json.dumps(UNKNOWN_KEY)});\n"
        f"setTimeout(() => {{ throw new Error({json.dumps(UNKNOWN_KEY)}); }}, 100);\n",
        encoding="utf-8",
    )
    return folder


def unpacked_extension_error(case: Case) -> None:
    """#4619: Unpacked extension with runtime/manifest error displays its error badge and message in Settings."""
    case.browser.open("/plain.html?name=ext-err-host", "ext-err-host", "l")
    ext_root = Path.home() / "Shaar-e84-error-ext"
    remove(ext_root)
    try:
        ext_folder = make_error_extension(ext_root)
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
        bring_settings_front(case.browser)
        time.sleep(1.5)
        # Switch pane and back so ExtensionManagerModel refreshes after SW startup.
        click_settings(case, f"{SECTION}extensions")
        time.sleep(0.5)
        click_settings(case, f"{SECTION}developer")
        scroll_settings_down(case)

        badge = wait_until(
            lambda: find_by_id_prefix(app_nodes(case), "settings.extensions.unpacked.errors."),
            12,
            0.3,
        )
        case.look("unpacked-error-badge")
        if not case.check("unpacked extension error badge appears in Settings", badge is not None):
            close_settings(case.browser)
            return

        case.desktop.click(*center(badge["frame"]))
        detail_shown = bool(
            wait_until(
                lambda: any(
                    UNKNOWN_KEY in text
                    for node in app_nodes(case)
                    for text in node_texts(node)
                ),
                8,
                0.3,
            )
        )
        case.look("unpacked-error-popover")
        case.check(
            "error popover shows the manifest warning from the engine",
            detail_shown,
            UNKNOWN_KEY,
        )
        case.desktop.key("escape")
        time.sleep(0.3)
        close_settings(case.browser)
    finally:
        remove(ext_root)


@contextlib.contextmanager
def registered_dummy_zerm() -> Iterator[Path]:
    import shutil
    apps_dir = Path.home() / "Applications"
    apps_dir.mkdir(parents=True, exist_ok=True)
    app = apps_dir / "ZermStandIn.app"
    remove(app)
    contents = app / "Contents"
    macos = contents / "MacOS"
    macos.mkdir(parents=True, exist_ok=True)
    exe = macos / "Zerm"
    shutil.copyfile("/usr/bin/true", exe)
    exe.chmod(0o755)
    plist = {
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleIdentifier": "com.arcusis.zerm",
        "CFBundleName": "Zerm",
        "CFBundleDisplayName": "Zerm",
        "CFBundleExecutable": "Zerm",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "1.0",
        "CFBundleVersion": "1",
        "NSServices": [{"NSMenuItem": {"default": ZERM_SERVICE}}],
    }
    (contents / "Info.plist").write_bytes(plistlib.dumps(plist))
    subprocess.run([LSREGISTER, "-f", str(app)], check=False)
    time.sleep(1.0)
    try:
        yield app
    finally:
        subprocess.run([LSREGISTER, "-u", str(app)], check=False)
        remove(app)


def read_aloud_in_subframe(case: Case) -> None:
    """#4634: Selecting text inside a subframe shows Read Aloud with Zerm in its context menu."""
    with registered_dummy_zerm():
        case.browser.open("/frame.html?name=zerm-host&src=/plain.html?name=zerm-frame", "zerm-host", "l")
        frame_box = case.browser.box("zerm-host", "embed")
        place = center(frame_box)
        case.desktop.click(*place)
        time.sleep(0.4)
        case.desktop.key("a", "cmd")
        time.sleep(0.4)
        titles = page_menu(case, place)
        case.look("subframe-read-aloud-menu")
        case.check(
            "subframe context menu includes Read Aloud with Zerm",
            ZERM_SERVICE in titles,
            titles,
        )
        case.check(
            "control: subframe selection context menu includes Copy",
            "Copy" in titles,
            titles,
        )


def devtools_open_link_in_new_tab(case: Case) -> None:
    """DevTools OpenInNewTab opens a link in a new Shaar tab without dropping it."""
    case.browser.open("/plain.html?name=dt-host", "dt-host", "l")
    target_url = f"http://127.0.0.1:{case.site.server_port}/plain.html?name=dt-new-tab"
    before = tab_count(case.browser)

    press_key(case.browser, "i", "cmd+alt")
    time.sleep(2.5)
    case.desktop.key("p", "cmd+shift")
    time.sleep(0.6)
    case.desktop.type("Show Console")
    time.sleep(0.4)
    case.desktop.key("return")
    time.sleep(1.0)

    # Focus Console prompt and print a clickable URL link.
    case.desktop.type(f"console.log({json.dumps(target_url)})")
    time.sleep(0.3)
    case.desktop.key("return")

    def find_link() -> dict | None:
        for node in app_nodes(case):
            if not has_frame(node):
                continue
            if node.get("role") == "AXLink" and any("dt-new-tab" in t for t in node_texts(node)):
                return node
        return None

    link = wait_until(find_link, 10, 0.3)
    case.look("devtools-console-link")
    if not case.check("DevTools Console renders clickable URL link", link is not None):
        return

    case.desktop.click(*center(link["frame"]))
    opened = bool(
        wait_until(
            lambda: tab_count(case.browser) == before + 1
            and any(r.get("page") == "dt-new-tab" for r in case.site.reports),
            12,
            0.3,
        )
    )
    case.look("devtools-link-opened")
    case.check(
        "clicking link in DevTools opens a new tab and loads the target page",
        opened,
        {"before": before, "after": tab_count(case.browser)},
    )


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(
        browser,
        evidence,
        {
            "unpacked extension error in Settings": with_new_profile(unpacked_extension_error),
            "Read Aloud with Zerm in subframe": with_new_profile(read_aloud_in_subframe),
            "DevTools open link in new tab": with_new_profile(devtools_open_link_in_new_tab),
        },
    )
