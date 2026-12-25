# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""View Page Source and View Frame Source open the text of a page in a tab in front (#4077).

The page says how often it was asked for, so the source shows whether Reload fetched it again.
"""

from __future__ import annotations

import itertools
from pathlib import Path
import re
import subprocess
import time
from urllib.parse import urlsplit

from browser import Browser, BrowserError
from desktop import center, static_text, wait_until, walk
from evidence import Evidence
from scenarios.session import find
from site_server import Handler
from steps import Case, app_nodes, has_lines, print_panel, print_to_pdf, run_cases, with_new_profile
from tabs import quit_app, tab_count


PAGE, FRAME = "harbour", "lantern"
WORD, MISSING = "cormorant", "zebra"
PAGE_SOURCE, FRAME_SOURCE = "View Page Source", "View Frame Source"
FOLDER = Path.home() / "Shaar printed pages"
MARGIN = 80  # From the corner of the window, beside everything that the page shows.
HOST = f"""<!DOCTYPE html>
<html lang="en">
<title>Page {PAGE}</title>
<link rel="icon" href="data:,">
<p id="{WORD}">Request number %d</p>
<iframe id="embed" src="/{FRAME}" width="480" height="270"></iframe>
<script src="/report.js"></script>
</html>
"""
INSIDE = f"""<!DOCTYPE html>
<title>Frame {FRAME}</title>
<p>Only the frame has a {FRAME}</p>
"""


class CountingHandler(Handler):
    """Counts the requests for the page."""

    requests = itertools.count(1)

    def do_GET(self) -> None:
        path = urlsplit(self.path).path
        if path == f"/{PAGE}":
            self.respond((HOST % next(self.requests)).encode(), "text/html; charset=utf-8")
        elif path == f"/{FRAME}":
            self.respond(INSIDE.encode(), "text/html; charset=utf-8")
        else:
            super().do_GET()


def without_spaces(text: str) -> str:
    """A source is shown in pieces of many colours, and the spaces between them get lost."""
    return "".join(text.split())


def shown_text(case: Case) -> str:
    """The words of the page in front, without spaces."""
    areas = [node for node in app_nodes(case) if node.get("role") == "AXWebArea"]
    return without_spaces("".join(static_text(node) for area in areas for node in walk(area)
                                  if node.get("role") == "AXStaticText"))


def shown_with(case: Case, words: str) -> str:
    text = shown_text(case)
    return text if without_spaces(words) in text else ""


def request_number(text: str) -> int:
    """Which answer of the site the source shows, or 0 when it shows no source of the page."""
    found = re.search(rf'<pid="{WORD}">Requestnumber(\d+)</p>', text)
    return int(found[1]) if found else 0


def newer_request(case: Case, than: int) -> int:
    number = request_number(shown_text(case))
    return number if number > than else 0


def open_page(case: Case) -> None:
    case.browser.open(f"/{PAGE}?name={PAGE}", PAGE, "l")


def view_source(case: Case, command: str = PAGE_SOURCE, inside: str = f'<p id="{WORD}">') -> str:
    """Chooses the command in the menu of the page or of its frame. The text that the new tab shows."""
    frame = case.browser.window()["frame"]
    corner = frame["x"] + frame["width"] - MARGIN, frame["y"] + frame["height"] - MARGIN
    before = tab_count(case.browser)
    case.desktop.right_click(*(corner if command == PAGE_SOURCE else center(case.browser.box(PAGE, "embed"))))
    item = find(case.browser, command, "AXMenuItem")
    case.look("menu")
    if not item:
        case.desktop.key("escape")
        raise BrowserError(f"The menu has no {command}")
    case.desktop.click(*center(item["frame"]))
    text = wait_until(lambda: shown_with(case, inside), 15, 0.5) or ""
    case.look("source")
    case.check(f"{command} opens one tab with the source", bool(text) and tab_count(case.browser) == before + 1,
               text[:300])
    if not text:
        raise BrowserError("No source came")
    return text


def address(case: Case) -> str:
    return f"view-source:{case.site.origin}/{PAGE}?name={PAGE}"


def page(case: Case) -> None:
    open_page(case)
    case.check("control: the page itself shows no source", not request_number(shown_text(case)))
    first = request_number(view_source(case))
    case.check("the address in the toolbar names the source", address(case) in case.browser.shown_address(),
               case.browser.shown_address())

    case.desktop.key("r", "cmd")
    again = wait_until(lambda: newer_request(case, first), 10, 0.5)
    case.look("reloaded")
    case.check("Reload fetches the source again", bool(again), {"before": first, "after": again})

    tabs = tab_count(case.browser)
    case.desktop.key("[", "cmd")
    time.sleep(2)
    case.look("after-back")
    case.check("Back does nothing in a tab without an earlier page",
               tab_count(case.browser) == tabs and bool(request_number(shown_text(case))))

    case.desktop.key("w", "cmd")
    case.check("the page is in front again when the source closes", bool(case.site.wait(
        PAGE, "state", since=time.monotonic(), timeout=5)) and not request_number(shown_text(case)))


def frame(case: Case) -> None:
    open_page(case)
    text = view_source(case, FRAME_SOURCE, f"Only the frame has a {FRAME}</p>")
    case.check("it is the source of the frame, not of the page", not request_number(text), text[:300])


def words(case: Case) -> None:
    open_page(case)
    view_source(case)
    case.desktop.key("f", "cmd")
    if not wait_until(lambda: case.browser.element("page-find-query"), 6):
        raise BrowserError("Command-F did not open the find bar")
    case.desktop.type(WORD)
    found = wait_until(lambda: case.browser.element("1 of 1"), 6, 0.3)
    case.look("found")
    case.check("Command-F finds a word that only the source has", bool(found))
    case.desktop.key("a", "cmd")
    case.desktop.type(MISSING)
    case.check("control: a missing word is not found",
               bool(wait_until(lambda: case.browser.element("No matches"), 6, 0.3)))


def copied(case: Case) -> None:
    open_page(case)
    view_source(case)
    subprocess.run(["pbcopy"], input=b"nothing yet", check=True)
    case.desktop.key("c", "cmd+shift")
    time.sleep(1)
    text = subprocess.run(["pbpaste"], check=True, capture_output=True, text=True).stdout
    case.check("Copy URL copies the address of the source as a whole", text == address(case), text)


def printed(case: Case) -> None:
    open_page(case)
    number = request_number(view_source(case))
    case.desktop.key("p", "cmd")
    print_panel(case)
    pages = print_to_pdf(case, FOLDER / "page-source.pdf")
    line = f'<p id="{WORD}">Request number {number}</p>'
    case.check("Command-P prints the source", has_lines(pages, [[line]]), pages)


def next_start(case: Case) -> None:
    """Only the running app can show a source, so the tab is not kept."""
    open_page(case)
    before = tab_count(case.browser)
    view_source(case)
    quit_app(case)
    case.browser.launch()
    time.sleep(3)
    case.look("next-start")
    case.check("the tab of the source is gone at the next start, the page is there", tab_count(case.browser) == before)


def run(browser: Browser, evidence: Evidence) -> None:
    browser.site.RequestHandlerClass = CountingHandler
    try:
        run_cases(browser, evidence, {name: with_new_profile(case) for name, case in {
            "page source": page, "frame source": frame, "find in a page source": words,
            "copy the address of a page source": copied, "print a page source": printed,
            "page source at the next start": next_start}.items()})
    finally:
        browser.site.RequestHandlerClass = Handler
