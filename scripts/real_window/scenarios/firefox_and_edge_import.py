# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Import from Firefox and Edge: invented profiles at the usual places come through the gate (#4368).

Firefox keeps its data in files of its own, and Edge in those of Chrome. One case has 20,000 visits and keeps how
long they need to arrive.
"""

from __future__ import annotations

from collections.abc import Callable
from contextlib import closing
import json
from pathlib import Path
import shutil
import sqlite3
import tempfile
import time

from browser import Browser, BrowserError
from desktop import remove, require_hosted_runner, wait_until
from evidence import Evidence
from scenarios.arc_import import names, open_gate, saved, tree_of, wait_for_text, window_text
from scenarios.chrome_import import FROM_1601, OWN, library_lists, write_chrome
from scenarios.session import press, press_key
from steps import Case, run_cases, with_new_profile
from tabs import open_tabs, quit_app


SUPPORT = Path.home() / "Library/Application Support"
FIREFOX, EDGE = SUPPORT / "Firefox", SUPPORT / "Microsoft Edge"
MANY, LONGEST = 20_000, 300  # Visits, and the seconds that they may take.


# The invented Firefox profile

def packed(content: dict) -> bytes:
    """JSON in the packing of Firefox. One LZ4 block that holds the bytes as they are."""
    data = json.dumps(content).encode()
    left, length = len(data) - 15, b""
    while left >= 255:
        length, left = length + b"\xff", left - 255
    return b"mozLz40\0" + len(data).to_bytes(4, "little") + b"\xf0" + length + bytes([left]) + data


def session(origin: str) -> dict:
    def tab(name: str, **more: object) -> dict:
        return {"index": 1, "entries": [{"url": f"{origin}/titled.html?name={name}", "title": f"Fox {name}"}], **more}
    return {"windows": [{
        "tabs": [tab("pinned", pinned=True), tab("train", groupId="g"), tab("hotel", groupId="g"), tab("loose")],
        "groups": [{"id": "g", "name": "Holiday"}]}]}


def write_places(file: Path, origin: str, now: float) -> None:
    pages = [(1, f"{origin}/titled.html?name=fox-bar", "Fox bar"),
             (2, f"{origin}/titled.html?name=fox-news", "Fox news"),
             (3, f"{origin}/titled.html?name=fox-visited", "Visited fox")]
    folders = [(1, 2, 0, 0, "", "root________", None), (2, 2, 1, 0, "menu", "menu________", None),
               (3, 2, 1, 1, "toolbar", "toolbar_____", None), (4, 2, 2, 0, "News", "news", None)]
    marks = [(5, 1, 3, 0, "Fox bar", "bar", 1), (6, 1, 4, 0, "Fox news", "fox-news", 2)]
    with closing(sqlite3.connect(file)) as database, database:
        database.execute("CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, title TEXT)")
        database.execute("CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, type INTEGER, parent INTEGER, "
                         "position INTEGER, title TEXT, guid TEXT, fk INTEGER)")
        database.execute("CREATE TABLE moz_historyvisits (id INTEGER PRIMARY KEY, place_id INTEGER, "
                         "visit_date INTEGER, visit_type INTEGER)")
        database.executemany("INSERT INTO moz_places VALUES (?, ?, ?)", pages)
        database.executemany("INSERT INTO moz_bookmarks VALUES (?, ?, ?, ?, ?, ?, ?)", folders + marks)
        database.execute("INSERT INTO moz_historyvisits VALUES (1, 3, ?, 1)", (int((now - 3600) * 1_000_000),))


def write_firefox(folder: Path, origin: str, now: float) -> None:
    own = folder / "Profiles/abcd.fox"
    own.mkdir(parents=True)
    (folder / "profiles.ini").write_text(
        "[Profile0]\nName=Fox\nIsRelative=1\nPath=Profiles/abcd.fox\n\n[InstallABC]\nDefault=Profiles/abcd.fox\n")
    (own / "sessionstore.jsonlz4").write_bytes(packed(session(origin)))
    write_places(own / "places.sqlite", origin, now)


# The long history

def write_long_history(folder: Path, origin: str, now: float) -> None:
    own = folder / "Default"
    own.mkdir(parents=True)
    (folder / "Local State").write_text(json.dumps({"profile": {"info_cache": {"Default": {"name": "Long"}}}}))
    newest = int((now - 60 + FROM_1601) * 1_000_000)
    with closing(sqlite3.connect(own / "History")) as database, database:
        database.execute("CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT)")
        database.execute("CREATE TABLE visits (id INTEGER PRIMARY KEY, url INTEGER, visit_time INTEGER)")
        database.executemany("INSERT INTO urls VALUES (?, ?, ?)", (
            (number, f"{origin}/titled.html?name=long-{number}", f"Long {number}") for number in range(1, MANY + 1)))
        database.executemany("INSERT INTO visits VALUES (?, ?, ?)", (
            (number, number, newest - number * 1_000_000) for number in range(1, MANY + 1)))


# The steps

def bring_over(case: Case, source: str, button: str, found: str, arrived: str) -> None:
    open_gate(case, source=source)
    if not wait_for_text(case, "You have reached the gate.", 60):
        raise BrowserError(f"The gate did not show what {source} has")
    case.look("found")
    case.check(f"the gate says what comes from {source}", found in window_text(case), window_text(case))
    press(case.browser, button, "AXButton")
    case.check(f"everything from {source} arrives", wait_for_text(case, arrived, 60), window_text(case))
    case.look("arrived")
    press(case.browser, "Start Browsing", "AXButton")


def from_firefox(case: Case) -> None:
    things = "2 bookmarks, your history, 1 pinned tab and 1 tab group"
    open_tabs(case, [OWN])
    bring_over(case, "Firefox", "Import", f"Shaar will copy {things} from Firefox.", f"Now in Shaar: {things}.")
    said = library_lists(case, "Fox news")
    case.check("both bookmarks are in the Library", "Fox news" in said and "Fox bar" in said, said)
    press_key(case.browser, "y", "cmd")
    case.check("the history shows the imported visit", wait_for_text(case, "Visited fox"), window_text(case))
    quit_app(case)
    catalog = saved(case)
    space = catalog["spaces"][-1]
    case.check("the profile became a Space with its name", space["name"] == "Fox", names(catalog, "spaces"))
    case.check("the group is a folder with its tabs", tree_of(space) == {
        "Fox pinned": "", "Fox train": "Holiday", "Fox hotel": "Holiday"}, tree_of(space))


def from_edge(case: Case) -> None:
    open_tabs(case, [OWN])
    bring_over(case, "Edge", "Import 2 Profiles",
               "Shaar will copy 2 profiles with 4 bookmarks, your history and 2 pinned tabs from Edge.",
               "Now in Shaar: 2 profiles, 4 bookmarks, your history and 2 pinned tabs.")
    said = library_lists(case, "Kept ada-news")
    case.check("the bookmarks of the first profile are in the profile that was in front",
               "Kept ada-news" in said and "Kept studio-news" not in said, said)


def count_in_copy(history: Path, question: str) -> int:
    """The engine locks its file while it runs, so only a copy can be asked."""
    with tempfile.TemporaryDirectory() as place, closing(sqlite3.connect(shutil.copy(history, place))) as database:
        try:
            return database.execute(question).fetchone()[0]
        except sqlite3.DatabaseError:  # Copied in the middle of a change. The next look tells.
            return 0


def history_in_front(folder: Path) -> Path:
    """The file of the profile that has visited the first page."""
    question = f"SELECT count(*) FROM urls WHERE url LIKE '%name={OWN}'"
    found = wait_until(lambda: next(
        (path for path in sorted(folder.glob("Chromium/*/History")) if count_in_copy(path, question)), None), 30, 2)
    if not found:
        raise BrowserError("No profile has the first page in its history")
    return found


def long_history(case: Case) -> None:
    """Counts the visits in copies of the file of the engine. A look at the window would hold up the import."""
    open_tabs(case, [OWN])
    open_gate(case, source="Edge")
    if not wait_for_text(case, "You have reached the gate.", 60):
        raise BrowserError("The gate did not show the long history")
    history = history_in_front(case.browser.data_directories()[0])
    press(case.browser, "Import", "AXButton")
    started, progress, arrived = time.monotonic(), [], 0
    while arrived < MANY and time.monotonic() - started < LONGEST:
        time.sleep(5)
        arrived = count_in_copy(history, "SELECT count(*) FROM visits")
        progress.append([round(time.monotonic() - started), arrived])
    case.save("long-history.json", {"visits": MANY, "seconds and visits": progress})
    case.check("every visit arrives", arrived >= MANY, progress[-1])
    case.check("the welcome says it", wait_for_text(case, "Now in Shaar: your history.", 60), window_text(case))


def with_files(folder: Path, write: Callable[[Path, str, float], None], action: Callable[[Case], None],
               ) -> Callable[[Case], None]:
    """Puts the invented data at the usual place for one case. Data of somebody else is never touched."""
    def start(case: Case) -> None:
        if folder.exists():
            raise BrowserError(f"This Mac has data at {folder.name}, and a test never touches it")
        write(folder, case.site.origin, time.time())
        try:
            with_new_profile(action)(case)
        finally:
            remove(folder)
    return start


def run(browser: Browser, evidence: Evidence) -> None:
    require_hosted_runner()
    run_cases(browser, evidence, {
        "a profile of Firefox": with_files(FIREFOX, write_firefox, from_firefox),
        "two profiles of Edge": with_files(EDGE, write_chrome, from_edge),
        "a long history from Edge": with_files(EDGE, write_long_history, long_history)})
