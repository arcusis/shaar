# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Real-window scenario for Native File Tabs (#4617).

Exercises opening Quick Look and Chromium local file tabs (docx, xlsx, csv, heic, README, avif,
15 MB log), verifying rendered per-tab content and filename-only address display, dark mode,
post-restart security-scoped bookmark survival + rendered content for docx and xlsx, and zero
new files in Downloads.
"""

from __future__ import annotations

import base64
from pathlib import Path
import struct
import subprocess
import time
import zipfile
import zlib

from browser import Browser
from desktop import center, remove, static_text, wait_until, walk
from evidence import Evidence
from scenarios.finder_open_with import (
    click_tab,
    current_address,
    dismiss_app_alerts,
    has_error_dialog,
)
from steps import Case, run_cases
from tabs import tab_count, titles


FIXTURE_DIR = Path.home() / "Shaar native file tabs fixtures"
DOWNLOADS = Path.home() / "Downloads"
README_MARKER = "Shaar local extensionless README fixture."
LARGE_LOG_MARKER = "shaar real-window file viewer 15MB log fixture"
FALLBACK_ERROR_MARKERS = (
    "Preview unavailable",
    "File not found",
    "Cannot read this file",
    "File is too large to preview",
)
TEAL_RGB = (24, 156, 104)
PNG_1X1 = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
)


def _write_minimal_zip(target: Path, entries: dict[str, str]) -> None:
    with zipfile.ZipFile(target, "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for name, content in entries.items():
            archive.writestr(name, content)


def _make_solid_png(target: Path, rgb: tuple[int, int, int], size: int = 256) -> None:
    def chunk(tag: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    raw = b"".join(b"\x00" + bytes(rgb) * size for _ in range(size))
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)
    target.write_bytes(
        b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
    )


def prepare_fixtures() -> dict[str, Path]:
    remove(FIXTURE_DIR)
    FIXTURE_DIR.mkdir(parents=True, exist_ok=True)
    files: dict[str, Path] = {}

    docx = FIXTURE_DIR / "report.docx"
    _write_minimal_zip(docx, {
        "[Content_Types].xml": (
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Default Extension="xml" ContentType="application/xml"/>'
            '<Override PartName="/word/document.xml"'
            ' ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
            "</Types>"
        ),
        "_rels/.rels": (
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1"'
            ' Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument"'
            ' Target="word/document.xml"/></Relationships>'
        ),
        "word/document.xml": (
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
            "<w:body><w:p><w:r><w:t>Shaar File Viewer DOCX Fixture</w:t></w:r></w:p></w:body></w:document>"
        ),
    })
    files["docx"] = docx

    xlsx = FIXTURE_DIR / "budget.xlsx"
    _write_minimal_zip(xlsx, {
        "[Content_Types].xml": (
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            '<Default Extension="xml" ContentType="application/xml"/>'
            '<Override PartName="/xl/workbook.xml"'
            ' ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
            '<Override PartName="/xl/worksheets/sheet1.xml"'
            ' ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
            "</Types>"
        ),
        "_rels/.rels": (
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1"'
            ' Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument"'
            ' Target="xl/workbook.xml"/></Relationships>'
        ),
        "xl/workbook.xml": (
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"'
            ' xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
            '<sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>'
        ),
        "xl/_rels/workbook.xml.rels": (
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
            '<Relationship Id="rId1"'
            ' Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet"'
            ' Target="worksheets/sheet1.xml"/></Relationships>'
        ),
        "xl/worksheets/sheet1.xml": (
            '<?xml version="1.0" encoding="UTF-8"?>'
            '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
            '<sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>Total</t></is></c>'
            '<c r="B1"><v>42</v></c></row></sheetData></worksheet>'
        ),
    })
    files["xlsx"] = xlsx

    csv = FIXTURE_DIR / "table.csv"
    csv.write_text("item,amount\nalpha,10\nbeta,20\n", encoding="utf-8")
    files["csv"] = csv

    readme = FIXTURE_DIR / "README"
    readme.write_text(f"{README_MARKER}\n", encoding="utf-8")
    files["readme"] = readme

    source_png = FIXTURE_DIR / "_swatch.png"
    _make_solid_png(source_png, TEAL_RGB, size=256)
    heic = FIXTURE_DIR / "photo.heic"
    convert = subprocess.run(
        ["sips", "-s", "format", "heic", str(source_png), "--out", str(heic)],
        check=False,
        capture_output=True,
    )
    if convert.returncode != 0 or not heic.exists():
        heic.write_bytes(source_png.read_bytes())
    files["heic"] = heic

    avif = FIXTURE_DIR / "photo.avif"
    avif.write_bytes(source_png.read_bytes() if source_png.exists() else PNG_1X1)
    files["avif"] = avif
    remove(source_png)

    large_log = FIXTURE_DIR / "large-15mb.log"
    line = f"2026-12-30T12:00:00Z INFO {LARGE_LOG_MARKER}\n".encode("utf-8")
    large_log.write_bytes(line * ((15 * 1024 * 1024) // len(line) + 1))
    files["large_log"] = large_log

    return files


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


def open_file_in_browser(browser: Browser, path: Path) -> None:
    before = tab_count(browser)
    subprocess.run(["open", "-a", browser.app, str(path)], check=True)
    wait_until(lambda: tab_count(browser) > before or dismiss_app_alerts(browser), 15, 0.25)
    time.sleep(1.0)


def native_viewer_node(case: Case) -> dict | None:
    return next(
        (
            node
            for node in walk(case.desktop.tree(case.browser.pid))
            if node.get("label") in ("File viewer", "מציג קבצים") and "frame" in node
        ),
        None,
    )


def window_text(case: Case) -> str:
    return static_text(case.desktop.tree(case.browser.pid))


def has_fallback_error(text: str) -> bool:
    return any(marker in text for marker in FALLBACK_ERROR_MARKERS)


def verify_native_quicklook_tab(case: Case, filename: str, shot_label: str) -> None:
    clicked = click_tab(case, filename)
    viewer = wait_until(lambda: native_viewer_node(case), 12, 0.4)
    address = current_address(case.browser)
    text = window_text(case)
    frame = viewer.get("frame", {}) if viewer else {}
    rendered = bool(viewer) and frame.get("width", 0) >= 200 and frame.get("height", 0) >= 150
    case.shoot(shot_label)
    case.check(
        f"{shot_label}: {filename} renders in native Quick Look viewer without fallback error",
        clicked and rendered and not has_fallback_error(text) and not has_error_dialog(case.browser),
        {
            "clicked": clicked,
            "frame": frame,
            "address": address,
            "fallback_error": has_fallback_error(text),
        },
    )
    case.check(
        f"{shot_label}: address bar shows filename {filename}",
        filename in address.get("shown", "") or filename in address.get("full", ""),
        address,
    )


def verify_chromium_text_tab(case: Case, filename: str, expected_text: str, shot_label: str) -> None:
    clicked = click_tab(case, filename)
    matched = wait_until(lambda: expected_text in window_text(case), 12, 0.4)
    address = current_address(case.browser)
    case.shoot(shot_label)
    case.check(
        f"{shot_label}: {filename} renders expected text content in Chromium tab",
        clicked and bool(matched) and not has_error_dialog(case.browser),
        {"clicked": clicked, "matched": bool(matched), "address": address},
    )


def _is_teal_swatch(pixel: list[int]) -> bool:
    return len(pixel) >= 3 and pixel[1] > pixel[0] + 40 and pixel[1] > pixel[2] + 20


def _content_center_points(window: dict) -> list[tuple[float, float]]:
    """Center of the Chromium page viewport (accounting for the left sidebar) and window center."""
    frame = window["frame"]
    sidebar_width = 250.0
    content_x = frame["x"] + sidebar_width + max(0.0, frame["width"] - sidebar_width) / 2.0
    content_y = frame["y"] + 48.0 + max(0.0, frame["height"] - 48.0) / 2.0
    return [
        (content_x, content_y),
        (frame["x"] + frame["width"] / 2.0, center(frame)[1]),
    ]


def verify_chromium_image_tab(case: Case, filename: str, shot_label: str) -> None:
    clicked = click_tab(case, filename)
    seen: list[list[int]] = []
    probe = case.path("probe.png")

    def shown() -> bool:
        window = next(iter(case.browser.large_windows()), None)
        if not window:
            return False
        case.desktop.screenshot(probe)
        seen[:] = case.desktop.pixels(probe, _content_center_points(window))
        return any(_is_teal_swatch(pixel) for pixel in seen)

    drawn = bool(wait_until(shown, 12, 0.5))
    remove(probe)
    case.shoot(shot_label)
    address = current_address(case.browser)
    text = window_text(case)
    case.check(
        f"{shot_label}: {filename} renders image pixels without fallback error",
        clicked and drawn and not has_fallback_error(text) and not has_error_dialog(case.browser),
        {"clicked": clicked, "drawn": drawn, "pixels": seen, "address": address},
    )


def native_file_tabs_and_restart(case: Case, files: dict[str, Path]) -> None:
    downloads_before = {p.name for p in DOWNLOADS.iterdir()} if DOWNLOADS.exists() else set()
    case.browser.open("/plain.html?name=file-tabs-base", "file-tabs-base")

    for key in ("docx", "xlsx", "csv", "heic", "readme", "avif", "large_log"):
        open_file_in_browser(case.browser, files[key])

    case.shoot("native-file-tabs-light")
    case.check("native file tabs opened in tab strip", tab_count(case.browser) >= 8, titles(case.browser))

    # Per-tab rendered content checks before restart.
    verify_native_quicklook_tab(case, "report.docx", "tab-docx-light")
    verify_native_quicklook_tab(case, "budget.xlsx", "tab-xlsx-light")
    verify_native_quicklook_tab(case, "table.csv", "tab-csv-light")
    verify_native_quicklook_tab(case, "photo.heic", "tab-heic-light")
    verify_chromium_text_tab(case, "README", README_MARKER, "tab-readme-light")
    verify_chromium_image_tab(case, "photo.avif", "tab-avif-light")
    verify_chromium_text_tab(case, "large-15mb.log", LARGE_LOG_MARKER, "tab-large-log-light")

    # Dark mode capture on a Quick Look tab.
    click_tab(case, "report.docx")
    time.sleep(0.8)
    try:
        set_dark_mode(True)
        case.shoot("native-file-tabs-dark")
    finally:
        set_dark_mode(False)

    # Restart to verify security-scoped bookmark survival and rendered content for docx & xlsx.
    time.sleep(2.5)
    old_pid = case.browser.pid
    if not case.browser.quit():
        case.browser.stop()
    case.browser.launch()
    time.sleep(3.0)
    case.shoot("native-file-tabs-after-restart")
    case.check(
        "relaunch starts fresh process and retains file tabs",
        case.browser.pid != old_pid and tab_count(case.browser) >= 8,
        {"old_pid": old_pid, "new_pid": case.browser.pid, "tabs": titles(case.browser)},
    )

    verify_native_quicklook_tab(case, "report.docx", "after-restart-docx")
    verify_native_quicklook_tab(case, "budget.xlsx", "after-restart-xlsx")

    downloads_after = {p.name for p in DOWNLOADS.iterdir()} if DOWNLOADS.exists() else set()
    new_downloads = sorted(downloads_after - downloads_before)
    case.check(
        "opening native file tabs creates nothing new in Downloads",
        not new_downloads,
        new_downloads,
    )


def run(browser: Browser, evidence: Evidence) -> None:
    files = prepare_fixtures()
    try:
        run_cases(
            browser,
            evidence,
            {
                "native-file-tabs-and-restart": lambda case: native_file_tabs_and_restart(case, files),
            },
        )
    finally:
        set_dark_mode(False)
        remove(FIXTURE_DIR)
