# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Takes the pictures of Shaar for the website, in English and in Hebrew. It tests nothing and runs only by name.

The window has 1440 x 900 points on a display with two pixels per point, so a picture has 2880 x 1800 pixels. The names
of Spaces and profiles are made up, and the pages are those of Arcusis.
"""

from __future__ import annotations

from collections.abc import Callable
from contextlib import closing
from dataclasses import dataclass
from datetime import datetime, timedelta
import json
from pathlib import Path
import re
import sqlite3
import subprocess
import time
import uuid

from browser import Browser, BrowserError
from desktop import center, remove, require_hosted_runner, same_frame, wait_until, walk, without_isolates
from evidence import Evidence
import history_view
from retina import retina_display
from scenarios.arc_import import ARC, FIRST, SIDEBAR, box, folder as arc_folder, keyed, open_gate
from scenarios.arc_import import space as arc_space, wait_for_text
from scenarios.extensions import accept_consent, extension_list, open_store, press_add
from scenarios.long_history import chromium_time, insert
from scenarios.long_sidebar import replace_session
from scenarios.private_windows import open_private_window
from scenarios.session import close_settings, find, open_settings
from steps import Case, app_nodes, run_cases, use_language
from tabs import ROW, quit_app


ROOT = Path(__file__).resolve().parents[3]
SCREEN = 1920, 1200
WINDOW = {"x": 240, "y": 100, "width": 1440, "height": 900}
SETTINGS = {"width": 900, "height": 505}  # Ends above the folder for downloads, which is one of the test Mac.
PAGE = 1440, 900  # The size of a picture that shows a page without the window around it.
MARGIN = 12  # Points at each edge of a page that such a picture leaves out, with the round corners.
CORNER = 1900, 1180  # The pointer rests there, outside the window.
PRIVATE = {"x": 355, "y": 154, "width": 1210, "height": 792}  # The label in the toolbar needs this much room.
AT_THE_EDGE = WINDOW | {"x": SCREEN[0] - WINDOW["width"]}  # There the panel of the extensions stays in the window.
GENERAL = {"x": 510, "y": 184, "width": 900, "height": 732}
SETTLE = 6  # Seconds for the pictures and the first movement of a page.
REFUSE = re.compile(r"^(reject all|דחיית הכול)$", re.IGNORECASE)


@dataclass(frozen=True)
class Page:
    title: str
    url: str


@dataclass(frozen=True)
class Space:
    name: str
    symbol: str
    tint: str
    pinned: tuple[Page, ...]
    folder: str
    in_folder: tuple[Page, ...]
    loose: tuple[Page, ...]
    profile: int = 0  # Its place in the list of profiles.


@dataclass(frozen=True)
class Texts:
    profiles: tuple[tuple[str, str, str], ...]  # Name, symbol and color.
    favorites: tuple[Page, ...]
    spaces: tuple[Space, ...]
    others: tuple[Space, ...]  # Those of the other profiles.
    library: str
    overview: str
    query: str

    def pages(self) -> list[Page]:
        """Every page once, in the order of the sidebar."""
        found = {page.url: page for page in self.favorites}
        for space in self.spaces:
            found |= {page.url: page for page in (*space.pinned, *space.in_folder, *space.loose)}
        return list(found.values())


SHAAR = Page("Shaar: free, open-source Mac browser with Spaces", "https://shaar.arcusis.com/")
HANDBOOK = Page("Handbook: Spaces, profiles and shortcuts · Shaar", "https://shaar.arcusis.com/handbook/")
DOWNLOAD = Page("Download for Mac · Shaar", "https://shaar.arcusis.com/download/")
CHANGELOG = Page("Changelog and release notes · Shaar", "https://shaar.arcusis.com/changelog/")
ZERM = Page("Zerem: dictation and read-aloud for Mac", "https://zerm.arcusis.com/")

HOME = Page("Arcusis | Solving problems with technology.", "https://arcusis.com/")
SOFTWARE = Page("Custom software for business operations | Arcusis", "https://arcusis.com/software")
MAGAZINE = Page("Arcusis Magazine | Arcusis", "https://arcusis.com/signals")
ARTICLE = Page("How to separate client accounts in a shared browser | Arcusis",
               "https://arcusis.com/signals/shaar-spaces")
AGENTS = Page("AI agents in business workflows | Arcusis", "https://arcusis.com/software/ai-agents")
TOOLS = Page("Shaar and Zerm | Arcusis", "https://arcusis.com/tools")

HOME_HE = Page("ארקוסיס | פותרים בעיות בעזרת טכנולוגיה", "https://arcusis.com/he")
SOFTWARE_HE = Page("פיתוח תוכנה למערכות ליבה | ארקוסיס", "https://arcusis.com/he/software")
MAGAZINE_HE = Page("מגזין | ארקוסיס", "https://arcusis.com/he/signals")
ARTICLE_HE = Page("הפרדה בין חשבונות של לקוחות באותו דפדפן | ארקוסיס",
                  "https://arcusis.com/he/signals/shaar-spaces")
AGENTS_HE = Page("שילוב סוכני בינה מלאכותית בתהליכי עבודה | ארקוסיס",
                 "https://arcusis.com/he/software/ai-agents")
TOOLS_HE = Page("שער וזרם | ארקוסיס", "https://arcusis.com/he/tools")
ABOUT_HE = Page("על ארקוסיס", "https://arcusis.com/he/about")

LANGUAGES = {
    "en": Texts(
        profiles=(("Work", "briefcase", "forest"), ("Home", "house", "ocean"), ("Studio", "paintpalette", "rose")),
        favorites=(HOME, SHAAR, ZERM),
        spaces=(
            Space("Work", "briefcase", "forest", (HOME,), "Reading", (MAGAZINE, ARTICLE), (SOFTWARE, HANDBOOK)),
            Space("Research", "book", "ocean", (MAGAZINE,), "Later", (AGENTS, ARTICLE), (TOOLS,)),
            Space("Launch", "paperplane", "rose", (SHAAR,), "Texts", (HANDBOOK, CHANGELOG), (DOWNLOAD, ZERM)),
        ),
        others=(Space("Trips", "airplane", "ocean", (TOOLS,), "Ideas", (), (), 1),
                Space("Sketches", "paintbrush", "rose", (TOOLS,), "Ideas", (), (), 2)),
        library="Downloads", overview="Spaces", query="shaar"),
    "he": Texts(
        profiles=(("עבודה", "briefcase", "forest"), ("בית", "house", "ocean"),
              ("סטודיו", "paintpalette", "rose")),
        favorites=(HOME_HE, SHAAR, ZERM),
        spaces=(
            Space("עבודה", "briefcase", "forest", (HOME_HE,), "לקריאה", (MAGAZINE_HE, ARTICLE_HE),
                  (SOFTWARE_HE, HANDBOOK)),
            Space("מחקר", "book", "ocean", (MAGAZINE_HE,), "אחר כך", (AGENTS_HE, ARTICLE_HE), (ABOUT_HE,)),
            Space("השקה", "paperplane", "rose", (TOOLS_HE,), "טקסטים", (HANDBOOK, CHANGELOG),
                  (DOWNLOAD, ZERM)),
        ),
        others=(Space("טיולים", "airplane", "ocean", (TOOLS_HE,), "רעיונות", (), (), 1),
                Space("סקיצות", "paintbrush", "rose", (TOOLS_HE,), "רעיונות", (), (), 2)),
        library="הורדות", overview="מרחבים", query="ארקוסיס"),
}
SPLITS = {"en": (ARTICLE, HANDBOOK), "he": (ARTICLE_HE, TOOLS_HE)}


# The saved session

def same_id(*names: str) -> str:
    """The same id for the same names. The app keeps the icon of a site under the id of its tab or Favorite."""
    return str(uuid.uuid5(uuid.NAMESPACE_URL, "/".join(names))).upper()


def tab(place: str, page: Page, pinned: bool = False, **other: object) -> dict:
    return {"id": same_id(place, page.url), "url": page.url, "title": page.title, "isPinned": pinned, **other}


def saved_space(space: Space, profile: str) -> dict:
    folder = {"id": same_id(space.name, space.folder), "name": space.folder, "isPinned": True, "isCollapsed": False}
    tabs = [*(tab(space.name, page, True) for page in space.pinned),
            *(tab(space.name, page, True, folderID=folder["id"]) for page in space.in_folder),
            *(tab(space.name, page) for page in space.loose)]
    return {"id": same_id(space.name), "profileID": profile, "name": space.name, "symbol": space.symbol,
            "tint": space.tint, "tabs": tabs, "selectedTabID": tabs[0]["id"],
            "folders": [folder] if space.in_folder else [], "splits": []}


def saved_session(texts: Texts, profile: str, spaces: tuple[Space, ...],
                  split: tuple[Page, Page] | None = None) -> dict:
    """These Spaces, with the first tab of the first one in view, or the split."""
    ids = [profile, *(same_id("profile", name) for name, _, _ in texts.profiles[1:])]
    profiles = [{"id": number, "name": name, "symbol": symbol, "tint": tint}
                for number, (name, symbol, tint) in zip(ids, texts.profiles, strict=True)]
    made = [saved_space(space, ids[space.profile]) for space in spaces]
    if split:
        show_side_by_side(made[0], split)
    favorites = [{"id": same_id("favorite", page.url), "profileID": profile, "title": page.title,
                  "originalURL": page.url} for page in texts.favorites]
    pages = [{"favoriteID": item["id"], "tab": tab("favorite page", page)}
             for item, page in zip(favorites, texts.favorites, strict=True)]
    return {"version": 4, "profiles": profiles, "spaces": made, "selectedSpaceID": made[0]["id"], "closedTabs": [],
            "favorites": favorites, "favoritePages": pages}


def show_side_by_side(space: dict, split: tuple[Page, Page]) -> None:
    pair = [tab("split", page) for page in split]
    ids = [item["id"] for item in pair]
    space["tabs"] += pair
    space["splits"] = [{"id": same_id("split", space["name"]), "tabIDs": ids, "ratio": 0.5}]
    space["selectedTabID"] = ids[0]


# The window

class Pictures(Case):
    language = "en"
    profile = ""

    @property
    def texts(self) -> Texts:
        return LANGUAGES[self.language]

    def start(self, session: dict, shown: tuple[Page, ...]) -> None:
        """Starts the app with this session and waits for its pages."""
        quit_app(self)
        replace_session(self.browser.data_directories()[0], session)
        self.browser.launch()
        self.place(WINDOW)
        for page in shown:
            self.wait_for(page)
        time.sleep(SETTLE)

    def show(self, spaces: tuple[Space, ...]) -> None:
        """Starts the app with these Spaces and the first tab of the first one."""
        self.start(saved_session(self.texts, self.profile, spaces), spaces[0].pinned[:1])

    def place(self, target: dict) -> None:
        """Gives the front window this frame. A window near the edge gets its whole size only after it has moved."""
        def fits() -> bool:
            window = self.browser.ordinary_windows()[0]
            if not same_frame(window["frame"], target, 1):
                self.desktop.place_window(self.browser.pid, window["frame"], target)
            return same_frame(self.browser.ordinary_windows()[0]["frame"], target, 1)

        if not wait_until(fits, 5, 0.5):
            frames = [item["frame"] for item in self.browser.ordinary_windows()]
            raise BrowserError(f"No window has the frame {target}: {frames}")

    def web_areas(self) -> list[dict]:
        return [node for node in walk(self.desktop.tree(self.browser.pid))
                if node.get("role") == "AXWebArea" and node.get("frame", {}).get("width", 0) > 0]

    def wait_for(self, page: Page) -> None:
        """Every page has a title of its own. A redirect or a page with an error has another one."""
        def titles() -> list[str]:
            return [area.get("title", "") or area.get("label", "") for area in self.web_areas()]

        if not wait_until(lambda: any(page.title in title for title in titles()), 40, 0.5):
            self.look("page-missing")
            raise BrowserError(f"{page.url} did not show {page.title!r}, but {titles()}")

    def visit(self, page: Page) -> None:
        """Opens the page in the tab in use, so that its icon and its entry in the history are there later."""
        self.browser.enter_address(page.url, "l")
        self.wait_for(page)
        time.sleep(3)
        self.refuse_cookies()

    def open_favorite(self, page: Page) -> None:
        """Its page has to be open once, or its tile shows a letter instead of the icon."""
        def tile() -> dict | None:
            return next((node for node in app_nodes(self) if node.get("role") == "AXButton" and "frame" in node
                         and not node.get("identifier", "").startswith(ROW)
                         and without_isolates(node.get("label", "")) == f"{page.title}, {page.url}"), None)

        found = wait_until(tile, 10, 0.5)
        if not found:
            raise BrowserError(f"The sidebar has no Favorite {page.title!r}")
        self.desktop.click(*center(found["frame"]))
        self.wait_for(page)
        time.sleep(3)

    def refuse_cookies(self) -> None:
        refuse = next((node for area in self.web_areas() for node in walk(area) if node.get("role") == "AXButton"
                       and REFUSE.search((node.get("title") or node.get("label") or "").strip())), None)
        if refuse:
            self.desktop.click(*center(refuse["frame"]))
            time.sleep(2)

    def take(self, name: str, what: str, area: dict = WINDOW) -> None:
        """The part of the screen, and the window alone. The second one has the form of the window's corners."""
        self.desktop.move(*CORNER)
        time.sleep(1)
        screen, window = self.path(f"{name}-{self.language}.png"), self.path(f"{name}-{self.language}-window.png")
        screen.parent.mkdir(parents=True, exist_ok=True)
        region = ",".join(str(round(area[key])) for key in ("x", "y", "width", "height"))
        subprocess.run(["screencapture", "-x", f"-R{region}", screen], check=True, timeout=30)
        shown = next((item for item in self.browser.ordinary_windows() if same_frame(item["frame"], area, 1)),
                     self.browser.window())
        subprocess.run(["screencapture", "-x", "-o", f"-l{shown['id']}", window], check=True, timeout=30)
        self.save(f"{name}-{self.language}.json",
                  {"what": what, "language": self.language, "area": area, "windows": self.browser.windows(),
                   "pages": [node.get("title") for node in self.web_areas()],
                   "app": self.browser.info["CFBundleShortVersionString"],
                   "time": time.strftime("%FT%TZ", time.gmtime())})
        size = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", screen], check=True,
                              capture_output=True, text=True).stdout.split()
        expected = [str(round(area[key] * 2)) for key in ("width", "height")]
        self.check(f"{name} has two pixels per point", [size[-3], size[-1]] == expected, size)

    def recover(self) -> None:
        """A case that stops leaves the app as it is. The next one starts it again."""


# The pictures

def prepare(case: Pictures) -> None:
    """A new profile in this language that has visited every page and refused its cookies."""
    browser = case.browser
    browser.start_clean()
    Pictures.profile = profile_of(browser, case)
    for page in case.texts.pages():
        case.visit(page)
    case.show(case.texts.spaces)
    for page in case.texts.favorites:
        case.open_favorite(page)
    case.look("prepared")


def profile_of(browser: Browser, case: Pictures) -> str:
    """The engine has made this profile, so its icons and its history belong to the saved session too."""
    quit_app(case)
    use_language(browser, case.language)
    workspace = json.loads((browser.data_directories()[0] / "workspace.json").read_text())
    browser.launch()
    return workspace["windows"][0]["session"]["profiles"][0]["id"]


def main_picture(case: Pictures) -> None:
    case.show(case.texts.spaces[:1])
    case.take("main", "Sidebar with one Space, Favorites and an open folder")


def three_spaces(case: Pictures) -> None:
    case.show(case.texts.spaces)
    case.take("spaces-sidebar", "Three Spaces at the foot of the sidebar")
    case.browser.click_control(case.texts.library)
    time.sleep(1.5)
    case.browser.click_control(case.texts.overview)
    time.sleep(2)
    case.take("spaces", "Three Spaces side by side, each with its color and icon")
    case.look("spaces")


def split_view(case: Pictures) -> None:
    pair = SPLITS[case.language]
    case.start(saved_session(case.texts, case.profile, case.texts.spaces, pair), pair)
    case.take("split-view", "Split View with two pages")


def command_t(case: Pictures) -> None:
    case.show(case.texts.spaces)
    case.desktop.move(*CORNER)  # Or a row under the pointer looks chosen too.
    case.desktop.key("t", "cmd")
    case.browser.control("command-search")
    case.desktop.type(case.texts.query)
    time.sleep(3)
    case.take("command-t", f"Command-T with results for {case.texts.query}")


def settings(case: Pictures) -> None:
    case.show(case.texts.spaces + case.texts.others)
    open_settings(case.browser, "profiles")
    x = WINDOW["x"] + (WINDOW["width"] - SETTINGS["width"]) / 2
    y = WINDOW["y"] + (WINDOW["height"] - SETTINGS["height"]) / 2
    area = {"x": x, "y": y, **SETTINGS}
    case.place(area)
    time.sleep(1)
    case.take("settings-profiles", "Settings with three profiles, over the browser window")
    case.take("settings-profiles-alone", "Settings with three profiles", area)
    close_settings(case.browser)


def page_alone(case: Pictures) -> None:
    """The page without the window, for the sample window on the website."""
    case.show(case.texts.spaces[:1])
    page = max(case.web_areas(), key=lambda node: node["frame"]["width"])["frame"]
    wider = {"x": 40, "y": 60, "width": WINDOW["width"] + PAGE[0] + 2 * MARGIN - page["width"],
             "height": WINDOW["height"] + PAGE[1] + 2 * MARGIN - page["height"]}
    case.place(wider)
    time.sleep(SETTLE)
    page = max(case.web_areas(), key=lambda node: node["frame"]["width"])["frame"]
    inside = {"x": page["x"] + MARGIN, "y": page["y"] + MARGIN, "width": PAGE[0], "height": PAGE[1]}
    case.take("page-arcusis", "The page alone", inside)


# The pictures of what is new in 0.3.6

STORE = "https://chromewebstore.google.com/detail"
EXTENSIONS = {  # None of them changes how a page looks.
    "Bitwarden": f"{STORE}/bitwarden-password-manage/nngceckbapebfimnlniiiahkandclblb",
    "uBlock Origin Lite": f"{STORE}/ublock-origin-lite/ddkjiahejlhfcafbddmgiahcphecmpfh",
    "Privacy Badger": f"{STORE}/privacy-badger/pkehgijcmpdhfbdbbnkijodmdjhbjlgp",
    "Raindrop.io": f"{STORE}/raindropio/ldgfbffkinooeloadekpmfoklnobpien",
}
DAYS = (0, 1, 2, 4, 6, 9, 13, 20, 27, 41, 60, 88, 120, 170, 230, 300)  # The days ago that have visits.
GATE = {"Garden": ("🌱", {"Beds": ["Raised beds", "What to sow in March"]}, ["Plan of the garden", "Seed list"]),
        "Clients": ("💼", {"Offers": ["Offer for the bakery"]}, ["Board", "Invoices"]),
        "Travel": ("🧳", {"Lisbon": ["Hotel", "Train times"]}, ["Packing list"])}
GATE_FAVORITES = ("Mail", "Calendar", "Notes")


def install_extensions(case: Pictures) -> None:
    """The store closes itself to a click at times, so each extension gets three tries."""
    case.show(case.texts.spaces)
    for name, address in EXTENSIONS.items():
        for _ in range(3):
            if open_store(case, address=address) and press_add(case):
                accept_consent(case)
                time.sleep(8)
                break
            case.look("no-consent")
        else:
            case.not_tested(name, "the store did not install it")


def extensions(case: Pictures) -> None:
    case.show(case.texts.spaces[:1])
    case.place(AT_THE_EDGE)
    extension_list(case)
    time.sleep(3)
    case.take("extensions", "The Extensions panel over the browser window", AT_THE_EDGE)
    case.look("extensions")


def settings_page(section: str, name: str, what: str) -> Callable[[Pictures], None]:
    def taken(case: Pictures) -> None:
        case.show(case.texts.spaces + case.texts.others)
        open_settings(case.browser, section)
        case.place(GENERAL)
        time.sleep(2)
        case.take(name, what, GENERAL)
        close_settings(case.browser)
    return taken


def private_window(case: Pictures) -> None:
    case.show(case.texts.spaces[:1])
    open_private_window(case)
    case.place(PRIVATE)
    time.sleep(2)
    if find(case.browser, "command-search", timeout=1):
        case.desktop.key("escape")
        time.sleep(1)
    case.take("private-window", "A private window with its start page", PRIVATE)
    case.look("private-window")


def visits(pages: list[Page]) -> list[tuple[Page, float]]:
    """Invented times. Each day has other pages, the newest of today a few minutes ago."""
    found = []
    for turn, days in enumerate(DAYS):
        last = datetime.now() - timedelta(days=days, minutes=7)
        if days:
            last = last.replace(hour=17, minute=42)
        for number in range(4 + turn % 4):
            page = pages[(turn * 3 + number * 2) % len(pages)]
            found.append((page, (last - timedelta(minutes=number * (23 + turn % 5))).timestamp()))
    return found


def fill_history(folder_of_app: Path, pages: list[Page]) -> None:
    """Writes into the database of the profile that has visited our pages. The visits of this run go away."""
    for path in sorted(folder_of_app.glob("Chromium/*/History")):
        with closing(sqlite3.connect(path)) as database, database:
            database.row_factory = sqlite3.Row
            row = database.execute("SELECT visits.* FROM visits JOIN urls ON urls.id = visits.url WHERE urls.url = ?",
                                   (HOME.url,)).fetchone()
            if not row:
                continue
            model = {key: row[key] for key in row.keys() if key != "id"}
            known = {item["url"]: item["id"] for item in database.execute("SELECT id, url FROM urls")}
            database.execute("DELETE FROM visits")
            ours = {page.url for page in pages}
            database.executemany("DELETE FROM urls WHERE id = ?",
                                 [(number,) for url, number in known.items() if url not in ours])
            for page, seconds in sorted(visits(pages), key=lambda item: item[1]):
                when = chromium_time(seconds)
                if page.url not in known:
                    known[page.url] = insert(database, "urls", {"url": page.url, "title": page.title,
                                                                "visit_count": 1, "last_visit_time": when})
                database.execute("UPDATE urls SET last_visit_time = ?, title = ? WHERE id = ?",
                                 (when, page.title, known[page.url]))
                insert(database, "visits", {**model, "url": known[page.url], "visit_time": when, "from_visit": 0,
                                            "visit_duration": 0})
            return
    raise BrowserError("No profile has visited the first page")


def history(case: Pictures) -> None:
    case.show(case.texts.spaces[:1])
    quit_app(case)
    fill_history(case.browser.data_directories()[0], case.texts.pages())
    case.browser.launch()
    case.place(WINDOW)
    case.wait_for(HOME)
    time.sleep(SETTLE)
    history_view.open_history(case.browser)
    time.sleep(4)
    case.take("history", "The history as a page, with today, the days before and the calendar")
    case.look("history")


def invented_sidebar() -> dict:
    """Three Spaces of nobody, with pages that do not exist."""
    def page(name: str) -> dict:
        address = "https://example.com/" + name.lower().replace(" ", "-")
        return {"id": name, "childrenIds": [], "data": {"tab": {"savedURL": address, "savedTitle": name}}}

    items = [box("top", [*GATE_FAVORITES]), *map(page, GATE_FAVORITES)]
    for name, (_, folders, tabs) in GATE.items():
        items.append(box(f"in-{name}", [*folders, *tabs]))
        items += [arc_folder(title, inside) for title, inside in folders.items()]
        items += [page(title) for title in (*tabs, *(title for inside in folders.values() for title in inside))]
    spaces = [arc_space(name, FIRST, emoji) for name, (emoji, _, _) in GATE.items()]
    main = {"items": keyed(items), "spaces": keyed(spaces), "topAppsContainerIDs": [FIRST, "top"]}
    return {"version": 1, "sidebar": {"containers": [{"global": {}}, main]}}


def gate(case: Pictures) -> None:
    if ARC.exists():
        raise BrowserError("This Mac has data of Arc, and a picture never touches it")
    case.show(case.texts.spaces[:1])
    ARC.mkdir(parents=True)
    try:
        SIDEBAR.write_text(json.dumps(invented_sidebar()))
        open_gate(case)
        if not wait_for_text(case, "You have reached the gate."):
            raise BrowserError("The gate did not show what it found")
        time.sleep(4)
        case.take("import-gate", "The import gate with three invented Spaces from Arc")
        case.look("import-gate")
    finally:
        remove(ARC)


ACTIONS: dict[str, Callable[[Pictures], None]] = {
    "prepare": prepare, "private window": private_window, "gate": gate,
    "general settings": settings_page("general", "sleeping-tabs-settings", "Settings, General, with the sleeping tabs"),
    "history": history, "install extensions": install_extensions, "extensions": extensions,
    "extension settings": settings_page("extensions", "extensions-settings", "Settings, Extensions"),
}


def in_language(language: str) -> dict[str, Callable[[Pictures], None]]:
    def spoken(action: Callable[[Pictures], None]) -> Callable[[Pictures], None]:
        def run_it(case: Pictures) -> None:
            case.language = language
            action(case)
        return run_it
    return {f"{language} {name}": spoken(action) for name, action in ACTIONS.items()}


def run(browser: Browser, evidence: Evidence) -> None:
    require_hosted_runner()
    subprocess.run(["defaults", "write", "-g", "AppleShowScrollBars", "WhenScrolling"], check=True)
    with retina_display(ROOT / "build/real-window-tools", *SCREEN) as display:
        evidence.save("website_pictures", "display.json", {**display, "session": browser.desktop.session()})
        for language in LANGUAGES:
            run_cases(browser, evidence, in_language(language), Pictures)
