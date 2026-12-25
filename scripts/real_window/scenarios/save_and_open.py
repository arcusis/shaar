# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Save Page and Open File through their shortcuts and panels, and a bookmarks file that goes in and out.

The bookmarks go through the engine twice: an import, an export, an import into another profile and an export there.
Each exported file must hold the same folders, names, addresses and dates. A build without the command is not tested.
"""

from __future__ import annotations

from collections.abc import Callable
import email
import email.policy
from html import escape
from html.parser import HTMLParser
from pathlib import Path
import time

from browser import Browser, BrowserError
from desktop import center, near_colour, remove, static_text, wait_until, walk
from evidence import Evidence
from scenarios.arc_import import wait_for_text, window_text
from scenarios.session import choose_menu, press, press_key
from site_server import PAGES
from steps import (Case, app_nodes, go_to, run_cases, save_in_panel, wait_for_control, wait_for_file,
                   wait_for_new_window, with_new_profile)
from tabs import ROW, tab_count


FOLDER = Path.home() / "Shaar saved pages"
TEXT = "The kestrel waits by the harbour wall."
STYLESHEET_COLOUR, LOCAL_COLOUR, SECOND_LOCAL_COLOUR = (40, 160, 90), (40, 80, 200), (180, 50, 140)
SINGLE_FILE, HTML_ONLY = "Web Page, Single File", "Web Page, HTML Only"
NAME_FIELD = "saveAsNameTextField"  # Every save panel has it, whatever format is chosen.
LOCAL_PAGES = {"first.html": "First local page", "second.html": "Second local page"}
LOCAL_COLOURS = {"first.html": LOCAL_COLOUR, "second.html": SECOND_LOCAL_COLOUR}
HEBREW_PAGE = {"עמוד מקומי.html": "Local page with a Hebrew name"}
OPEN_FAILURE_NOTICE = "This tab could not be opened. Try reloading it."
EXPORT, SECOND_SPACE = "Export Bookmarks\u2026", "Work"
# Depth, name, address of a page or None for a folder, and the second in which it was added.
BOOKMARKS = [
    (0, "Harbour & <quay>", None, 1_600_000_000),
    (1, "Tide \"table\"", "https://tides.example/?day=1&place=quay", 1_600_000_100),
    (1, "Nothing here yet", None, 1_600_000_200),
    (0, "Same name", None, 1_610_000_000),
    (1, "In the first", "https://first.example/", 1_610_000_100),
    (0, "Same name", None, 1_620_000_000),
    (1, "In the second", "https://second.example/", 1_620_000_100),
    (0, "\u05e7\u05e8\u05d9\u05d0\u05d4 \U0001f4da", "https://reading.example/", 1_700_000_000),
]


def open_save_panel(case: Case) -> None:
    page = case.name.replace(" ", "-")
    case.browser.open(f"/save.html?name={page}", page)
    case.desktop.key("s", "cmd+ctrl")
    wait_for_control(case, SINGLE_FILE)
    time.sleep(1)
    case.look("panel")


def parts(content: bytes) -> dict[str, bytes]:
    """The files inside a saved single-file page, by type."""
    message = email.message_from_bytes(content, policy=email.policy.default)
    return {part.get_content_type(): part.get_payload(decode=True) for part in message.walk()
            if not part.is_multipart()}


def single_file(case: Case) -> None:
    open_save_panel(case)
    save_in_panel(case, FOLDER / "single")
    content = wait_for_file(FOLDER / "single.mht")
    time.sleep(1)
    case.look("saved")
    files = parts(content)
    case.check("the file holds the page's text", TEXT.encode() in files.get("text/html", b""), sorted(files))
    case.check("the file holds the stylesheet", b"40, 160, 90" in files.get("text/css", b""))
    case.check("the file holds the same picture", files.get("image/png") == (PAGES / "save.png").read_bytes())
    case.check("control: text that is not on the page is not found",
               bool(content) and b"another harbour" not in content and b"image/jpeg" not in content)


def choose_html(case: Case) -> bool:
    """Selects the other format and returns to the name. Gives whether the panel then shows that format."""
    case.browser.click_control(SINGLE_FILE)
    time.sleep(1)
    case.shoot("formats")
    case.desktop.type(HTML_ONLY)
    case.desktop.key("return")
    time.sleep(1)
    chosen = bool(case.browser.element(HTML_ONLY))
    name = next((node for node in app_nodes(case) if node.get("identifier") == NAME_FIELD), None)
    if not name:
        raise BrowserError("The save panel has no file name field")
    case.desktop.click(*center(name["frame"]))
    return chosen


def html_only(case: Case) -> None:
    open_save_panel(case)
    case.check("the panel takes the other format", choose_html(case))
    save_in_panel(case, FOLDER / "source")
    content = wait_for_file(FOLDER / "source.html")
    time.sleep(1)
    case.look("saved")
    case.check("the file is the page's own HTML", content == (PAGES / "save.html").read_bytes(), len(content))


def cancelled(case: Case) -> None:
    before = sorted(path.name for path in FOLDER.iterdir())
    open_save_panel(case)
    case.desktop.key("escape")
    closed = wait_until(lambda: not case.browser.element(SINGLE_FILE), 5)
    time.sleep(1)
    case.shoot("cancelled")
    case.check("Cancel closes the panel and saves nothing",
               bool(closed) and before == sorted(path.name for path in FOLDER.iterdir()), before)


def shows_colour(case: Case, colour: tuple[int, int, int], name: str) -> bool:
    frame = case.browser.window()["frame"]
    got = case.desktop.pixels(case.shoot(name), [(frame["x"] + frame["width"] - 60, center(frame)[1])])[0]
    return near_colour(got, colour, 12)


def choose_files(case: Case, path: Path, select_all: bool = False) -> None:
    """Command-O, then one file, or every file beside it."""
    wait_for_new_window(case, lambda: case.desktop.key("o", "cmd"))
    go_to(case, path)
    if select_all:
        case.desktop.key("a", "cmd")
        time.sleep(1)
    case.look("panel")


def check_file_page(
    case: Case, text: str, colour: tuple[int, int, int], reload_on_failure: bool = True
) -> bool:
    """Waits longer than a slow start needs, then looks at the page itself."""
    found = wait_until(lambda: case.browser.element(text), 12, 0.5)
    time.sleep(1)
    case.look("opened")
    shown = shows_colour(case, colour, "colour")
    opened = case.check(f"the file is on screen ({text})", bool(found) and shown,
                        {"element found": bool(found), "colour matched": shown})
    if not opened and reload_on_failure:
        case.desktop.key("r", "cmd")
        time.sleep(5)
        case.look("reloaded")
        print(f"After Reload the file is on screen: {shows_colour(case, colour, 'reloaded-colour')}", flush=True)
    return opened


def write_pages(folder: Path, pages: dict[str, str],
                colours: dict[str, tuple[int, int, int]] | None = None) -> Path:
    """Local pages with distinct colours when provided. Returns the first one."""
    folder.mkdir()
    for name, text in pages.items():
        colour = (colours or {}).get(name, LOCAL_COLOUR)
        (folder / name).write_text(
            f"<!DOCTYPE html><meta charset=utf-8><title>{text}</title>"
            f"<body style='background:rgb{colour};font:24px system-ui'>{text}", encoding="utf-8")
    return folder / next(iter(pages))


def open_panel_chrome(tree: dict) -> tuple[list[str], list[str]]:
    """Buttons and upload-worded title, prompt or button text from the open panel chrome only."""
    panel = next(
        (child for child in tree.get("children", [])
         if child.get("identifier") == "open-panel" or child.get("subrole") == "AXDialog"),
        None,
    )
    if not panel:
        return [], []
    buttons: list[str] = []
    upload: list[str] = []

    def inspect(node: dict) -> None:
        role = node.get("role")
        if role in ("AXBrowser", "AXOutline"):
            return
        if role == "AXButton" and node.get("title"):
            buttons.append(node["title"])
        if role in ("AXWindow", "AXSheet", "AXDialog", "AXButton", "AXStaticText"):
            for text in (node.get("title"), node.get("value")):
                if isinstance(text, str) and "upload" in text.lower():
                    upload.append(text)
        for child in node.get("children", []):
            inspect(child)

    inspect(panel)
    return buttons, upload


def check_notice_clears_on_switch(case: Case, tab_label: str, file_opened: bool) -> None:
    """When a file tab fails to open, switching to a working tab clears the tab-scoped notice."""
    name = "a failed-tab notice clears when switching to another tab"
    if file_opened:
        case.not_tested(name, "file opened cleanly")
        return
    if not wait_until(lambda: case.browser.element(OPEN_FAILURE_NOTICE), 5, 0.3):
        case.check(name, False, "open-failure notice did not appear")
        return
    target = next(
        (node for node in case.browser.elements(ROW)
         if (node.get("label") or "").startswith(tab_label) and node.get("frame")),
        None,
    )
    if not target:
        case.check(name, False, f"tab {tab_label!r} not found")
        return
    case.desktop.click(*center(target["frame"]))
    cleared = wait_until(lambda: not case.browser.element(OPEN_FAILURE_NOTICE), 3, 0.3)
    time.sleep(0.5)
    case.look("switched-from-failed-tab")
    case.check(name, bool(cleared))


def check_notice_clears_on_close(case: Case, file_opened: bool) -> None:
    """When a file tab fails to open, closing that tab clears the tab-scoped notice."""
    name = "a failed-tab notice clears when closing the failed tab"
    if file_opened:
        case.not_tested(name, "file opened cleanly")
        return
    if not wait_until(lambda: case.browser.element(OPEN_FAILURE_NOTICE), 5, 0.3):
        case.check(name, False, "open-failure notice did not appear")
        return
    case.desktop.key("w", "cmd")
    cleared = wait_until(lambda: not case.browser.element(OPEN_FAILURE_NOTICE), 3, 0.3)
    time.sleep(0.5)
    case.look("closed-failed-tab")
    case.check(name, bool(cleared))


def open_one_file(case: Case) -> None:
    case.browser.open("/plain.html?name=before-one", "before-one")
    case.check("control: the page before has another colour", not shows_colour(case, LOCAL_COLOUR, "before"))
    tabs = tab_count(case.browser)
    choose_files(case, write_pages(FOLDER / "one", {"first.html": LOCAL_PAGES["first.html"]}))
    buttons, upload = open_panel_chrome(case.desktop.tree(case.browser.pid))
    case.check("the panel offers to open, not to upload", "Open" in buttons and not upload,
               {"buttons": buttons, "upload": upload})
    case.desktop.key("return")
    opened = check_file_page(case, LOCAL_PAGES["first.html"], LOCAL_COLOUR, reload_on_failure=False)
    case.check("the file gets a tab", tab_count(case.browser) == tabs + 1, [tabs, tab_count(case.browser)])
    check_notice_clears_on_switch(case, "Plain page", opened)


def open_two_files(case: Case) -> None:
    case.browser.open("/plain.html?name=before-two", "before-two")
    tabs = tab_count(case.browser)
    choose_files(case, write_pages(FOLDER / "two", LOCAL_PAGES, LOCAL_COLOURS), select_all=True)
    case.desktop.key("return")
    check_file_page(case, LOCAL_PAGES["second.html"], SECOND_LOCAL_COLOUR)
    case.check("each file gets a tab", tab_count(case.browser) == tabs + 2, [tabs, tab_count(case.browser)])


def open_hebrew_name(case: Case) -> None:
    case.browser.open("/plain.html?name=before-hebrew", "before-hebrew")
    tabs = tab_count(case.browser)
    choose_files(case, write_pages(FOLDER / "hebrew", HEBREW_PAGE))
    case.desktop.key("return")
    opened = check_file_page(case, next(iter(HEBREW_PAGE.values())), LOCAL_COLOUR, reload_on_failure=False)
    case.check("the file gets a tab", tab_count(case.browser) == tabs + 1, [tabs, tab_count(case.browser)])
    check_notice_clears_on_close(case, opened)


def open_saved_page(case: Case) -> None:
    """The saved copy has to look the same without the server."""
    if not (FOLDER / "single.mht").is_file():
        case.not_tested("the saved page opens", "no page was saved")
        return
    case.browser.open("/plain.html?name=before-saved", "before-saved")
    case.check("control: the page before has another colour", not shows_colour(case, STYLESHEET_COLOUR, "before"))
    choose_files(case, FOLDER / "single.mht")
    case.desktop.key("return")
    check_file_page(case, TEXT, STYLESHEET_COLOUR)


def bookmarks_html(entries: list[tuple]) -> str:
    lines, depth = ["<!DOCTYPE NETSCAPE-Bookmark-file-1>", "<DL><p>"], 0
    for level, name, address, added in entries:
        lines += ["</DL><p>"] * (depth - level)
        depth = level
        if address:
            lines.append(f'<DT><A HREF="{escape(address)}" ADD_DATE="{added}">{escape(name)}</A>')
        else:
            lines += [f'<DT><H3 ADD_DATE="{added}">{escape(name)}</H3>', "<DL><p>"]
            depth += 1
    return "\n".join(lines + ["</DL><p>"] * (depth + 1))


class BookmarksReader(HTMLParser):
    """Reads a bookmarks file into the form of BOOKMARKS, without any code of the app."""

    def __init__(self, text: str):
        super().__init__()
        self.entries: list[tuple] = []
        self.depth, self.open, self.name = -1, None, ""
        self.feed(text)

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if tag == "dl":
            self.depth += 1
        elif tag in ("a", "h3"):
            self.open, self.name = dict(attrs), ""

    def handle_data(self, data: str) -> None:
        self.name += data

    def handle_endtag(self, tag: str) -> None:
        if tag == "dl":
            self.depth -= 1
        elif tag in ("a", "h3") and self.open is not None:
            added = self.open.get("add_date")
            self.entries.append((self.depth, self.name, self.open.get("href"), added and int(added)))
            self.open = None


def bookmark_rows(case: Case) -> list[str]:
    """What the rows in view say. Each is a button with the name of the bookmark, and with its address."""
    return [node["label"] for node in walk(case.desktop.sheet(case.browser.pid) or {})
            if node.get("role") == "AXButton" and node.get("label")]


def rows_named(case: Case, name: str) -> int:
    """How many rows have this name while the window searches for it. Without a search only some rows are in view."""
    press(case.browser, "Search Bookmarks", "AXTextField")
    case.desktop.key("a", "cmd")
    case.desktop.type(name)
    time.sleep(1.5)
    case.look("search")
    return sum(row.startswith(name) for row in bookmark_rows(case))


def bookmarks_window(case: Case) -> list[str]:
    """Opens the Bookmarks window, gives it time to load, and returns its rows."""
    press_key(case.browser, "b", "cmd+alt")
    if not wait_until(lambda: case.desktop.sheet(case.browser.pid), 10, 0.3):
        raise BrowserError("Option-Command-B did not open the Bookmarks window")
    time.sleep(2)
    case.look("bookmarks-window")
    return bookmark_rows(case)


def import_bookmarks(case: Case, file: Path) -> None:
    """Imports a file from the open Bookmarks window through the gate, and opens the window again. The first release
    with the gate, 0.3.6, is also the first that exports bookmarks, so no older one comes here.
    """
    press(case.browser, "Import\u2026")
    press(case.browser, "Chrome", "AXMenuItem")
    if not wait_for_text(case, "No Chrome data on this Mac."):
        raise BrowserError("The gate does not say that this Mac has no Chrome")
    wait_for_new_window(case, lambda: press(case.browser, "Choose a File\u2026", "AXButton"))
    go_to(case, file)
    case.look("import-panel")
    case.desktop.key("return")
    links = sum(address is not None for _, _, address, _ in BOOKMARKS)
    offered = wait_for_text(case, f"Shaar will copy {links} bookmarks from Chrome.")
    case.look("import-preview")
    case.check("the gate says how many bookmarks the file has", offered, window_text(case))
    press(case.browser, "Import", "AXButton")
    arrived = wait_for_text(case, f"Now in Shaar: {links} bookmarks.", 30)
    case.look("imported")
    case.check("the engine takes every entry, so the import ends", arrived, window_text(case))
    press(case.browser, "Start Browsing", "AXButton")
    time.sleep(2)
    bookmarks_window(case)


def check_export(case: Case, start: Callable[[], object], name: str) -> Path:
    """Starts an export, saves it with the real panel and compares the file with what was imported."""
    wait_for_new_window(case, start)
    save_in_panel(case, FOLDER / name)
    file = FOLDER / f"{name}.html"
    entries = BookmarksReader(wait_for_file(file).decode("utf-8")).entries
    time.sleep(1)
    case.look("exported")
    case.save(f"{name}.json", entries)
    case.check(f"the file {name!r} has every folder, name, address and date", entries == BOOKMARKS, entries)
    return file


def bookmarks_in_and_out(case: Case) -> None:
    if not case.browser.knows_setting(EXPORT):
        case.not_tested("bookmarks come back from an exported file", "this build cannot export bookmarks")
        return
    case.check("control: the reader finds what is in the first file",
               BookmarksReader(bookmarks_html(BOOKMARKS)).entries == BOOKMARKS)
    source = FOLDER / "bookmarks-to-import.html"
    source.write_text(bookmarks_html(BOOKMARKS), encoding="utf-8")
    names = tuple(name for _, name, _, _ in BOOKMARKS)

    rows = bookmarks_window(case)
    case.check("control: a new profile has none of the bookmarks", not any(row.startswith(names) for row in rows), rows)
    import_bookmarks(case, source)
    found = {name: rows_named(case, name) for name in ("Same name", "Nothing here yet")}
    case.check("the Bookmarks window has both folders of one name and the empty folder",
               found == {"Same name": 2, "Nothing here yet": 1}, found)
    first = check_export(case, lambda: press(case.browser, EXPORT, "AXButton"), "from-the-window")

    press(case.browser, "Done", "AXButton")
    press(case.browser, f"Switch to {SECOND_SPACE}")
    time.sleep(2)
    rows = bookmarks_window(case)
    case.check("the second profile has none of the bookmarks", not any(row.startswith(names) for row in rows), rows)
    case.check("control: the window belongs to the second profile",
               f"{SECOND_SPACE} profile" in static_text(case.desktop.sheet(case.browser.pid) or {}))
    import_bookmarks(case, first)
    press(case.browser, "Done", "AXButton")
    check_export(case, lambda: choose_menu(case.browser, "Bookmarks", EXPORT), "from-the-menu")


def run(browser: Browser, evidence: Evidence) -> None:
    remove(FOLDER)
    FOLDER.mkdir()
    run_cases(browser, evidence, {
        "Save Page as a single file": single_file, "Save Page as HTML only": html_only,
        "Save Page cancelled": cancelled, "Open File": open_one_file, "Open File with two files": open_two_files,
        "Open File with a Hebrew name": open_hebrew_name, "Open File with a saved page": open_saved_page,
        "bookmarks file in and out": with_new_profile(bookmarks_in_and_out)})
