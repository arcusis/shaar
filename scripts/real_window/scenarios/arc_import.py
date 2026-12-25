# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Import from Arc: an invented sidebar at the usual place becomes Spaces, folders, pinned tabs and Favorites (#4339).

The first release with the gate is 0.3.6. In an older one the Library asks for a file instead, so its cases stop at
the first step. The app writes to the log how many pictures its walk had, and this keeps the numbers.
"""

from __future__ import annotations

from collections.abc import Callable
import json
from pathlib import Path
import re
import subprocess
import time

from browser import Browser, BrowserError
from desktop import remove, require_hosted_runner, wait_until, without_isolates
from evidence import Evidence
import history_view
from reduce_motion import reduce_motion
from scenarios.panel_typing import FIRST as TYPED, open_page
from scenarios.session import find, press, press_key
from steps import Case, app_nodes, run_cases, use_language, with_new_profile
from tabs import comes_on_screen, open_tabs, quit_app


ARC = Path.home() / "Library/Application Support/Arc"
OWN = "heron"
FIRST = {"default": True}
STUDIO = {"custom": {"_0": {"directoryBasename": "Profile 1"}}}
SPACES = {"Garden": ["plan", "plants", "beds"], "Clients": ["board"]}
FAVORITE = "mail"
WORDS = {
    "en": {"import": "Import…", "found": "You have reached the gate.", "choose": "Choose Items",
           "choosing": "Click a tab or folder", "done": "Done", "back": "Back",
           "browsers": "Which browser are you coming from?", "missing": "No Arc data on this Mac.",
           "bring": "Import 2 Spaces", "arrived": "Welcome to Shaar."},
    "he": {"import": "ייבוא…", "found": "הגעתם לשער.", "choose": "בחירת פריטים",
           "choosing": "לחצו על לשונית", "done": "סיום", "back": "חזרה",
           "browsers": "מאיזה דפדפן אתם מגיעים?",
           "missing": "אין במק הזה נתונים של Arc.",
           "bring": "ייבוא שני מרחבים", "arrived": "ברוכים הבאים לשער."}}
WALK, WALK_PICTURES = 3.6, 5  # How many seconds the walk takes, and how many pictures the cases take of it.
OPENINGS, GROWTH = 5, 6  # How often the gate opens, and how many megabytes more may stay after all of them.
SIDEBAR = ARC / "StorableSidebar.json"
PAGES = [FAVORITE, *(page for pages in SPACES.values() for page in pages)]


# The invented sidebar

def page(name: str, origin: str) -> dict:
    return {"id": name, "childrenIds": [], "data": {"tab": {
        "savedURL": f"{origin}/titled.html?name={name}", "savedTitle": f"Page {name}"}}}


def box(name: str, children: list[str]) -> dict:
    return {"id": name, "childrenIds": children, "data": {"itemContainer": {}}}


def folder(name: str, children: list[str]) -> dict:
    return {"id": name, "title": name, "childrenIds": children, "data": {"list": {}}}


def space(name: str, profile: dict, emoji: str) -> dict:
    return {"id": f"space-{name}", "title": name, "containerIDs": ["pinned", f"in-{name}"], "profile": profile,
            "customInfo": {"iconType": {"emoji_v2": emoji}}}


def sidebar(origin: str) -> dict:
    """Two profiles. The first has a Favorite and a Space with a folder in a folder, the other only a Space."""
    broken = {"id": "broken", "data": {"tab": {"savedURL": "javascript:alert(1)", "savedTitle": "Broken"}}}
    items = [box("top", [FAVORITE]), box("in-Garden", ["plan", "Outside", "broken"]), box("in-Clients", ["board"]),
             folder("Outside", ["Raised", "plants"]), folder("Raised", ["beds"]), broken,
             *(page(name, origin) for name in PAGES)]
    spaces = [space("Garden", FIRST, "🌱"), space("Clients", STUDIO, "💼")]
    main = {"items": keyed(items), "spaces": keyed(spaces), "topAppsContainerIDs": [FIRST, "top"]}
    return {"version": 1, "sidebar": {"containers": [{"global": {}}, main]}}


def keyed(objects: list[dict]) -> list:
    """The identity of every object stands in front of it."""
    return [part for item in objects for part in (item["id"], item)]


# What Shaar saved

def saved(case: Case) -> dict:
    return json.loads((case.browser.data_directories()[0] / "workspace.json").read_text())["catalog"]


def names(catalog: dict, kind: str) -> list[str]:
    return [item["name"] for item in catalog[kind]]


def tree_of(space_saved: dict) -> dict[str, str]:
    """The title of every pinned tab with the folders that it is in."""
    folders = {item["id"]: item for item in space_saved["folders"]}

    def place(identity: str | None) -> list[str]:
        if not identity:
            return []
        return [*place(folders[identity].get("parentID")), folders[identity]["name"]]
    return {tab["title"]: " / ".join(place(tab.get("folderID"))) for tab in space_saved["tabs"]}


# The steps

def window_text(case: Case) -> str:
    keys = ("title", "label", "value")
    return without_isolates(" | ".join(str(node[key]) for node in app_nodes(case) for key in keys if node.get(key)))


def wait_for_text(case: Case, text: str, timeout: float = 15) -> bool:
    return bool(wait_until(lambda: text in window_text(case), timeout, 0.4))


def library(case: Case) -> str:
    """What the Library says. It is a panel over the window, like the history before engine 73."""
    return history_view.text(case.browser)


def open_gate(case: Case, language: str = "en", source: str = "Arc") -> None:
    """Library, Import and the browser. Its data is read as soon as the gate shows."""
    press_key(case.browser, "b", "cmd+alt")
    if not wait_until(lambda: library(case), 8, 0.3):
        raise BrowserError("Option-Command-B did not open the Library")
    press(case.browser, WORDS[language]["import"])
    press(case.browser, source, "AXMenuItem")


def loaded(case: Case) -> list[str]:
    seen = {report.get("page") for report in case.site.reports}
    return [name for name in PAGES if name in seen]


def memory(case: Case) -> int:
    """Megabytes that the app itself holds, as macOS counts them."""
    said = subprocess.run(["footprint", "-p", str(case.browser.pid)], capture_output=True, text=True).stdout
    found = re.search(r"Footprint: ([\d.]+) (KB|MB|GB)", said)
    return round(float(found[1]) * {"KB": 1 / 1024, "MB": 1, "GB": 1024}[found[2]]) if found else 0


def walk_report(since: float) -> dict | None:
    """What the app says in the log about the pictures of its walk."""
    seconds = int(time.monotonic() - since) + 2
    said = subprocess.run(
        ["log", "show", "--info", "--last", f"{seconds}s", "--style", "compact", "--predicate",
         'subsystem == "com.arcusis.browser" AND category == "import"'], capture_output=True, text=True).stdout
    found = re.search(r"(\d+) pictures, (\d+) a second, longest gaps (.+)", said)
    if not found:
        return None
    stops = [f"{length} ms at {place} %" for length, place in re.findall(r"(\d+) ms at (\d+) %", found[3])]
    return {"pictures": int(found[1]), "a second": int(found[2]), "longest stops": stops}


def reach_the_gate(case: Case) -> None:
    open_gate(case)
    if not wait_for_text(case, "You have reached the gate."):
        raise BrowserError("The gate did not show what it found")
    found = window_text(case)
    case.look("found")
    case.check("the gate says what will be copied",
               "Shaar will copy 2 Spaces with 4 pinned tabs and 1 Favorite from Arc." in found, found)


def import_and_restart(case: Case) -> None:
    open_tabs(case, [OWN])
    before = memory(case)
    reach_the_gate(case)
    with_gate = memory(case)
    started = time.monotonic()
    press(case.browser, "Import 2 Spaces", "AXButton")
    time.sleep(WALK + 1)  # A picture or a look at the elements would hold up the walk that is measured.
    case.check("the welcome comes after the walk", wait_for_text(case, "Welcome to Shaar."), window_text(case))
    case.look("arrived")
    walk = walk_report(started)
    at_end = memory(case)
    case.check("the app counted the pictures of its walk", walk, walk)
    case.check("the window shows the first new Space", "Page plan" in window_text(case), window_text(case))
    time.sleep(3)
    case.check("no imported page loads by itself", not loaded(case), loaded(case))
    press(case.browser, "Start Browsing", "AXButton")
    case.check("the gate is gone", bool(wait_until(lambda: "Welcome to Shaar." not in window_text(case), 5)))
    time.sleep(5)
    case.save("measures.json", {
        "walk": walk, "megabytes": {"before": before, "gate": with_gate, "welcome": at_end, "closed": memory(case)}})
    quit_app(case)
    check_saved(case)
    case.browser.launch()
    open_gate(case)
    case.check("a second import knows its Spaces", wait_for_text(case, "Everything is already in Shaar."),
               window_text(case))
    case.look("second-import")
    button = find(case.browser, "Import", "AXButton")
    case.check("nothing is chosen for a second import", button and not button.get("enabled", True), button)


def expect(case: Case, words: dict[str, str], step: str, timeout: float = 15) -> None:
    case.check(f"the step {step!r} shows", wait_for_text(case, words[step], timeout), window_text(case))
    time.sleep(1)  # The step before is still going out.
    case.look(step)


def close_gate(case: Case) -> None:
    for _ in range(2):  # To the browsers, and out of the gate.
        press_key(case.browser, "escape")
    if not wait_until(lambda: not any(WORDS["en"][step] in window_text(case) for step in ("found", "browsers")), 5):
        raise BrowserError("Escape did not close the gate")


def memory_stays(case: Case) -> None:
    """Opens and closes the gate some times. What it leaves behind must not grow."""
    open_tabs(case, [OWN])
    sizes = [memory(case)]
    for _ in range(OPENINGS):
        open_gate(case)
        if not wait_for_text(case, WORDS["en"]["found"]):
            raise BrowserError("The gate did not open")
        close_gate(case)
        time.sleep(4)
        sizes.append(memory(case))
    case.save("memory.json", {"megabytes after each opening": sizes})
    case.check("the memory does not grow with each opening", sizes[-1] - sizes[1] <= GROWTH, sizes)


def keys_stay_at_the_gate(case: Case) -> None:
    """A page with the cursor in a field lies under the gate. Nobody sees it, so no key may reach it (#4368)."""
    open_page(case, TYPED)
    clicked = case.browser.click_page(TYPED, "field")
    case.desktop.type("a")
    case.check("control: a letter arrives in the page before the gate opens",
               case.site.wait(TYPED, "keydown", since=clicked, timeout=5))
    open_gate(case)
    if not wait_for_text(case, WORDS["en"]["found"]):
        raise BrowserError("The gate did not open")
    time.sleep(2)  # The Library is a sheet, and the window comes into use again when it has gone.
    opened = time.monotonic()
    press_key(case.browser, "right")
    case.desktop.type("x")
    press_key(case.browser, "escape")
    case.check("Escape goes back to the browsers", wait_for_text(case, WORDS["en"]["browsers"], 5), window_text(case))
    press_key(case.browser, "return")
    press_key(case.browser, "escape")
    closed = wait_until(lambda: WORDS["en"]["browsers"] not in window_text(case), 5)
    heard = [item["data"].get("key") for item in case.site.events(TYPED, "keydown", since=opened)]
    case.look("closed")
    case.check("Escape at the browsers closes the gate", closed, window_text(case))
    case.check("the page under the gate hears no key", not heard, heard)
    after = time.monotonic()
    case.desktop.type("b")
    case.check("the page has the keyboard again after the gate",
               case.site.wait(TYPED, "keydown", since=after, timeout=5))


def with_motion(action: Callable[[Case], None]) -> Callable[[Case], None]:
    """Hosted Macs reduce motion, and then there is no walk. The setting counts for an app that starts after it."""
    def start(case: Case) -> None:
        with reduce_motion(case.desktop, False) as changed:
            case.check("control: macOS does not reduce motion", changed)
            case.browser.start_clean()
            action(case)
            if case.browser.running():
                quit_app(case)
    return start


def every_step(language: str) -> Callable[[Case], None]:
    """A picture of each step. Without the file for a moment, to see the step for nothing found."""
    words = WORDS[language]

    def walk_through(case: Case) -> None:
        open_tabs(case, [OWN])
        quit_app(case)
        use_language(case.browser, language)
        case.browser.launch()
        open_gate(case, language)
        expect(case, words, "found")
        press(case.browser, words["choose"], "AXButton")
        expect(case, words, "choosing")
        press(case.browser, words["done"], "AXButton")
        expect(case, words, "found")
        press(case.browser, words["back"], "AXButton")
        expect(case, words, "browsers")
        hidden = SIDEBAR.rename(SIDEBAR.with_suffix(".hidden"))
        try:
            press(case.browser, "Arc", "AXButton", prefix=True)
            expect(case, words, "missing")
        finally:
            hidden.rename(SIDEBAR)
        press(case.browser, words["back"], "AXButton")
        press(case.browser, "Arc", "AXButton", prefix=True)
        expect(case, words, "found")
        press(case.browser, words["bring"], "AXButton")
        for number in range(WALK_PICTURES):
            case.shoot(f"walk-{number + 1}")
        expect(case, words, "arrived")

    return walk_through


def check_saved(case: Case) -> None:
    catalog = saved(case)
    spaces = {item["name"]: item for item in catalog["spaces"]}
    case.save("catalog.json", catalog)
    case.check("both Spaces are saved after those that were there", names(catalog, "spaces")[-2:] == list(SPACES),
               names(catalog, "spaces"))
    case.check("the second Arc profile became a new profile", names(catalog, "profiles")[-1] == "Profile 1",
               names(catalog, "profiles"))
    garden = tree_of(spaces["Garden"])
    case.check("the tabs are in their folders", garden == {
        "Page plan": "", "Page plants": "Outside", "Page beds": "Outside / Raised"}, garden)
    case.check("the Favorite is saved", [item["title"] for item in catalog["favorites"]] == [f"Page {FAVORITE}"],
               catalog["favorites"])


def skip_and_undo(case: Case) -> None:
    open_tabs(case, [OWN])
    time.sleep(2)  # The app writes a change at once, so a short wait is enough.
    before = saved(case)
    reach_the_gate(case)
    started = time.monotonic()
    press(case.browser, "Import 2 Spaces", "AXButton")
    case.desktop.key("return")
    arrived = wait_for_text(case, "Welcome to Shaar.", 3)
    time.sleep(3)
    whole = walk_report(started)
    case.check("Return skips the walk", arrived and not whole, {"arrived": arrived, "whole walk": whole})
    press(case.browser, "Undo Import", "AXButton")
    case.check("the gate is back after Undo", wait_for_text(case, "You have reached the gate.", 30), window_text(case))
    case.look("undone")
    close_gate(case)
    case.check("the page from before is in front", comes_on_screen(case, OWN))
    quit_app(case)
    case.check("Undo leaves the Spaces, profiles and Favorites that were there", saved(case) == before, saved(case))


def run(browser: Browser, evidence: Evidence) -> None:
    require_hosted_runner()
    if ARC.exists():
        raise BrowserError("This Mac has an Arc folder, and a test never touches one")
    ARC.mkdir(parents=True)
    SIDEBAR.write_text(json.dumps(sidebar(browser.site.origin)))
    try:
        run_cases(browser, evidence, {
            "import and restart": with_motion(import_and_restart),
            "skip the walk and undo": with_motion(skip_and_undo),
            "open and close": with_new_profile(memory_stays),
            "keys at the gate": with_new_profile(keys_stay_at_the_gate),
            "every step in Hebrew": with_motion(every_step("he")),
            "every step in English": with_motion(every_step("en"))})
    finally:
        remove(ARC)
