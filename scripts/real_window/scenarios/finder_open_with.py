# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Finder and LaunchServices Open With for local HTML and PDF files, running and cold launch (#3974)."""

from __future__ import annotations

import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import DesktopError, center, wait_until, walk
from evidence import Evidence
from site_server import PAGES


LSREGISTER = Path(
    "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
)
FOLDER = Path.home() / "Shaar open with test"
TAB_PREFIX = "sidebar-tab-select-"
KEY_CODES = {"f": 3, "h": 4, "l": 37, "q": 12, "w": 13, "escape": 53, "return": 36}

HTML_HEBREW_NAME = "open with עמוד 1.html"
HTML_HEBREW_TITLE = "Open With Hebrew Page"
HTML_HEBREW_COLOUR = (28, 152, 112)

HTML_MULTI_NAME = "multi-page.html"
HTML_MULTI_TITLE = "Multi Event HTML Page"
HTML_MULTI_COLOUR = (142, 64, 188)

HTML_HIDDEN_NAME = "open-with-hidden.html"
HTML_HIDDEN_TITLE = "Hidden Open With Page"
HTML_HIDDEN_COLOUR = (30, 175, 195)

HTML_COLD_NAME = "cold launch עמוד 2.html"
HTML_COLD_TITLE = "Cold Launch Hebrew Page"
HTML_COLD_COLOUR = (34, 148, 176)

HTML_FINDER_NAME = "finder-gui-open.html"
HTML_FINDER_TITLE = "Finder GUI Open Page"
HTML_FINDER_COLOUR = (176, 132, 28)

PDF_COLOURS_PAGE1 = (199, 41, 41)
PDF_COLOURS_PAGE4 = (230, 199, 41)
PDF_MULTI_NAME = "multi-doc.pdf"
PDF_MULTI_COLOUR = (41, 122, 209)
PDF_WINDOWLESS_NAME = "windowless-doc.pdf"
PDF_WINDOWLESS_COLOUR = (41, 122, 209)
PDF_COLD_COLOUR = (188, 56, 124)
COLOUR_TOLERANCE = 32

LAUNCH_SERVICES_SWIFT = """
import AppKit
import Foundation

func printJSON(_ value: Any) {
  if let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
     let text = String(data: data, encoding: .utf8) {
    print(text)
  }
}

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else {
  printJSON(["ok": false, "error": "missing command"])
  exit(1)
}

switch command {
case "handlers" where args.count == 2:
  let fileURL = URL(fileURLWithPath: args[1])
  let apps = NSWorkspace.shared.urlsForApplications(toOpen: fileURL)
    .map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
  printJSON(apps)

case "open" where args.count >= 3:
  let appURL = URL(fileURLWithPath: args[1])
  let fileURLs = args.dropFirst(2).map { URL(fileURLWithPath: $0) }
  let config = NSWorkspace.OpenConfiguration()
  config.activates = true
  let semaphore = DispatchSemaphore(value: 0)
  var result: [String: Any] = ["ok": false, "error": "timed out"]
  NSWorkspace.shared.open(fileURLs, withApplicationAt: appURL, configuration: config) { app, error in
    if let error {
      result = ["ok": false, "error": error.localizedDescription]
    } else {
      result = ["ok": true, "pid": Int(app?.processIdentifier ?? 0)]
    }
    semaphore.signal()
  }
  _ = semaphore.wait(timeout: .now() + 25)
  printJSON(result)

default:
  printJSON(["ok": false, "error": "unknown arguments"])
  exit(1)
}
"""


def make_single_page_pdf(path: Path, rgb_floats: tuple[float, float, float], text: str) -> None:
    """Writes a minimal valid single-page PDF with a flat background colour and searchable text."""
    r, g, b = rgb_floats
    stream = f"{r:.2f} {g:.2f} {b:.2f} rg 0 0 612 792 re f 0 g BT /F1 28 Tf 60 700 Td ({text}) Tj ET\n".encode("ascii")
    objects = [
        b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n",
        b"2 0 obj\n<< /Type /Pages /Kids [4 0 R] /Count 1 >>\nendobj\n",
        b"3 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n",
        b"4 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] "
        b"/Resources << /Font << /F1 3 0 R >> >> /Contents 5 0 R >>\nendobj\n",
        f"5 0 obj\n<< /Length {len(stream)} >>\nstream\n".encode("ascii") + stream + b"endstream\nendobj\n",
    ]
    out = bytearray(b"%PDF-1.4\n")
    offsets = [0]
    for obj in objects:
        offsets.append(len(out))
        out.extend(obj)
    xref_start = len(out)
    out.extend(f"xref\n0 {len(offsets)}\n0000000000 65535 f \n".encode("ascii"))
    for offset in offsets[1:]:
        out.extend(f"{offset:010d} 00000 n \n".encode("ascii"))
    out.extend(
        f"trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{xref_start}\n%%EOF\n".encode("ascii")
    )
    path.write_bytes(bytes(out))


def make_html(path: Path, title: str, colour: tuple[int, int, int]) -> None:
    path.write_text(
        f"<!DOCTYPE html><html lang='en'><meta charset='utf-8'><title>{title}</title>"
        f"<body style='margin:0;background:rgb{colour};color:#fff;font:24px system-ui'>"
        f"<h1 style='margin:20px'>{title}</h1></body></html>",
        encoding="utf-8",
    )


class LaunchServicesHelper:
    """Calls real macOS NSWorkspace APIs for Open With registration and odoc delivery."""

    def __init__(self, build_dir: Path):
        source = build_dir / "ls_helper.swift"
        self.binary = build_dir / "ls_helper"
        source.write_text(LAUNCH_SERVICES_SWIFT, encoding="utf-8")
        subprocess.run(["swiftc", "-O", "-swift-version", "5", "-o", self.binary, source], check=True)

    def handlers(self, file_path: Path) -> list[str]:
        done = subprocess.run([self.binary, "handlers", str(file_path)], capture_output=True, text=True, check=True)
        return json.loads(done.stdout)

    def open_files(self, app: Path, file_paths: list[Path]) -> dict:
        done = subprocess.run(
            [self.binary, "open", str(app), *(str(path) for path in file_paths)],
            capture_output=True,
            text=True,
            timeout=35,
        )
        if done.returncode:
            raise BrowserError(f"LaunchServices open failed: {done.stderr.strip() or done.stdout.strip()}")
        return json.loads(done.stdout)


def press_key(browser: Browser, name: str, modifiers: str = "") -> None:
    browser.desktop.call("key", KEY_CODES[name], modifiers)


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


def has_error_dialog(browser: Browser) -> list[str]:
    found: list[str] = []
    if not browser.running():
        return found
    for child in browser.desktop.tree(browser.pid, depth=12).get("children", []):
        if child.get("subrole") == "AXDialog" or child.get("role") == "AXSheet":
            texts = [n.get("value") or n.get("title") or "" for n in walk(child) if n.get("role") == "AXStaticText"]
            found.append(" ".join(t for t in texts if t) or child.get("title", "dialog"))
    return found


def dismiss_app_alerts(browser: Browser) -> list[str]:
    """Dismisses modal AppKit alerts (such as #4030) after checks finish so later cases and Cmd-Q are not blocked."""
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
            press_key(browser, "escape")
            time.sleep(0.5)
            break
        browser.desktop.click(*center(button["frame"]))
        dismissed.append(" ".join(t for t in texts if t) or dialog.get("title", "dialog"))
        time.sleep(0.6)
    return dismissed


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
    press_key(browser, "l", "cmd")
    field = wait_until(lambda: browser.element("command-search"), 5)
    if field:
        populated = wait_until(
            lambda: (node := browser.element("command-search")) and node.get("value", ""),
            2.0,
        )
        full = populated if isinstance(populated, str) else field.get("value", "")
        press_key(browser, "escape")
        wait_until(lambda: not browser.element("command-search"), 4)
    return {"full": full, "toolbar": toolbar}


class OpenWithCase:
    def __init__(self, browser: Browser, evidence: Evidence, helper: LaunchServicesHelper, name: str):
        self.browser, self.evidence, self.helper, self.name = browser, evidence, helper, name
        self.desktop = browser.desktop
        self.shots = 0

    def check(self, name: str, passed: object, detail: object = "") -> bool:
        return self.evidence.check(self.name, name, bool(passed), detail)

    def not_tested(self, name: str, reason: object) -> None:
        self.evidence.not_tested(self.name, name, reason)

    def shoot(self, label: str) -> Path:
        self.shots += 1
        path = self.evidence.path(self.name, f"{self.shots:02}-{label}.png")
        self.desktop.screenshot(path)
        return path

    def look(self, label: str, pid: int | None = None) -> Path:
        path = self.shoot(label)
        self.evidence.save(self.name, f"{path.stem}-windows.json", self.desktop.windows())
        target = pid or self.browser.running()
        if target:
            self.evidence.save(self.name, f"{path.stem}-tree.json", self.desktop.tree(target))
        return path

    def shows_colour(self, expected: tuple[int, int, int], label: str) -> tuple[bool, list[int]]:
        window = next(iter(ordinary_windows(self.browser)), None)
        image = self.shoot(label)
        if not window:
            return False, []
        pixel = self.desktop.pixels(image, [content_point(window)])[0]
        return near_colour(pixel, expected), pixel

    def click_tab(self, fragment: str) -> bool:
        node = next((row for row in tab_nodes(self.browser) if fragment in row.get("label", "")), None)
        if not node:
            return False
        self.desktop.click(*center(node["frame"]))
        time.sleep(1.5)
        return True


def prepare_fixtures() -> dict[str, Path]:
    shutil.rmtree(FOLDER, ignore_errors=True)
    FOLDER.mkdir(parents=True)
    fixtures = {
        "html_hebrew": FOLDER / HTML_HEBREW_NAME,
        "html_multi": FOLDER / HTML_MULTI_NAME,
        "html_hidden": FOLDER / HTML_HIDDEN_NAME,
        "html_cold": FOLDER / HTML_COLD_NAME,
        "html_finder": FOLDER / HTML_FINDER_NAME,
        "pdf_colours": FOLDER / "colours.pdf",
        "pdf_multi": FOLDER / PDF_MULTI_NAME,
        "pdf_windowless": FOLDER / PDF_WINDOWLESS_NAME,
        "pdf_cold": FOLDER / "cold-launch.pdf",
        "control_unknown": FOLDER / "control-unrelated.shaarcontrol",
    }
    make_html(fixtures["html_hebrew"], HTML_HEBREW_TITLE, HTML_HEBREW_COLOUR)
    make_html(fixtures["html_multi"], HTML_MULTI_TITLE, HTML_MULTI_COLOUR)
    make_html(fixtures["html_hidden"], HTML_HIDDEN_TITLE, HTML_HIDDEN_COLOUR)
    make_html(fixtures["html_cold"], HTML_COLD_TITLE, HTML_COLD_COLOUR)
    make_html(fixtures["html_finder"], HTML_FINDER_TITLE, HTML_FINDER_COLOUR)
    shutil.copy2(PAGES / "colours.pdf", fixtures["pdf_colours"])
    make_single_page_pdf(fixtures["pdf_multi"], (0.16, 0.48, 0.82), "Sheet 1 of 1: breakwater")
    make_single_page_pdf(fixtures["pdf_windowless"], (0.16, 0.48, 0.82), "Sheet 1 of 1: windowless")
    make_single_page_pdf(fixtures["pdf_cold"], (0.74, 0.22, 0.49), "Sheet 1 of 1: coldlaunch")
    fixtures["control_unknown"].write_bytes(b"unrelated control payload\n")
    return fixtures


def check_registration(case: OpenWithCase, fixtures: dict[str, Path]) -> None:
    if LSREGISTER.is_file():
        subprocess.run([LSREGISTER, "-f", str(case.browser.app)], capture_output=True, text=True, check=False)
        time.sleep(1)
    app_path = str(case.browser.app.resolve())
    html_apps = case.helper.handlers(fixtures["html_hebrew"])
    pdf_apps = case.helper.handlers(fixtures["pdf_colours"])
    control_apps = case.helper.handlers(fixtures["control_unknown"])
    case.evidence.save(
        case.name,
        "launch-services-handlers.json",
        {"app": app_path, "html": html_apps, "pdf": pdf_apps, "control": control_apps},
    )
    case.check("LaunchServices lists Shaar for .html files", app_path in html_apps, html_apps)
    case.check("LaunchServices lists Shaar for .pdf files", app_path in pdf_apps, pdf_apps)
    case.check(
        "control: LaunchServices does not list Shaar for an unknown file type",
        app_path not in control_apps,
        control_apps,
    )


def open_html_while_running(case: OpenWithCase, fixtures: dict[str, Path]) -> None:
    case.browser.open("/plain.html?name=existing-http", "existing-http")
    before_tabs = tab_titles(case.browser)
    before_match, before_pixel = case.shows_colour(HTML_HEBREW_COLOUR, "before")
    case.check("control: the local HTML colour is not on screen before Open With", not before_match, before_pixel)

    delivery = case.helper.open_files(case.browser.app, [fixtures["html_hebrew"]])
    time.sleep(0.5)
    case.shoot("during")
    wait_until(lambda: len(tab_titles(case.browser)) > len(before_tabs), 12)
    time.sleep(2.0)
    case.look("after")

    after_tabs = tab_titles(case.browser)
    drawn, pixel = case.shows_colour(HTML_HEBREW_COLOUR, "colour")
    address = current_address(case.browser)
    front_pid = case.desktop.session()["frontmostPID"]
    dialogs = has_error_dialog(case.browser)

    case.check("LaunchServices delivers the local HTML file", delivery.get("ok"), delivery)
    case.check("Shaar is frontmost", front_pid == case.browser.pid, {"front": front_pid, "shaar": case.browser.pid})
    case.check(
        "one new tab opens without duplicating or dropping the existing tab",
        len(after_tabs) == len(before_tabs) + 1 and all(title in after_tabs for title in before_tabs),
        {"before": before_tabs, "after": after_tabs},
    )
    case.check("the Hebrew-named local HTML file is drawn", drawn, pixel)
    case.check("the local HTML tab shows a file:// address", address["full"].startswith("file://"), address)
    case.check("no error dialog appears", not dialogs, dialogs)


def open_pdf_while_running(case: OpenWithCase, fixtures: dict[str, Path]) -> None:
    before_tabs = tab_titles(case.browser)
    before_match, before_pixel = case.shows_colour(PDF_COLOURS_PAGE1, "before")
    case.check("control: the PDF colour is not on screen before Open With", not before_match, before_pixel)

    delivery = case.helper.open_files(case.browser.app, [fixtures["pdf_colours"]])
    time.sleep(0.5)
    case.shoot("during")
    wait_until(lambda: pdf_page_number(case.browser) == "1", 15, 0.3)
    time.sleep(2.0)
    case.look("after")

    after_tabs = tab_titles(case.browser)
    drawn, pixel = case.shows_colour(PDF_COLOURS_PAGE1, "page1-colour")
    page_num = pdf_page_number(case.browser)
    front_pid = case.desktop.session()["frontmostPID"]

    case.check("LaunchServices delivers the local PDF file", delivery.get("ok"), delivery)
    case.check("Shaar is frontmost", front_pid == case.browser.pid, {"front": front_pid, "shaar": case.browser.pid})
    case.check(
        "one new PDF tab opens without duplicates",
        len(after_tabs) == len(before_tabs) + 1,
        {"before": before_tabs, "after": after_tabs},
    )
    case.check("PDF page 1 is drawn on screen", drawn, pixel)
    case.check("PDF viewer reports Page number 1", page_num == "1", page_num)

    # Test Command-F search inside the local PDF viewer.
    window = next(iter(ordinary_windows(case.browser)), None)
    if not window:
        case.check("Command-F finds text inside the local PDF and jumps to page 4", False, "no browser window")
        return
    case.desktop.click(*content_point(window))
    time.sleep(0.4)
    press_key(case.browser, "f", "cmd")
    time.sleep(1.0)
    case.desktop.type("cormorant")
    time.sleep(2.0)
    case.look("pdf-find")
    find_field = next(
        (n for n in app_nodes(case.browser) if n.get("role") == "AXTextField" and n.get("label") == "Find in page"),
        None,
    )
    typed_in_find = find_field.get("value", "") if find_field else ""
    found_match = bool(case.browser.element("1 of 1"))
    jumped_page = pdf_page_number(case.browser)
    case.check(
        "Command-F finds text inside the local PDF and jumps to page 4",
        found_match and jumped_page == "4",
        {"find_value": typed_in_find, "has_1_of_1": found_match, "page_number": jumped_page},
    )
    press_key(case.browser, "escape")
    time.sleep(0.5)


def open_multiple_files(case: OpenWithCase, fixtures: dict[str, Path]) -> None:
    before_tabs = tab_titles(case.browser)
    case.shoot("before")

    delivery = case.helper.open_files(case.browser.app, [fixtures["html_multi"], fixtures["pdf_multi"]])
    time.sleep(0.5)
    case.shoot("during")
    wait_until(lambda: len(tab_titles(case.browser)) >= len(before_tabs) + 2, 15, 0.3)
    time.sleep(2.0)
    case.look("after")

    after_tabs = tab_titles(case.browser)
    case.check("LaunchServices delivers both files in one event", delivery.get("ok"), delivery)
    case.check(
        "both files open as two distinct tabs",
        len(after_tabs) == len(before_tabs) + 2,
        {"before": before_tabs, "after": after_tabs},
    )

    html_clicked = case.click_tab(HTML_MULTI_TITLE)
    html_drawn, html_pixel = case.shows_colour(HTML_MULTI_COLOUR, "multi-html")
    case.check(
        "the multi-file HTML tab is rendered",
        html_clicked and html_drawn,
        {"clicked": html_clicked, "pixel": html_pixel, "tabs": after_tabs},
    )

    pdf_clicked = case.click_tab(PDF_MULTI_NAME)
    wait_until(lambda: pdf_page_number(case.browser) == "1", 10, 0.3)
    pdf_drawn, pdf_pixel = case.shows_colour(PDF_MULTI_COLOUR, "multi-pdf")
    page_num = pdf_page_number(case.browser)
    case.check(
        "the multi-file PDF tab is rendered at Page number 1",
        pdf_clicked and pdf_drawn and page_num == "1",
        {"clicked": pdf_clicked, "pixel": pdf_pixel, "page_number": page_num, "tabs": after_tabs},
    )


def open_while_hidden_and_windowless(case: OpenWithCase, fixtures: dict[str, Path]) -> None:
    # Part A: Shaar hidden via Command-H.
    before_tabs = tab_titles(case.browser)
    press_key(case.browser, "h", "cmd")
    hidden = wait_until(lambda: not ordinary_windows(case.browser), 6)
    case.shoot("hidden")
    case.check("control: Command-H hides Shaar", bool(hidden), ordinary_windows(case.browser))

    delivery_hidden = case.helper.open_files(case.browser.app, [fixtures["html_hidden"]])
    wait_until(lambda: ordinary_windows(case.browser), 12)
    wait_until(lambda: len(tab_titles(case.browser)) > len(before_tabs), 12)
    time.sleep(2.0)
    case.look("after-hidden")
    drawn_hidden, pixel_hidden = case.shows_colour(HTML_HIDDEN_COLOUR, "hidden-colour")
    front_pid = case.desktop.session()["frontmostPID"]
    case.check(
        "Open With unhides Shaar and renders the HTML file",
        delivery_hidden.get("ok") and front_pid == case.browser.pid and drawn_hidden,
        {"delivery": delivery_hidden, "front": front_pid, "pixel": pixel_hidden},
    )

    # Part B: Shaar running with zero open windows (Command-Shift-W).
    press_key(case.browser, "w", "cmd+shift")
    windowless = wait_until(lambda: not ordinary_windows(case.browser), 6)
    still_running = bool(case.browser.running())
    case.shoot("windowless")
    case.check(
        "control: Command-Shift-W closes the browser window while Shaar stays running",
        bool(windowless) and still_running,
        {"running": still_running, "windows": ordinary_windows(case.browser)},
    )

    delivery_wl = case.helper.open_files(case.browser.app, [fixtures["pdf_windowless"]])
    reopened = wait_until(lambda: ordinary_windows(case.browser), 15)
    wait_until(lambda: pdf_page_number(case.browser) == "1", 15, 0.3)
    time.sleep(2.0)
    case.look("after-windowless")
    drawn_wl, pixel_wl = case.shows_colour(PDF_WINDOWLESS_COLOUR, "windowless-pdf")
    page_num = pdf_page_number(case.browser)
    case.check(
        "Open With opens a window and renders the PDF when Shaar had no window",
        delivery_wl.get("ok") and bool(reopened) and drawn_wl and page_num == "1",
        {"delivery": delivery_wl, "pixel": pixel_wl, "page_number": page_num},
    )


def quit_cleanly(case: OpenWithCase) -> int:
    old_pid = case.browser.pid
    case.browser.bring_to_front()
    time.sleep(0.5)
    quit_ok = case.browser.quit()
    if not quit_ok:
        case.browser.stop()
    case.check("control: Shaar quits before cold launch", quit_ok and not case.browser.running(), old_pid)
    time.sleep(1.5)
    return old_pid


def cold_launch_html(case: OpenWithCase, fixtures: dict[str, Path]) -> None:
    # Seed a known HTTP tab so we verify existing tabs are preserved across cold Open With.
    case.browser.open("/plain.html?name=before-cold-html", "before-cold-html")
    time.sleep(2.0)
    old_pid = quit_cleanly(case)
    case.shoot("before-cold-html")

    delivery = case.helper.open_files(case.browser.app, [fixtures["html_cold"]])
    new_pid = wait_until(case.browser.running, 30)
    case.browser.pid = new_pid or 0
    wait_until(lambda: ordinary_windows(case.browser), 30)
    time.sleep(3.5)
    case.look("after-cold-html")

    tabs = tab_titles(case.browser)
    cold_count = sum(HTML_COLD_TITLE in title for title in tabs)
    drawn, pixel = case.shows_colour(HTML_COLD_COLOUR, "cold-html-colour")
    front_pid = case.desktop.session()["frontmostPID"]

    case.check("LaunchServices launches Shaar for local HTML", delivery.get("ok") and bool(new_pid) and new_pid != old_pid,
               {"delivery": delivery, "old_pid": old_pid, "new_pid": new_pid})
    case.check("cold launch skips first-run setup and focuses Shaar",
               not case.browser.element("Skip Setup") and front_pid == case.browser.pid,
               {"front": front_pid, "shaar": case.browser.pid})
    case.check("cold launch opens the HTML file once without duplicates", cold_count == 1, tabs)
    case.check("cold launch preserves the existing HTTP tab", any("Plain page" in title for title in tabs), tabs)
    case.check("cold launch renders the local HTML file", drawn, pixel)


def cold_launch_pdf(case: OpenWithCase, fixtures: dict[str, Path]) -> None:
    old_pid = quit_cleanly(case)
    case.shoot("before-cold-pdf")

    delivery = case.helper.open_files(case.browser.app, [fixtures["pdf_cold"]])
    new_pid = wait_until(case.browser.running, 30)
    case.browser.pid = new_pid or 0
    wait_until(lambda: ordinary_windows(case.browser), 30)
    wait_until(lambda: pdf_page_number(case.browser) == "1", 20, 0.3)
    time.sleep(2.5)
    case.look("after-cold-pdf")

    tabs = tab_titles(case.browser)
    pdf_count = sum("cold-launch" in title.lower() for title in tabs)
    drawn, pixel = case.shows_colour(PDF_COLD_COLOUR, "cold-pdf-colour")
    page_num = pdf_page_number(case.browser)
    front_pid = case.desktop.session()["frontmostPID"]

    case.check("LaunchServices launches Shaar for local PDF", delivery.get("ok") and bool(new_pid) and new_pid != old_pid,
               {"delivery": delivery, "old_pid": old_pid, "new_pid": new_pid})
    case.check("cold launch focuses Shaar", front_pid == case.browser.pid, {"front": front_pid, "shaar": case.browser.pid})
    case.check("cold launch opens the PDF file once without duplicates", pdf_count == 1, tabs)
    case.check("cold launch renders PDF page 1 and reports Page number 1", drawn and page_num == "1",
               {"pixel": pixel, "page_number": page_num})


def dismiss_finder_menus(browser: Browser) -> None:
    """Presses Escape twice so both a nested submenu (Open With) and its parent menu (File) close."""
    for _ in range(2):
        press_key(browser, "escape")
        time.sleep(0.25)


def finder_gui_open_with(case: OpenWithCase, fixtures: dict[str, Path]) -> None:
    """Attempts real Finder GUI File -> Open With submenu on the local HTML file."""
    target_file = fixtures["html_finder"]
    before_tabs = tab_titles(case.browser)
    subprocess.run(["open", "-R", str(target_file)], check=True)
    finder_pid = wait_until(lambda: (case.desktop.call("pid", "com.apple.finder") or [0])[0], 10)
    if not finder_pid:
        case.not_tested("Finder GUI Open With submenu opens Shaar", "Finder process not available")
        return
    case.desktop.activate(finder_pid)
    time.sleep(1.5)
    case.shoot("finder-revealed")

    try:
        # Keep AX depth shallow while interacting with Finder's menu bar to avoid modal menu-tracking timeouts.
        finder_tree = case.desktop.tree(finder_pid, depth=5, include_menu_bar=True)
        file_menu = next(
            (n for n in walk(finder_tree) if n.get("role") == "AXMenuBarItem" and n.get("title") == "File" and "frame" in n),
            None,
        )
        if not file_menu:
            case.not_tested("Finder GUI Open With submenu opens Shaar", "Finder File menu bar item not found in AX tree")
            return
        case.desktop.click(*center(file_menu["frame"]))
        time.sleep(0.8)
        open_with_item = next(
            (n for n in walk(case.desktop.tree(finder_pid, depth=7, include_menu_bar=True))
             if n.get("role") == "AXMenuItem" and n.get("title") == "Open With" and "frame" in n),
            None,
        )
        if not open_with_item:
            dismiss_finder_menus(case.browser)
            case.not_tested("Finder GUI Open With submenu opens Shaar", "Finder File -> Open With menu item not available")
            return
        if open_with_item.get("enabled") is False:
            dismiss_finder_menus(case.browser)
            case.not_tested("Finder GUI Open With submenu opens Shaar", "Finder File -> Open With menu item is disabled")
            return

        open_with_center = center(open_with_item["frame"])
        case.desktop.move(*open_with_center)

        def submenu_entries() -> tuple[list[dict], list[str]]:
            menu_tree = case.desktop.tree(finder_pid, depth=9, include_menu_bar=True)
            submenu_node = next(
                (n for n in walk(menu_tree) if n.get("role") == "AXMenuItem" and n.get("title") == "Open With"),
                None,
            )
            items = [
                n for n in walk(submenu_node or {})
                if n.get("role") == "AXMenuItem" and n is not submenu_node and n.get("title")
            ]
            return items, [n["title"] for n in items]

        def populated(names: list[str]) -> bool:
            placeholders = {"Other…", "Other...", "App Store…", "App Store..."}
            return bool(names) and not all("fetching" in name.lower() or name in placeholders for name in names)

        submenu_items: list[dict] = []
        titles: list[str] = []
        deadline = time.monotonic() + 6.0
        while True:
            time.sleep(0.5)
            submenu_items, titles = submenu_entries()
            if populated(titles) or time.monotonic() >= deadline:
                break

        # Screenshot only while Finder menu is open (avoid depth-40 AX walk during modal menu tracking).
        case.shoot("finder-open-with-menu")
        case.evidence.save(case.name, "finder-open-with-items.json", titles)

        if not populated(titles):
            dismiss_finder_menus(case.browser)
            case.not_tested(
                "Finder GUI Open With submenu opens Shaar",
                f"Finder Open With submenu did not populate on the runner: {titles}",
            )
            return

        shaar_item = next((n for n in submenu_items if "shaar" in n["title"].lower() and "frame" in n), None)
        if not case.check("Finder Open With submenu lists Shaar", bool(shaar_item), titles):
            dismiss_finder_menus(case.browser)
            return

        # Move horizontally into the submenu first (L-shaped path) so diagonal movement does not cross
        # sibling items in the File menu and dismiss Open With before the click lands.
        shaar_x, shaar_y = center(shaar_item["frame"])
        case.desktop.move(shaar_x, open_with_center[1])
        time.sleep(0.15)
        case.desktop.click(shaar_x, shaar_y)
        wait_until(lambda: case.desktop.session()["frontmostPID"] == case.browser.pid, 10)
        wait_until(lambda: len(tab_titles(case.browser)) > len(before_tabs), 12)
        time.sleep(2.0)
        case.look("after-finder-gui")
        drawn, pixel = case.shows_colour(HTML_FINDER_COLOUR, "finder-gui-colour")
        case.check(
            "Finder GUI Open With opens the file in Shaar and draws it",
            case.desktop.session()["frontmostPID"] == case.browser.pid and drawn,
            {"pixel": pixel, "tabs": tab_titles(case.browser)},
        )
    finally:
        # Close any open Finder menus, close the Finder window, and return focus to Shaar.
        if finder_pid:
            case.desktop.activate(finder_pid)
            time.sleep(0.4)
            dismiss_finder_menus(case.browser)
            press_key(case.browser, "w", "cmd")
            time.sleep(0.5)
        if case.browser.running():
            case.browser.bring_to_front()


def run(browser: Browser, evidence: Evidence) -> None:
    fixtures = prepare_fixtures()
    try:
        with tempfile.TemporaryDirectory() as build_dir:
            helper = LaunchServicesHelper(Path(build_dir))
            cases = (
                ("LaunchServices Open With registration", check_registration),
                ("Open With local HTML while running", open_html_while_running),
                ("Open With local PDF while running", open_pdf_while_running),
                ("Open With multiple files in one event", open_multiple_files),
                ("Open With while hidden and windowless", open_while_hidden_and_windowless),
                ("Open With local HTML on cold launch", cold_launch_html),
                ("Open With local PDF on cold launch", cold_launch_pdf),
                ("Finder GUI Open With submenu", finder_gui_open_with),
            )
            for name, action in cases:
                case = OpenWithCase(browser, evidence, helper, name)
                try:
                    action(case, fixtures)
                except (BrowserError, DesktopError, subprocess.SubprocessError) as error:
                    case.look("stopped")
                    case.check("the case runs to its end", False, str(error))
                    if not browser.running():
                        browser.launch()
                    else:
                        browser.bring_to_front()
                finally:
                    if dismissed := dismiss_app_alerts(browser):
                        evidence.save(name, "dismissed-alerts.json", dismissed)
    finally:
        shutil.rmtree(FOLDER, ignore_errors=True)
