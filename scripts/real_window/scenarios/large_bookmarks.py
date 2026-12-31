# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""50,000 bookmarks in nested folders: import, list in order, search, edit, export (#4347, #4509).

Generates a deterministic Netscape HTML bookmarks file with 50,000 invented bookmarks inside nested
folders, imports it through the real Bookmarks window, verifies listing order, checks that search
keeps results visible while typing, edits one bookmark, exports the HTML, recounts all 50,000
bookmarks in order, and records wall-clock timings for import, open, search, edit, and export.
"""

from __future__ import annotations

import json
from pathlib import Path
import time

from browser import Browser, BrowserError
from desktop import center, remove, static_text, wait_until, walk
from evidence import Evidence
from scenarios.arc_import import choose_browser, wait_for_library_import, wait_for_text, window_text, words
from scenarios.save_and_open import BookmarksReader, EXPORT, bookmark_rows, bookmarks_html
from scenarios.session import press, press_key
from steps import Case, app_nodes, go_to, run_cases, save_in_panel, wait_for_file, wait_for_new_window, with_new_profile


FOLDER = Path.home() / "Shaar large bookmarks proof"
TOP_FOLDERS = 50
SUBFOLDERS = 10
PER_FOLDER = 100
TOTAL_BOOKMARKS = TOP_FOLDERS * SUBFOLDERS * PER_FOLDER
BASE_DATE = 1_700_000_000
TARGET_NUMBER = 37_429
TARGET_TITLE = f"Bookmark {TARGET_NUMBER:05d}"
TARGET_PREFIX = f"Bookmark {TARGET_NUMBER // 10:04d}"
TARGET_SUFFIX = str(TARGET_NUMBER % 10)
EDITED_TITLE = f"{TARGET_TITLE} Edited"


def generate_bookmarks(
    top_folders: int = TOP_FOLDERS,
    subfolders: int = SUBFOLDERS,
    per_folder: int = PER_FOLDER,
) -> list[tuple[int, str, str | None, int]]:
    """Deterministic invented nested bookmark tree: top folders -> subfolders -> bookmarks."""
    entries: list[tuple[int, str, str | None, int]] = []
    bookmark_index = 0
    date = BASE_DATE
    for top in range(1, top_folders + 1):
        entries.append((0, f"Folder {top:02d}", None, date))
        date += 1
        for sub in range(1, subfolders + 1):
            entries.append((1, f"Sub {top:02d}-{sub:02d}", None, date))
            date += 1
            for _ in range(per_folder):
                bookmark_index += 1
                entries.append((
                    2,
                    f"Bookmark {bookmark_index:05d}",
                    f"https://b.example/{bookmark_index:05d}",
                    date,
                ))
                date += 1
    return entries


def count_bookmarks(entries: list[tuple]) -> int:
    return sum(1 for _, _, address, _ in entries if address is not None)


def with_edited_bookmark(
    entries: list[tuple[int, str, str | None, int]],
    old_title: str = TARGET_TITLE,
    new_title: str = EDITED_TITLE,
) -> list[tuple[int, str, str | None, int]]:
    return [
        (depth, new_title if name == old_title and address is not None else name, address, added)
        for depth, name, address, added in entries
    ]


def structural_entries(entries: list[tuple]) -> list[tuple[int, str, str | None]]:
    """Depth, name, and address in exact tree order (ignores timestamp updates on edit)."""
    return [(depth, name, address) for depth, name, address, _ in entries]


def bookmark_count_phrases(total: int) -> tuple[str, ...]:
    plain = f"{total} bookmarks"
    grouped = f"{total:,} bookmarks"
    return (grouped, plain) if grouped != plain else (plain,)


def rows_in_order(visible_rows: list[str], expected_prefix: list[str]) -> bool:
    """Checks that expected nested items appear consecutively in order (after sheet buttons like Done)."""
    if not expected_prefix:
        return True
    start = next((i for i, row in enumerate(visible_rows) if row.startswith(expected_prefix[0])), None)
    if start is None or len(visible_rows) - start < len(expected_prefix):
        return False
    return all(row.startswith(name) for row, name in zip(visible_rows[start:], expected_prefix))


def _matches_control(node: dict, role: str, text: str) -> bool:
    if node.get("role") != role:
        return False
    return any(str(node.get(key) or "") == text for key in ("label", "title", "value", "description"))


def find_bookmark_row_node(case: Case, title: str) -> dict | None:
    sheet = case.desktop.sheet(case.browser.pid) or {}
    for node in walk(sheet):
        if node.get("role") == "AXButton" and str(node.get("label") or "").startswith(title):
            frame = node.get("frame")
            if frame and frame.get("width", 0) > 0 and frame.get("height", 0) > 0:
                return node
    return None


def wait_for_import_preview(case: Case, total: int, timeout: float = 30) -> bool:
    targets = tuple(f"Shaar will copy {phrase} from Chrome." for phrase in bookmark_count_phrases(total))
    return bool(wait_until(lambda: any(target in window_text(case) for target in targets), timeout, 0.3))


def wait_for_import_complete(case: Case, total: int, timeout: float = 180) -> bool:
    phrases = bookmark_count_phrases(total)
    return bool(wait_until(
        lambda: any(wait_for_library_import(case, phrase, 0.5) for phrase in phrases),
        timeout,
        0.5,
    ))


def open_bookmarks_timed(case: Case, expected_first: str, timeout: float = 60) -> tuple[float, list[str]]:
    started = time.monotonic()
    press_key(case.browser, "b", "cmd+alt")
    if not wait_until(lambda: case.desktop.sheet(case.browser.pid), 10, 0.3):
        raise BrowserError("Option-Command-B did not open the Bookmarks window")
    def ready_rows() -> list[str] | None:
        found = bookmark_rows(case)
        return found if any(r.startswith(expected_first) for r in found) else None

    rows = wait_until(ready_rows, timeout, 0.3)
    elapsed = round(time.monotonic() - started, 3)
    case.look("bookmarks-window-50k")
    return elapsed, rows or bookmark_rows(case)


def search_while_keeping_results(case: Case) -> tuple[float, bool, list[str]]:
    """Searches for TARGET_PREFIX, then types TARGET_SUFFIX and checks results stay visible while typing."""
    press(case.browser, "Search Bookmarks", "AXTextField")
    case.desktop.key("a", "cmd")
    started = time.monotonic()
    case.desktop.type(TARGET_PREFIX)
    def target_rows() -> list[str] | None:
        found = bookmark_rows(case)
        return found if any(r.startswith(TARGET_TITLE) for r in found) else None

    initial_rows = wait_until(target_rows, 30, 0.2)
    search_seconds = round(time.monotonic() - started, 3)
    if not initial_rows:
        raise BrowserError(f"Search for {TARGET_PREFIX!r} did not show {TARGET_TITLE!r}")
    case.look("search-prefix")

    # Type the final digit and sample immediately: previous results must stay visible (#4509), never empty.
    case.desktop.type(TARGET_SUFFIX)
    stayed_visible = True
    narrowed: list[str] = []
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        sheet = case.desktop.sheet(case.browser.pid) or {}
        text = static_text(sheet)
        rows = bookmark_rows(case)
        if "No matches" in text or not rows:
            stayed_visible = False
        matching = [r for r in rows if r.startswith(TARGET_PREFIX)]
        if matching and all(r.startswith(TARGET_TITLE) for r in matching):
            narrowed = matching
            break
        time.sleep(0.1)
    case.look("search-narrowed")
    return search_seconds, stayed_visible and bool(narrowed), narrowed


def edit_target_bookmark(case: Case) -> tuple[float, bool]:
    """Right-clicks the searched bookmark, edits its title, saves, and times the edit."""
    row = wait_until(lambda: find_bookmark_row_node(case, TARGET_TITLE), 10, 0.2)
    if not row:
        raise BrowserError(f"Row for {TARGET_TITLE!r} is not visible to edit")
    case.desktop.right_click(*center(row["frame"]))
    edit_item = wait_until(
        lambda: next((n for n in app_nodes(case) if _matches_control(n, "AXMenuItem", "Edit\u2026")), None),
        8,
        0.2,
    )
    if not edit_item:
        raise BrowserError("Bookmark context menu has no Edit… item")
    case.desktop.click(*center(edit_item["frame"]))
    name_field = wait_until(
        lambda: next((n for n in app_nodes(case) if _matches_control(n, "AXTextField", "Name")), None),
        10,
        0.2,
    )
    if not name_field:
        raise BrowserError("Edit bookmark sheet has no Name field")
    started = time.monotonic()
    case.desktop.click(*center(name_field["frame"]))
    case.desktop.key("a", "cmd")
    case.desktop.type(EDITED_TITLE)
    press(case.browser, "Save", "AXButton")
    if not wait_until(lambda: case.desktop.sheet(case.browser.pid) is None, 15, 0.2):
        raise BrowserError("Bookmark editor sheet did not close after Save")
    elapsed = round(time.monotonic() - started, 3)
    # BookmarkEditor replaces the LibraryPanel sheet; reopen Bookmarks to verify the edit and export.
    press_key(case.browser, "b", "cmd+alt")
    if not wait_until(lambda: case.desktop.sheet(case.browser.pid), 10, 0.2):
        raise BrowserError("Option-Command-B did not reopen the Bookmarks window after edit")
    search_field = wait_until(
        lambda: next((n for n in app_nodes(case) if n.get("role") == "AXTextField"), None),
        10,
        0.2,
    )
    if search_field:
        case.desktop.click(*center(search_field["frame"]))
        case.desktop.key("a", "cmd")
        case.desktop.type(EDITED_TITLE)
    updated = bool(wait_until(
        lambda: any(r.startswith(EDITED_TITLE) for r in bookmark_rows(case)),
        20,
        0.2,
    ))
    case.look("bookmark-edited")
    return elapsed, updated


def fifty_thousand_bookmarks(case: Case) -> None:
    if not case.browser.knows_setting(EXPORT):
        case.not_tested("fifty thousand bookmarks round-trip", "this build cannot export bookmarks")
        return

    entries = generate_bookmarks()
    html = bookmarks_html(entries)
    parsed_source = BookmarksReader(html).entries
    case.check("control: generated HTML holds exactly 50,000 bookmarks in nested folders",
               count_bookmarks(parsed_source) == TOTAL_BOOKMARKS and parsed_source == entries,
               {"bookmarks": count_bookmarks(parsed_source), "total_entries": len(parsed_source)})

    source = FOLDER / "bookmarks-50k.html"
    source.write_text(html, encoding="utf-8")

    # Open Bookmarks window on a clean profile and import the 50,000-bookmark file.
    press_key(case.browser, "b", "cmd+alt")
    if not wait_until(lambda: case.desktop.sheet(case.browser.pid), 10, 0.3):
        raise BrowserError("Option-Command-B did not open the Bookmarks window")
    initial_rows = bookmark_rows(case)
    case.check("control: a new profile has none of the generated bookmarks",
               not any(r.startswith(("Folder 01", "Bookmark 00001")) for r in initial_rows),
               initial_rows[:5])

    choose_browser(case, "Chrome")
    if not wait_for_text(case, "No Chrome data on this Mac."):
        raise BrowserError("The import does not say that this Mac has no Chrome")
    wait_for_new_window(case, lambda: press(case.browser, "Choose a File\u2026", "AXButton"))
    go_to(case, source)
    case.look("import-50k-panel")
    case.desktop.key("return")

    offered = wait_for_import_preview(case, TOTAL_BOOKMARKS)
    case.look("import-50k-preview")
    case.check("import preview reports 50,000 bookmarks", offered, window_text(case))

    t_import = time.monotonic()
    press(case.browser, "Import", "AXButton")
    arrived = wait_for_import_complete(case, TOTAL_BOOKMARKS, timeout=180)
    import_seconds = round(time.monotonic() - t_import, 3)
    case.look("import-50k-done")
    case.check("all 50,000 bookmarks finish importing", arrived, {"import_seconds": import_seconds})

    press(case.browser, words(case)["done"], "AXButton")
    time.sleep(1.5)

    open_seconds, listed_rows = open_bookmarks_timed(case, "Folder 01")
    expected_head = ["Folder 01", "Sub 01-01", "Bookmark 00001", "Bookmark 00002", "Bookmark 00003"]
    case.check("Bookmarks window lists the nested folders and bookmarks in order without error",
               rows_in_order(listed_rows, expected_head),
               {"open_seconds": open_seconds, "head": listed_rows[:6]})

    search_seconds, search_ok, matched_rows = search_while_keeping_results(case)
    case.check("search finds the target bookmark and keeps results visible while typing",
               search_ok,
               {"search_seconds": search_seconds, "matched": matched_rows})

    edit_seconds, edited_ok = edit_target_bookmark(case)
    case.check("editing a bookmark updates its title in the Bookmarks window",
               edited_ok,
               {"edit_seconds": edit_seconds})

    wait_for_new_window(case, lambda: press(case.browser, EXPORT, "AXButton"))
    save_in_panel(case, FOLDER / "exported-50k")
    t_export = time.monotonic()
    exported_file = FOLDER / "exported-50k.html"
    exported_bytes = wait_for_file(exported_file, timeout=90)
    export_seconds = round(time.monotonic() - t_export, 3)
    case.look("exported-50k")

    exported = BookmarksReader(exported_bytes.decode("utf-8")).entries if exported_bytes else []
    expected = with_edited_bookmark(entries)
    exported_count = count_bookmarks(exported)
    case.check("exported HTML contains exactly 50,000 bookmarks",
               exported_count == TOTAL_BOOKMARKS,
               {"exported_bookmarks": exported_count, "expected": TOTAL_BOOKMARKS})
    case.check("all 50,000 bookmarks and nested folders are exported in exact order with the edited bookmark",
               structural_entries(exported) == structural_entries(expected),
               {"exported_total": len(exported), "expected_total": len(expected)})

    timings = {
        "bookmarks": TOTAL_BOOKMARKS,
        "folders": TOP_FOLDERS + TOP_FOLDERS * SUBFOLDERS,
        "import_seconds": import_seconds,
        "open_seconds": open_seconds,
        "search_seconds": search_seconds,
        "edit_seconds": edit_seconds,
        "export_seconds": export_seconds,
    }
    case.save("timings.json", timings)
    print(f"Large bookmarks timings (s): {json.dumps(timings)}", flush=True)


def run(browser: Browser, evidence: Evidence) -> None:
    remove(FOLDER)
    FOLDER.mkdir(parents=True, exist_ok=True)
    try:
        run_cases(browser, evidence, {
            "fifty thousand bookmarks in nested folders": with_new_profile(fifty_thousand_bookmarks),
        })
    finally:
        remove(FOLDER)
