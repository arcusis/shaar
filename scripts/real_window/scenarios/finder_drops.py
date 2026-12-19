# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Files dropped from Finder on a page without a drop handler, in Split View and in a private window."""

from __future__ import annotations

import hashlib
from pathlib import Path
import shutil
import time
import unicodedata

from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.upload import FILES, close_finder, expected, finder_window, make_files
from steps import Case, run_cases


ROUNDS = 3
DOCUMENTS = Path.home() / "Shaar dropped page"
DOCUMENT = "dropped.html"
DOCUMENT_COLOUR = (40, 80, 200)
WORDS = "words that nobody saved"


def tab_count(case: Case) -> int:
    return len(case.browser.elements("sidebar-tab-select-"))


def shown_address(case: Case) -> str:
    return next(iter(case.browser.elements("browser.chrome.address")), {}).get("label", "")


def shows_document(case: Case, name: str) -> bool:
    colour = case.desktop.pixels(case.shoot(name), [center(case.browser.window()["frame"])])[0]
    return all(abs(got - want) <= 30 for got, want in zip(colour, DOCUMENT_COLOUR))


def typed_text(case: Case, page: str) -> str | None:
    """What the field holds now, also while the page is behind another tab. None when the page is gone."""
    report = case.site.wait(page, "text", since=time.time(), timeout=5)
    return report and report["data"]["value"]


def outcome(new_tabs: int, shown: bool, kept: bool) -> str:
    if not kept:
        return "the page was replaced or lost"
    if new_tabs:
        return "a new tab shows the file" if shown else "a new tab opened and does not show the file"
    return "nothing"


def make_document() -> None:
    shutil.rmtree(DOCUMENTS, ignore_errors=True)
    DOCUMENTS.mkdir()
    (DOCUMENTS / DOCUMENT).write_text(
        f"<!DOCTYPE html><meta charset=utf-8><title>Dropped page</title>"
        f"<body style='background:rgb{DOCUMENT_COLOUR}'>Dropped page", encoding="utf-8")


def plain_page(case: Case) -> None:
    """The typed text has to survive the drop. Where the file opens is judged separately."""
    make_document()
    for number in range(1, ROUNDS + 1):
        page = f"note-{number}"
        case.desktop.activate(case.browser.pid)
        time.sleep(1)
        case.browser.open(f"/note.html?name={page}", page)
        case.browser.click_page(page, "text")
        case.desktop.type(WORDS)
        time.sleep(0.5)
        case.check("control: the text is in the field before the drop", typed_text(case, page) == WORDS)
        case.check("control: the file is not on screen before the drop", not shows_document(case, f"before-{number}"))
        tabs = tab_count(case)
        target = center(case.browser.box(page, "empty"))
        finder, start = finder_window(case, DOCUMENTS, DOCUMENT)
        dropped = time.time()
        case.desktop.drag(start, target, lambda: case.shoot(f"held-{number}"))
        time.sleep(4)
        close_finder(case, finder)
        case.desktop.activate(case.browser.pid)
        time.sleep(1)
        case.look(f"after-{number}")
        new_tabs = tab_count(case) - tabs
        shown = shows_document(case, f"colour-{number}")
        text = typed_text(case, page)
        kept = text == WORDS and not case.site.events(page, "pagehide", dropped)
        detail = {"outcome": outcome(new_tabs, shown, kept), "new tabs": new_tabs, "text": text,
                  "address": shown_address(case)}
        case.check("the page and its typed text are kept", kept, detail)
        case.check("the file is shown in a new tab", new_tabs == 1 and shown, detail)


def arrived(case: Case, page: str, since: float) -> list[tuple[str, str]]:
    """Name and digest of every upload, so that a file sent twice is seen twice."""
    return sorted((unicodedata.normalize("NFC", item["name"]), item["sha256"]) for item in case.site.uploads
                  if item["batch"] == page and item["received"] >= since)


def check_drop(case: Case, page: str, target: tuple[float, float], place: str, others: tuple[str, ...] = ()) -> None:
    wanted = sorted(expected(list(FILES)).items())
    finder, start = finder_window(case)
    dropped = time.time()
    case.desktop.drag(start, target, lambda: case.shoot(f"held-{place}"))
    wait_until(lambda: len(arrived(case, page, dropped)) >= len(wanted), 12)
    time.sleep(1.5)
    close_finder(case, finder)
    case.desktop.activate(case.browser.pid)
    time.sleep(1)
    case.look(f"after-{place}")
    drops = [event["data"] for event in case.site.events(page, "drop", dropped)]
    got = arrived(case, page, dropped)
    case.check(f"{place}: the page gets one drop with every file",
               drops == [{"trusted": True, "files": len(FILES)}],
               {"drop": drops, "dragover": len(case.site.events(page, "dragover", dropped))})
    if case.check(f"{place}: each file arrives once with the right bytes", got == wanted, got):
        wrong = [(wanted[0][0], hashlib.sha256(b"another file").hexdigest()), *wanted[1:]]
        case.check(f"{place}: control: other bytes are noticed", got != wrong)
    for other in others:
        stray = [len(case.site.events(other, "drop", dropped)), len(arrived(case, other, dropped))]
        case.check(f"{place}: the other page gets nothing", stray == [0, 0], stray)


def pane_address(case: Case, page: str) -> dict | None:
    return next((node for node in case.browser.elements("browser.chrome.address")
                 if f"name={page}" in node.get("label", "")), None)


def split_view(case: Case) -> None:
    make_files()
    pages = ("pane-one", "pane-two")
    for page in pages:
        case.browser.open(f"/upload.html?name={page}&batch={page}", page)
    case.desktop.key("=", "ctrl+shift")
    if not wait_until(lambda: all(pane_address(case, page) for page in pages), 8):
        raise BrowserError("Split View does not show both pages")
    time.sleep(1.5)
    case.look("split")
    panes = sorted(pages, key=lambda page: pane_address(case, page)["frame"]["x"])
    for number in range(1, ROUNDS + 1):
        for page, side in zip(panes, ("left", "right")):
            case.desktop.activate(case.browser.pid)
            time.sleep(1)
            x, y = center(pane_address(case, page)["frame"])
            origin, state = case.browser.origin(page, (x, y + 150)), case.site.state(page)
            if not origin or not state:
                raise BrowserError(f"The {side} pane does not answer the mouse")
            local = center(state["boxes"]["drop"])
            other = next(name for name in pages if name != page)
            check_drop(case, page, (local[0] + origin[0], local[1] + origin[1]), f"{side} {number}", (other,))


def private_window(case: Case) -> None:
    make_files()
    page, behind = "private-drop", "behind"
    case.browser.open(f"/upload.html?name={behind}&batch={behind}", behind)
    case.desktop.key("n", "cmd+shift")
    if not wait_until(lambda: case.browser.elements("browser.private.marker"), 10):
        raise BrowserError("Shift-Command-N opened no private window")
    time.sleep(1)
    started = time.time()
    case.browser.enter_address(f"{case.site.origin}/upload.html?name={page}&batch={page}", "l")
    if wait_until(lambda: case.browser.element("Continue with HTTP"), 5):
        case.browser.click_control("Continue with HTTP")
    if not case.site.wait(page, "load", since=started, timeout=20):
        raise BrowserError("The page did not load in the private window")
    time.sleep(1)
    case.look("private")
    for number in range(1, ROUNDS + 1):
        case.desktop.activate(case.browser.pid)
        time.sleep(1)
        check_drop(case, page, center(case.browser.box(page, "drop")), f"private {number}", (behind,))
    case.desktop.key("w", "cmd+shift")
    time.sleep(1)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {
        "drop on a page without a drop handler": plain_page, "drop in Split View": split_view,
        "drop in a private window": private_window})
