# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Import from Arc: an invented sidebar at the usual place becomes Spaces, folders, pinned tabs and Favorites (#4339).

The import is a sheet over the browser window. In 0.3.6 it is a picture of a gate with other words. In an older release
the Library asks for a file instead, so its cases stop at the first step.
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
from scenarios.panel_typing import FIRST as TYPED, open_page
from scenarios.session import find, press, press_key, text_of
from steps import Case, app_nodes, run_cases, use_language, with_new_profile
from tabs import comes_on_screen, open_tabs, quit_app


ARC = Path.home() / "Library/Application Support/Arc"
OWN = "heron"
FIRST = {"default": True}
STUDIO = {"custom": {"_0": {"directoryBasename": "Profile 1"}}}
SPACES = {"Garden": ["plan", "plants", "beds"], "Clients": ["board"]}
FAVORITE = "mail"
WORDS = {
    "en": {"import": "Import…", "browsers": "Import from another browser", "found": "Ready to import from",
           "choose": "Choose Items", "back": "import.back", "missing": "No Arc data on this Mac.",
           "bring": "Import 2 Spaces", "arrived": "Import complete", "done": "Done"},
    "he": {"import": "ייבוא…", "browsers": "ייבוא מדפדפן אחר", "found": "הכול מוכן לייבוא",
           "choose": "בחירת פריטים", "back": "import.back", "missing": "אין במק הזה נתונים של Arc.",
           "bring": "ייבוא שני מרחבים", "arrived": "הייבוא הושלם", "done": "סיום"}}
OLD_WORDS = {
    "en": {"browsers": "Which browser are you coming from?", "found": "You have reached the gate.",
           "back": "Back", "arrived": "Welcome to Shaar.", "done": "Start Browsing"},
    "he": {"browsers": "מאיזה דפדפן אתם מגיעים?", "found": "הגעתם לשער.",
           "back": "חזרה", "arrived": "ברוכים הבאים לשער.", "done": "מתחילים לגלוש"}}
OPENINGS, GROWTH = 5, 6  # How often the import opens, and how many megabytes more may stay after all of them.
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

def words(case: Case, language: str = "en") -> dict[str, str]:
    return WORDS[language] | (OLD_WORDS[language] if case.browser.has_old_setup else {})


def window_text(case: Case) -> str:
    keys = ("title", "label", "value")
    return without_isolates(" | ".join(str(node[key]) for node in app_nodes(case) for key in keys if node.get(key)))


def wait_for_text(case: Case, text: str, timeout: float = 15) -> bool:
    return bool(wait_until(lambda: text in window_text(case), timeout, 0.4))


def wait_for_library_import(case: Case, items: str, timeout: float) -> bool:
    """An import without new Spaces or tabs no longer asks the person to sign in again."""
    summary = f"Now in Shaar: {items}"
    if case.browser.has_old_setup:
        return wait_for_text(case, summary + ".", timeout)

    heading = words(case)["arrived"]

    def arrived() -> bool:
        nodes = app_nodes(case)
        return (any(node.get("role") == "AXHeading" and text_of(node) == heading for node in nodes)
                and any(node.get("role") == "AXStaticText" and without_isolates(text_of(node)) == summary
                        for node in nodes))

    return bool(wait_until(arrived, timeout, 0.4))


def library(case: Case) -> str:
    """What the Library says. It is a panel over the window, like the history before engine 73."""
    return history_view.text(case.browser)


def open_import(case: Case, language: str = "en", source: str = "Arc") -> None:
    """Library, Import and the browser. Its data is read at once."""
    press_key(case.browser, "b", "cmd+alt")
    if not wait_until(lambda: library(case), 8, 0.3):
        raise BrowserError("Option-Command-B did not open the Library")
    choose_browser(case, source, language)


def choose_browser(case: Case, source: str, language: str = "en") -> None:
    """From the open Library."""
    said = words(case, language)
    press(case.browser, said["import"])
    if case.browser.has_old_setup:
        press(case.browser, source, "AXMenuItem")
        return
    if not wait_for_text(case, said["browsers"]):
        raise BrowserError("Import did not show the browsers")
    press_source(case, source)


def press_source(case: Case, source: str) -> None:
    """In the list of browsers, which has more than the name on each button."""
    if case.browser.has_old_setup:
        press(case.browser, source, "AXButton", prefix=True)
    else:
        press(case.browser, f"import.source.{source.lower()}")


def loaded(case: Case) -> list[str]:
    seen = {report.get("page") for report in case.site.reports}
    return [name for name in PAGES if name in seen]


def memory(case: Case) -> int:
    """Megabytes that the app itself holds, as macOS counts them."""
    said = subprocess.run(["footprint", "-p", str(case.browser.pid)], capture_output=True, text=True).stdout
    found = re.search(r"Footprint: ([\d.]+) (KB|MB|GB)", said)
    return round(float(found[1]) * {"KB": 1 / 1024, "MB": 1, "GB": 1024}[found[2]]) if found else 0


def reach_what_was_found(case: Case, source: str = "Arc", timeout: float = 15) -> str:
    """What the import says before anything is added."""
    open_import(case, source=source)
    return wait_for_found(case, timeout)


def wait_for_found(case: Case, timeout: float = 15) -> str:
    if not wait_for_text(case, words(case)["found"], timeout):
        raise BrowserError("The import did not show what it found")
    case.look("found")
    return window_text(case)


def check_found(case: Case) -> None:
    found = reach_what_was_found(case)
    case.check("the import says what will be copied",
               "Shaar will copy 2 Spaces with 4 pinned tabs and 1 Favorite from Arc." in found, found)


def bring_over(case: Case) -> None:
    press(case.browser, "Import 2 Spaces", "AXButton")
    case.check("the import ends", wait_for_text(case, words(case)["arrived"]), window_text(case))
    case.look("arrived")


def import_and_restart(case: Case) -> None:
    open_tabs(case, [OWN])
    before = memory(case)
    check_found(case)
    with_import = memory(case)
    bring_over(case)
    at_end = memory(case)
    case.check("the window shows the first new Space", "Page plan" in window_text(case), window_text(case))
    time.sleep(3)
    case.check("no imported page loads by itself", not loaded(case), loaded(case))
    said = words(case)
    press(case.browser, said["done"], "AXButton")
    case.check("the import is gone", bool(wait_until(lambda: said["arrived"] not in window_text(case), 5)))
    time.sleep(5)
    case.save("measures.json", {
        "megabytes": {"before": before, "import": with_import, "end": at_end, "closed": memory(case)}})
    quit_app(case)
    check_saved(case)
    case.browser.launch()
    open_import(case)
    case.check("a second import knows its Spaces", wait_for_text(case, "Everything is already in Shaar."),
               window_text(case))
    case.look("second-import")
    button = find(case.browser, "Import", "AXButton")
    case.check("nothing is chosen for a second import", button and not button.get("enabled", True), button)


def expect(case: Case, said: dict[str, str], step: str, timeout: float = 15) -> None:
    case.check(f"the step {step!r} shows", wait_for_text(case, said[step], timeout), window_text(case))
    time.sleep(1)  # The step before is still going out.
    case.look(step)


def close_import(case: Case) -> None:
    """Escape closes it. In 0.3.6 the first Escape goes back to the browsers."""
    said = words(case)
    for _ in range(2):
        press_key(case.browser, "escape")
        if wait_until(lambda: not any(said[step] in window_text(case) for step in ("found", "browsers")), 3):
            return
    raise BrowserError("Escape did not close the import")


def memory_stays(case: Case) -> None:
    """Opens and closes the import some times. What it leaves behind must not grow."""
    open_tabs(case, [OWN])
    sizes = [memory(case)]
    for _ in range(OPENINGS):
        open_import(case)
        if not wait_for_text(case, words(case)["found"]):
            raise BrowserError("The import did not open")
        close_import(case)
        time.sleep(4)
        sizes.append(memory(case))
    case.save("memory.json", {"megabytes after each opening": sizes})
    case.check("the memory does not grow with each opening", sizes[-1] - sizes[1] <= GROWTH, sizes)


def keys_stay_in_the_import(case: Case) -> None:
    """A page with the cursor in a field lies under the import. No key may reach it (#4368)."""
    open_page(case, TYPED)
    clicked = case.browser.click_page(TYPED, "field")
    case.desktop.type("a")
    case.check("control: a letter arrives in the page before the import opens",
               case.site.wait(TYPED, "keydown", since=clicked, timeout=5))
    open_import(case)
    if not wait_for_text(case, words(case)["found"]):
        raise BrowserError("The import did not open")
    time.sleep(2)  # The Library is a sheet too, and the window comes into use again when it has gone.
    opened = time.monotonic()
    press_key(case.browser, "right")
    case.desktop.type("x")
    close_import(case)
    heard = [item["data"].get("key") for item in case.site.events(TYPED, "keydown", since=opened)]
    case.look("closed")
    case.check("the page under the import hears no key", not heard, heard)
    after = time.monotonic()
    case.desktop.type("b")
    case.check("the page has the keyboard again after the import",
               case.site.wait(TYPED, "keydown", since=after, timeout=5))


def leave_one_tab_out(case: Case) -> None:
    name = "a tab that is left out does not count"
    if case.browser.has_old_setup:
        case.not_tested(name, "0.3.6 leaves tabs out in its picture of the sidebar")
        return
    reach_what_was_found(case)
    press(case.browser, words(case)["choose"], "AXButton")
    press(case.browser, "Page plan", "AXCheckBox")
    case.look("items")
    found = "Shaar will copy 2 Spaces with 3 pinned tabs and 1 Favorite from Arc."
    case.check(name, wait_for_text(case, found, 5), window_text(case))


def every_step(language: str) -> Callable[[Case], None]:
    """A picture of each step. Without the file for a moment, to see the step for nothing found."""
    def walk_through(case: Case) -> None:
        said = words(case, language)
        open_tabs(case, [OWN])
        quit_app(case)
        use_language(case.browser, language)
        case.browser.launch()
        open_import(case, language)
        expect(case, said, "found")
        press(case.browser, said["back"], "AXButton")
        expect(case, said, "browsers")
        hidden = SIDEBAR.rename(SIDEBAR.with_suffix(".hidden"))
        try:
            press_source(case, "Arc")
            expect(case, said, "missing")
        finally:
            hidden.rename(SIDEBAR)
        press(case.browser, said["back"], "AXButton")
        press_source(case, "Arc")
        expect(case, said, "found")
        press(case.browser, said["bring"], "AXButton")
        expect(case, said, "arrived")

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


def undo(case: Case) -> None:
    open_tabs(case, [OWN])
    time.sleep(2)  # The app writes a change at once, so a short wait is enough.
    before = saved(case)
    check_found(case)
    bring_over(case)
    press(case.browser, "Undo Import", "AXButton")
    case.check("after Undo the import shows again what it found", wait_for_text(case, words(case)["found"], 30),
               window_text(case))
    case.look("undone")
    close_import(case)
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
            "import and restart": with_new_profile(import_and_restart),
            "undo an import": with_new_profile(undo),
            "leave a tab out": with_new_profile(leave_one_tab_out),
            "open and close": with_new_profile(memory_stays),
            "keys during the import": with_new_profile(keys_stay_in_the_import),
            "every step in Hebrew": with_new_profile(every_step("he")),
            "every step in English": with_new_profile(every_step("en"))})
    finally:
        remove(ARC)
