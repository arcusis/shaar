# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Import from Chrome: two invented profiles at the usual place bring bookmarks, history and pinned tabs (#4368).

The first release with this way is 0.3.6. In an older one the Library asks for a file instead.
"""

from __future__ import annotations

from collections.abc import Callable
from contextlib import closing
import json
from pathlib import Path
import sqlite3
import time

from browser import Browser, BrowserError
from desktop import center, remove, require_hosted_runner, wait_until, walk
from evidence import Evidence
from scenarios.arc_import import (
    WORDS, close_gate, expect, library, names, open_gate, saved, wait_for_text, window_text)
from scenarios.session import press, press_key
from steps import Case, app_nodes, go_to, run_cases, use_language, wait_for_new_window, with_new_profile
from tabs import open_tabs, quit_app


CHROME = Path.home() / "Library/Application Support/Google/Chrome"
CHOSEN = Path.home() / "Shaar chosen folder"
PROFILES = {"Default": "Ada", "Profile 1": "Studio"}
OWN = "heron"
FROM_1601 = 11_644_473_600  # Chrome counts its time from that year, in millionths of a second.
FOUND = "Shaar will copy 2 profiles with 4 bookmarks, your history and 2 pinned tabs from Chrome."
ARRIVED = "Now in Shaar: 2 profiles, 4 bookmarks, your history and 2 pinned tabs."


CHROME_WORDS = {
    "en": {"refused": "Shaar needs your permission.", "again": "Try Again", "missing": "No Chrome data on this Mac.",
           "bring": "Import 2 Profiles", "undo": "Undo Import", "question": "The imported history stays"},
    "he": {"refused": "שער צריך את האישור שלכם.", "again": "ניסיון נוסף",
           "missing": "אין במק הזה נתונים של Chrome.",
           "bring": "ייבוא שני פרופילים", "undo": "ביטול הייבוא", "question": "ההיסטוריה שיובאה תישאר"}}


# The invented profiles

def bookmark(name: str, origin: str) -> dict:
    return {"type": "url", "name": f"Kept {name}", "url": f"{origin}/titled.html?name={name}"}


def bookmarks(owner: str, origin: str) -> dict:
    """One in the bar, and one in a folder among the others."""
    news = {"type": "folder", "name": "News", "children": [bookmark(f"{owner}-news", origin)]}
    return {"version": 1, "roots": {
        "bookmark_bar": {"type": "folder", "name": "Bar", "children": [bookmark(f"{owner}-bar", origin)]},
        "other": {"type": "folder", "name": "Other", "children": [news]}}}


def write_history(file: Path, owner: str, origin: str, now: float) -> None:
    with closing(sqlite3.connect(file)) as database, database:
        database.execute("CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT)")
        database.execute("CREATE TABLE visits (id INTEGER PRIMARY KEY, url INTEGER, visit_time INTEGER)")
        database.execute("INSERT INTO urls VALUES (1, ?, ?)",
                         (f"{origin}/titled.html?name={owner}-visited", f"Visited {owner}"))
        database.execute("INSERT INTO visits VALUES (1, 1, ?)", (int((now - 3600 + FROM_1601) * 1_000_000),))


def write_chrome(folder: Path, origin: str, now: float) -> None:
    people = {profile: {"name": name} for profile, name in PROFILES.items()}
    folder.mkdir(parents=True)
    (folder / "Local State").write_text(json.dumps({"profile": {"info_cache": people}}))
    for profile, name in PROFILES.items():
        owner, own = name.lower(), folder / profile
        own.mkdir()
        pinned = [{"url": f"{origin}/titled.html?name={owner}-pinned"}]
        (own / "Preferences").write_text(json.dumps({"pinned_tabs": pinned}))
        (own / "Bookmarks").write_text(json.dumps(bookmarks(owner, origin)))
        write_history(own / "History", owner, origin, now)


# The steps

def bring_over(case: Case) -> None:
    open_gate(case, source="Chrome")
    bring_what_was_found(case)


def bring_what_was_found(case: Case) -> None:
    if not wait_for_text(case, "You have reached the gate."):
        raise BrowserError("The gate did not show what it found")
    case.look("found")
    found = window_text(case)
    case.check("the gate says what will be copied", FOUND in found, found)
    press(case.browser, "Import 2 Profiles", "AXButton")
    case.check("bookmarks and history arrive", wait_for_text(case, ARRIVED, 60), window_text(case))
    case.look("arrived")


def import_chosen_folder(case: Case) -> None:
    """The same data at another place, which the person chooses in the file panel of the gate (#4425)."""
    open_tabs(case, [OWN])
    CHROME.rename(CHOSEN)
    try:
        open_gate(case, source="Chrome")
        if not wait_for_text(case, CHROME_WORDS["en"]["missing"]):
            raise BrowserError("The gate does not say that this Mac has no Chrome")
        wait_for_new_window(case, lambda: press(case.browser, "Choose a File…", "AXButton"))
        go_to(case, CHOSEN)
        case.look("panel")
        case.desktop.key("return")
        bring_what_was_found(case)
    finally:
        CHOSEN.rename(CHROME)


def library_lists(case: Case, title: str) -> str:
    """What the Library says after it had time to show the title."""
    press_key(case.browser, "b", "cmd+alt")
    wait_until(lambda: title in library(case), 10, 0.4)
    said = library(case)
    press_key(case.browser, "escape")
    return said


def import_two_profiles(case: Case) -> None:
    open_tabs(case, [OWN])
    bring_over(case)
    press(case.browser, "Start Browsing", "AXButton")
    said = library_lists(case, "Kept ada-news")
    case.check("the bookmarks of the first profile are in the profile that was in front",
               "Kept ada-news" in said and "Kept studio-news" not in said, said)
    press_key(case.browser, "y", "cmd")
    case.check("the history shows an imported visit", wait_for_text(case, "Visited ada"), window_text(case))
    case.look("history")
    quit_app(case)
    catalog = saved(case)
    case.check("the second profile has a profile of its own", names(catalog, "profiles")[-1] == "Studio",
               names(catalog, "profiles"))
    case.check("each profile has a Space", names(catalog, "spaces")[-2:] == list(PROFILES.values()),
               names(catalog, "spaces"))


def press_in_question(case: Case, title: str) -> str:
    """Presses a button of the question over the window, and gives what the question says."""
    def button() -> tuple[dict, str] | None:
        for sheet in (node for node in app_nodes(case) if node.get("role") in ("AXSheet", "AXDialog")):
            parts = list(walk(sheet))
            said = " ".join(str(node.get("value") or "") for node in parts)
            found = [node for node in parts if node.get("role") == "AXButton" and "frame" in node
                     and title in (node.get("title"), node.get("label"))]
            if found:
                return found[0], said
        return None
    found = wait_until(button, 8, 0.3)
    if not found:
        raise BrowserError(f"No question with a button {title!r}")
    case.browser.desktop.click(*center(found[0]["frame"]))
    return found[1]


def undo_takes_bookmarks_out(case: Case) -> None:
    open_tabs(case, [OWN])
    time.sleep(2)  # The app writes a change at once, so a short wait is enough.
    before = saved(case)
    bring_over(case)
    press(case.browser, "Undo Import", "AXButton")
    said = press_in_question(case, "Undo Import")
    case.check("the question says that history stays", "The imported history stays in the profiles that you had before." in said, said)
    case.check("the gate is back after Undo", wait_for_text(case, "You have reached the gate.", 30), window_text(case))
    close_gate(case)
    said = library_lists(case, "Kept ada-news")
    case.check("the imported bookmarks are gone", "Kept ada" not in said, said)
    quit_app(case)
    case.check("Spaces and profiles are as before", saved(case) == before, saved(case))


def every_step(language: str) -> Callable[[Case], None]:
    """A picture of each step. For a moment the folder is closed, as macOS can keep it, and then it is away."""
    words = WORDS[language] | CHROME_WORDS[language]

    def walk_through(case: Case) -> None:
        open_tabs(case, [OWN])
        quit_app(case)
        use_language(case.browser, language)
        case.browser.launch()
        CHROME.chmod(0)
        try:
            open_gate(case, language, "Chrome")
            expect(case, words, "refused")
        finally:
            CHROME.chmod(0o700)
        press(case.browser, words["again"], "AXButton")
        expect(case, words, "found")
        press(case.browser, words["choose"], "AXButton")
        expect(case, words, "choosing")
        press(case.browser, words["done"], "AXButton")
        press(case.browser, words["back"], "AXButton")
        expect(case, words, "browsers")
        hidden = CHROME.rename(CHROME.with_suffix(".hidden"))
        try:
            press(case.browser, "Chrome", "AXButton", prefix=True)
            expect(case, words, "missing")
        finally:
            hidden.rename(CHROME)
        press(case.browser, words["back"], "AXButton")
        press(case.browser, "Chrome", "AXButton", prefix=True)
        expect(case, words, "found")
        press(case.browser, words["bring"], "AXButton")
        expect(case, words, "arrived")
        press(case.browser, words["undo"], "AXButton")
        expect(case, words, "question")

    return walk_through


def run(browser: Browser, evidence: Evidence) -> None:
    require_hosted_runner()
    if CHROME.exists() or CHOSEN.exists():
        raise BrowserError("This Mac has data of Chrome, and a test never touches it")
    had_parent = CHROME.parent.exists()
    write_chrome(CHROME, browser.site.origin, time.time())
    try:
        run_cases(browser, evidence, {
            "two profiles of Chrome": with_new_profile(import_two_profiles),
            "a folder chosen at the gate": with_new_profile(import_chosen_folder),
            "undo an import from Chrome": with_new_profile(undo_takes_bookmarks_out),
            "every step with Chrome in Hebrew": with_new_profile(every_step("he")),
            "every step with Chrome in English": with_new_profile(every_step("en"))})
    finally:
        remove(CHROME if had_parent else CHROME.parent)
