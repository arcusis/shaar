# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Local file:// HTML and PDF tabs across Command-Q relaunch and SIGKILL relaunch (#3974)."""

from __future__ import annotations

import contextlib
import os
from pathlib import Path
import shutil
import signal
import subprocess
import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, wait_until, walk
from evidence import Evidence
from site_server import PAGES


FOLDER = Path.home() / "Shaar file tab relaunch"
TAB_PREFIX = "sidebar-tab-select-"
COLOUR_TOLERANCE = 32

HTTP_PAGE = "relaunch-http"
HTTP_TITLE = "Plain page"
HTTP_COLOUR = (224, 96, 16)

LOCAL_HTML_NAME = "local-hebrew עמוד 1.html"
LOCAL_HTML_TITLE = "Local File Tab"
LOCAL_HTML_COLOUR = (24, 156, 104)

LOCAL_PDF_NAME = "colours.pdf"
LOCAL_PDF_COLOUR = (199, 41, 41)

VANISH_HTML_NAME = "vanishing-local.html"
VANISH_HTML_TITLE = "Vanishing Local File"
VANISH_HTML_COLOUR = (156, 48, 184)


def make_html(path: Path, title: str, colour: tuple[int, int, int]) -> None:
    path.write_text(
        f"<!DOCTYPE html><html lang='en'><meta charset='utf-8'><title>{title}</title>"
        f"<body style='margin:0;background:rgb{colour};color:#fff;font:24px system-ui'>"
        f"<h1 style='margin:20px'>{title}</h1></body></html>",
        encoding="utf-8",
    )


def ordinary_windows(browser: Browser) -> list[dict]:
    return [
        item
        for item in browser.windows()
        if item["layer"] == 0 and item["frame"]["width"] > 200 and item["frame"]["height"] > 150
    ]


def app_nodes(browser: Browser) -> list[dict]:
    if not browser.running():
        return []
    tree = browser.desktop.tree(browser.pid)
    return [node for child in tree.get("children", []) if child.get("role") != "AXMenuBar" for node in walk(child)]


def tab_nodes(browser: Browser) -> list[dict]:
    rows = [node for node in app_nodes(browser) if node.get("identifier", "").startswith(TAB_PREFIX) and "frame" in node]
    return sorted(rows, key=lambda node: node["frame"]["y"])


def tab_titles(browser: Browser) -> list[str]:
    return [node.get("label", "") for node in tab_nodes(browser)]


def content_point(window: dict) -> tuple[float, float]:
    """Point inside the right-middle content area, clear of sidebar and PDF thumbnails."""
    frame = window["frame"]
    return frame["x"] + frame["width"] - 130, center(frame)[1]


def near_colour(pixel: list[int], expected: tuple[int, int, int]) -> bool:
    return len(pixel) == 3 and all(abs(got - want) <= COLOUR_TOLERANCE for got, want in zip(pixel, expected))


def pdf_page_number(browser: Browser) -> str | None:
    node = browser.element("Page number")
    return node and node.get("value")


def current_address(browser: Browser) -> dict[str, str]:
    """Reads both the toolbar address label and the full URL shown in Command-L."""
    toolbar = next(iter(browser.elements("browser.chrome.address")), {}).get("label", "")
    full = ""
    browser.desktop.key("l", "cmd")
    field = wait_until(lambda: browser.element("command-search"), 5)
    if field:
        populated = wait_until(
            lambda: (node := browser.element("command-search")) and node.get("value", ""),
            2.0,
        )
        full = populated if isinstance(populated, str) else field.get("value", "")
        browser.desktop.key("escape")
        wait_until(lambda: not browser.element("command-search"), 4)
    return {"full": full, "toolbar": toolbar}


class RelaunchCase:
    def __init__(self, browser: Browser, evidence: Evidence, name: str):
        self.browser, self.evidence, self.name = browser, evidence, name
        self.desktop = browser.desktop
        self.shots = 0

    def check(self, name: str, passed: object, detail: object = "") -> bool:
        return self.evidence.check(self.name, name, bool(passed), detail)

    def shoot(self, label: str) -> Path:
        self.shots += 1
        path = self.evidence.path(self.name, f"{self.shots:02}-{label}.png")
        self.desktop.screenshot(path)
        return path

    def look(self, label: str) -> Path:
        path = self.shoot(label)
        self.evidence.save(self.name, f"{path.stem}-windows.json", self.desktop.windows())
        if self.browser.running():
            self.evidence.save(self.name, f"{path.stem}-tree.json", self.desktop.tree(self.browser.pid))
        return path

    def sample_colour(self, label: str) -> tuple[list[int], Path]:
        window = next(iter(ordinary_windows(self.browser)), None)
        image = self.shoot(label)
        if not window:
            return [], image
        return self.desktop.pixels(image, [content_point(window)])[0], image

    def wait_for_colour(self, expected: tuple[int, int, int], label: str, timeout: float = 10.0) -> tuple[bool, list[int]]:
        deadline = time.monotonic() + timeout
        pixel: list[int] = []
        while True:
            window = next(iter(ordinary_windows(self.browser)), None)
            if window:
                probe = self.evidence.path(self.name, f"_probe-{label}.png")
                self.desktop.screenshot(probe)
                pixel = self.desktop.pixels(probe, [content_point(window)])[0]
                if near_colour(pixel, expected):
                    self.shoot(label)
                    probe.unlink(missing_ok=True)
                    return True, pixel
                probe.unlink(missing_ok=True)
            if time.monotonic() >= deadline:
                self.shoot(label)
                return False, pixel
            time.sleep(0.5)

    def click_tab(self, fragment: str) -> bool:
        node = next(
            (row for row in tab_nodes(self.browser) if fragment.lower() in row.get("label", "").lower()),
            None,
        )
        if not node:
            return False
        self.desktop.click(*center(node["frame"]))
        time.sleep(1.0)
        return True


def dismiss_app_alerts(browser: Browser) -> list[str]:
    """Dismisses modal AppKit alerts (such as #4030) so subsequent steps and Command-Q are not blocked."""
    dismissed: list[str] = []
    for _ in range(3):
        if not browser.running():
            break
        tree = browser.desktop.tree(browser.pid, depth=12)
        dialog = next(
            (child for child in tree.get("children", []) if child.get("subrole") == "AXDialog"),
            None,
        )
        if not dialog:
            break
        texts = [n.get("value") or n.get("title") or "" for n in walk(dialog) if n.get("role") == "AXStaticText"]
        buttons = [n for n in walk(dialog) if n.get("role") == "AXButton" and "frame" in n]
        button = next((b for b in buttons if b.get("title") in ("OK", "Close", "Cancel")), buttons[0] if buttons else None)
        if not button:
            browser.desktop.key("escape")
            time.sleep(0.5)
            break
        browser.desktop.click(*center(button["frame"]))
        dismissed.append(" ".join(t for t in texts if t) or dialog.get("title", "dialog"))
        time.sleep(0.5)
    return dismissed


def open_local_file(browser: Browser, path: Path) -> None:
    before = len(tab_nodes(browser))
    subprocess.run(["open", "-a", str(browser.app), str(path)], check=True)
    wait_until(lambda: len(tab_nodes(browser)) > before or bool(dismiss_app_alerts(browser)), 15, 0.25)
    time.sleep(1.5)


def prepare_files() -> dict[str, Path]:
    shutil.rmtree(FOLDER, ignore_errors=True)
    FOLDER.mkdir(parents=True)
    files = {
        "local_html": FOLDER / LOCAL_HTML_NAME,
        "local_pdf": FOLDER / LOCAL_PDF_NAME,
        "vanish_html": FOLDER / VANISH_HTML_NAME,
    }
    make_html(files["local_html"], LOCAL_HTML_TITLE, LOCAL_HTML_COLOUR)
    shutil.copy2(PAGES / "colours.pdf", files["local_pdf"])
    make_html(files["vanish_html"], VANISH_HTML_TITLE, VANISH_HTML_COLOUR)
    return files


def verify_live_tabs(case: RelaunchCase, prefix: str, vanish_deleted: bool) -> None:
    tabs = tab_titles(case.browser)
    case.evidence.save(case.name, f"{prefix}-tabs.json", tabs)

    # 1. HTTP tab
    http_clicked = case.click_tab(HTTP_TITLE)
    http_ok, http_pixel = case.wait_for_colour(HTTP_COLOUR, f"{prefix}-http", timeout=10)
    case.check(
        f"{prefix}: the HTTP tab is restored and drawn",
        http_clicked and http_ok,
        {"clicked": http_clicked, "pixel": http_pixel, "tabs": tabs},
    )

    # 2. Local Hebrew-named file:// HTML tab
    html_clicked = case.click_tab(LOCAL_HTML_TITLE) or case.click_tab("עמוד") or case.click_tab("local-hebrew")
    html_ok, html_pixel = case.wait_for_colour(LOCAL_HTML_COLOUR, f"{prefix}-local-html", timeout=12)
    html_addr = current_address(case.browser)
    case.check(
        f"{prefix}: the local HTML tab is restored and drawn",
        html_clicked and html_ok,
        {"clicked": html_clicked, "pixel": html_pixel, "tabs": tabs},
    )
    case.check(
        f"{prefix}: the local HTML tab keeps its file:// address",
        html_addr["full"].startswith("file://"),
        html_addr,
    )

    # 3. Local file:// PDF tab
    pdf_clicked = case.click_tab("colours")
    pdf_ok, pdf_pixel = case.wait_for_colour(LOCAL_PDF_COLOUR, f"{prefix}-local-pdf", timeout=12)
    wait_until(lambda: pdf_page_number(case.browser) == "1", 8, 0.3)
    page_num = pdf_page_number(case.browser)
    pdf_addr = current_address(case.browser)
    case.check(
        f"{prefix}: the local PDF tab is restored and draws page 1",
        pdf_clicked and pdf_ok and page_num == "1",
        {"clicked": pdf_clicked, "pixel": pdf_pixel, "page_number": page_num, "tabs": tabs},
    )
    case.check(
        f"{prefix}: the local PDF tab keeps its file:// address",
        pdf_addr["full"].startswith("file://"),
        pdf_addr,
    )

    # 4. Vanishing local HTML tab (present on disk before Cmd-Q; deleted on disk before SIGKILL)
    vanish_clicked = case.click_tab(VANISH_HTML_TITLE) or case.click_tab("vanishing")
    if not vanish_deleted:
        vanish_ok, vanish_pixel = case.wait_for_colour(VANISH_HTML_COLOUR, f"{prefix}-vanish-present", timeout=12)
        vanish_addr = current_address(case.browser)
        case.check(
            f"{prefix}: control tab renders while its local file still exists on disk",
            vanish_clicked and vanish_ok and vanish_addr["full"].startswith("file://"),
            {"clicked": vanish_clicked, "pixel": vanish_pixel, "address": vanish_addr},
        )
    else:
        time.sleep(3.0)
        vanish_pixel, _ = case.sample_colour(f"{prefix}-vanish-deleted")
        case.look(f"{prefix}-vanish-deleted-state")
        case.check(
            f"{prefix}: control: deleted local file tab is selected and no longer draws its old colour",
            vanish_clicked and not near_colour(vanish_pixel, VANISH_HTML_COLOUR),
            {"clicked": vanish_clicked, "pixel": vanish_pixel, "expected_not": VANISH_HTML_COLOUR},
        )


def open_initial_tabs(case: RelaunchCase, files: dict[str, Path]) -> list[str]:
    case.browser.open(f"/plain.html?name={HTTP_PAGE}", HTTP_PAGE)
    open_local_file(case.browser, files["local_html"])
    open_local_file(case.browser, files["local_pdf"])
    open_local_file(case.browser, files["vanish_html"])
    case.look("initial-tabs")
    verify_live_tabs(case, "before relaunch", vanish_deleted=False)
    tabs_before = tab_titles(case.browser)
    time.sleep(3.0)  # Let session persistence flush to disk.
    return tabs_before


def relaunch_after_quit(case: RelaunchCase, expected_tabs: list[str]) -> None:
    old_pid = case.browser.pid
    case.shoot("before-quit")
    quit_ok = case.browser.quit()
    if not quit_ok:
        case.browser.stop()
    case.shoot("after-quit")
    case.check("Command-Q ends the app cleanly", quit_ok and not case.browser.running(), old_pid)

    case.browser.launch()
    time.sleep(3.0)
    case.look("after-quit-relaunch")
    case.check(
        "relaunch after Command-Q starts a new process without first-run setup",
        case.browser.pid != old_pid and not case.browser.element("Skip Setup"),
        {"old_pid": old_pid, "new_pid": case.browser.pid},
    )
    case.check(
        "Command-Q relaunch shows no Restore Session offer",
        not case.browser.element("Restore Session"),
    )
    verify_live_tabs(case, "Command-Q", vanish_deleted=False)
    after_tabs = tab_titles(case.browser)
    case.check(
        "Command-Q relaunch keeps the exact tab order",
        after_tabs == expected_tabs,
        {"before": expected_tabs, "after": after_tabs},
    )
    time.sleep(3.0)  # Flush session state before the kill phase.


def relaunch_after_kill(case: RelaunchCase, files: dict[str, Path]) -> None:
    old_pid = case.browser.pid
    case.shoot("before-kill")
    with contextlib.suppress(ProcessLookupError):
        os.kill(old_pid, signal.SIGKILL)
    killed = wait_until(lambda: not case.browser.running(), 20)
    case.shoot("after-kill")
    case.check("SIGKILL terminates the app process", bool(killed), old_pid)

    # Delete the 4th local file before relaunch as the negative control.
    files["vanish_html"].unlink(missing_ok=True)
    case.check("control: the 4th local file is deleted before relaunch", not files["vanish_html"].exists())

    case.browser.launch()
    time.sleep(3.5)
    case.look("after-kill-relaunch")
    case.check(
        "relaunch after SIGKILL starts a new process",
        case.browser.pid != old_pid and bool(ordinary_windows(case.browser)),
        {"old_pid": old_pid, "new_pid": case.browser.pid},
    )
    verify_live_tabs(case, "SIGKILL", vanish_deleted=True)


def run(browser: Browser, evidence: Evidence) -> None:
    files = prepare_files()
    expected_tabs: list[str] = []
    try:
        steps = (
            ("file tabs before relaunch", lambda case: expected_tabs.extend(open_initial_tabs(case, files))),
            ("file tabs after Command-Q relaunch", lambda case: relaunch_after_quit(case, expected_tabs)),
            ("file tabs after SIGKILL relaunch", lambda case: relaunch_after_kill(case, files)),
        )
        for name, action in steps:
            case = RelaunchCase(browser, evidence, name)
            try:
                action(case)
            except (BrowserError, DesktopError, subprocess.SubprocessError) as error:
                case.look("stopped")
                case.check("the case runs to its end", False, str(error))
                if not browser.running():
                    browser.launch()
    finally:
        shutil.rmtree(FOLDER, ignore_errors=True)
