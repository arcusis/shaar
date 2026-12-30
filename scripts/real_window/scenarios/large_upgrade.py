# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The update from the last release for somebody with much data: 6 profiles, 20 Spaces and 1,000 tabs.

The old version is the last release, or the one in UPDATE_FROM.

A person first uses it with its two empty Spaces: two sign-ins, a visited page, a bookmark, a permission and an
extension. Then the windows, Spaces, tabs and closed tabs come in as a file, because 0.3.4 can leave a person waiting
for most of a minute with that many. What the old version shows and saves after its next start is what the new build
has to show and keep, also when it is killed during its first start. At the end the old version opens the data again.
What gets lost on this way back is only written down.

In between the scenario measures both builds with the same data: from Return to the loaded page, and from the key that
goes to a far Space to its list. A long time fails nothing. Only a missing one does.

Once the large session is there, nothing asks the app about its elements. That makes it build them all and stand
still for up to a minute, which no person sees. The pages tell the test server when they are on screen, the files say
what is saved, and pictures show the rest.

When the last release itself is under test, it is both builds, so its run is the control of this scenario. It
gets more time for everything and shows fewer Spaces. The new build has the time of every other scenario.

Two settings stay as they are in a new installation: a start without the last tabs would leave nothing to compare,
and a question before quitting would stop every Command-Q here.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from dataclasses import dataclass, field
import filecmp
from functools import partial
import json
from pathlib import Path
import plistlib
import secrets
import shutil
import socket
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import DesktopError, remove, wait_until
from evidence import Evidence
import saved_data
from saved_data import Items
from scenarios.certificate_choice import PASSWORD, app_signature, named_keychains, own_keychain, security
from scenarios.dialogs import PromptCase
from scenarios.extensions import (NAME as EXTENSION, STORE, StoreUnavailable, accept_consent, is_dark, open_store,
                                  open_white_page, press_add)
from scenarios.links_and_mini_windows import open_link
from scenarios.open_from_other_apps import mini_windows
from scenarios.profiles import HEADER
from scenarios.session import AccountHandler, account, is_user, kill, open_account, press, press_key, sign_in, text_of
from scenarios.update import KEYCHAIN_SERVICES, forget_keychain_item, read_info, replaced_app, stop
from scenarios.upgrade_retention import (CROSS_SIG_REASON, dismiss_security_agent, grant_in_old_version,
                                         install_old_version, is_cross_signature_adhoc, keychain_prompts)
from site_server import Handler
import speed
from steps import run_cases
from tabs import comes_on_screen, open_page, quit_app
import toolchain


OLD, NEW = "the old version", "the new build"
# Where a build waits while the other one is installed. replaced_app puts the first one back.
PARKED = {NEW: "Shaar build under test", OLD: "Shaar before the update"}
SETTINGS: Items = {"settingsAppearance": "dark", "settingsSleepInactiveTabs": False, "settingsSleepTimeoutMinutes": 30,
                   "settingsNeverSleepHosts": "example.com, example.org", "developmentModeEnabled": False,
                   "settingsOfferToSaveCardsAndAddresses": False, "launchSoundEnabled": False,
                   "inspectorSourceEditor": "zed"}
AI_CONTROL_SWITCH = "AIControlIsOn"
KEPT, MINI = "heron", "mini-heron"
IN_USE = ("choices for profiles", "settings", saved_data.ENGINE_KIND)  # What stays as it is while a person browses.
SECOND_WINDOW = ("second-1", "second-2", "second-3")
START_LIMIT, QUIET = 90, 12  # Seconds for a window to appear, and then for a question of macOS.
SAVE_SECONDS = 4
KILL_AFTER = (2, 5, 9)
PATIENCE = 160  # More seconds for the old version. 0.3.4 stood still for up to 55 with this session.
SPACES_OF_OLD = 3  # How many Spaces of the old version are looked at. The third one has the split.
CASE = "update with much data"
FIT_TO_COMPARE = "every Space that the old version has saved shows a page of the large session"
NO_MORE_QUESTIONS = "macOS asks for the Keychain no more often than with the old version"
SIGNED_IN = "both profiles are still signed in"


@dataclass
class Update:
    """What the cases hand on to each other."""
    browser: Browser
    folder: Path  # For copies. The app does not know it.
    crossed: bool  # The new build has no signature of a release, so macOS takes it for another app.
    control: bool = False  # The old version is also the new build.
    before: dict[str, Items] = field(default_factory=dict)
    resets: dict[str, list[str]] = field(default_factory=dict)
    used: dict[str, Items] = field(default_factory=dict)
    workspace: dict = field(default_factory=dict)
    shown: dict = field(default_factory=dict)
    questions: int = 0
    made: bool = False  # The large session lies in the folder of the old version.
    extension: bool = False
    starts: list[dict] = field(default_factory=list)
    speed: dict[str, dict] = field(default_factory=dict)

    @property
    def data(self) -> Path:
        return self.browser.data_directories()[0]

    @property
    def identifier(self) -> str:
        return self.browser.info["CFBundleIdentifier"]

    def read(self) -> dict[str, Items]:
        saved = self.settings()
        return saved_data.all_items(self.data, {name: saved.get(name) for name in SETTINGS})

    def settings(self) -> Items:
        done = subprocess.run(["defaults", "export", self.identifier, "-"], capture_output=True, check=True)
        return plistlib.loads(done.stdout)

    def keep_copy(self) -> None:
        subprocess.run(["ditto", self.data, self.folder / "data"], check=True)
        subprocess.run(["defaults", "export", self.identifier, self.folder / "settings.plist"], check=True)

    def put_copy_back(self) -> None:
        stop(self.browser)
        shutil.rmtree(self.data)
        subprocess.run(["ditto", self.folder / "data", self.data], check=True)
        subprocess.run(["defaults", "delete", self.identifier], capture_output=True)
        subprocess.run(["defaults", "import", self.identifier, self.folder / "settings.plist"], check=True)

    def install(self, build: str) -> None:
        """Puts this build in the place of the other one, as an update does. The data stays."""
        stop(self.browser)
        app = self.browser.app
        parked, other = app.with_name(PARKED[build]), app.with_name(PARKED[NEW if build == OLD else OLD])
        if parked.exists():
            app.rename(other)
            parked.rename(app)
            self.browser.info = read_info(self.browser)
        self.browser.patience = PATIENCE if build == OLD or self.control else 0

    def require_data(self) -> None:
        if not self.before:
            raise BrowserError("The old version left no data to compare with")


class UpdateCase(PromptCase):
    """Starts without the app, counts the questions of macOS about the Keychain, and closes each one."""

    def __init__(self, browser: Browser, evidence: Evidence, name: str):
        super().__init__(browser, evidence, name)
        self.questions: list[str] = []
        self.started = 0.0  # When the app was last started.

    def begin(self) -> None:
        """An app that a stopped case left behind would take the place of the one that this case starts."""
        stop(self.browser)
        if not wait_until(lambda: not processes(self.browser), 30, 0.5):
            raise BrowserError("The app of the case before still runs")

    def look(self, name: str, pid: int | None = None) -> Path:
        """As in every case, but without the elements of the app."""
        path = self.shoot(name)
        self.save(f"{path.stem}-windows.json", self.desktop.windows())
        return path

    def judge_typing(self, url: str, arrived: bool) -> None:
        """What the old version loses before the update is only written down, like its other lost addresses."""
        if self.browser.lost_addresses is None:
            super().judge_typing(url, arrived)
        elif not arrived:
            self.browser.lost_addresses.append({"typed": url, "in the field": ""})

    def patient(self, seconds: float) -> float:
        return seconds + self.browser.patience

    def count_questions(self) -> None:
        if asked := keychain_prompts(self):
            self.look("keychain-question")
            self.questions += asked
            dismiss_security_agent(self)


# Starting and looking

def processes(browser: Browser) -> list[str]:
    """The app itself, also while it ends and macOS no longer lists it. Its helpers do not count."""
    program = (browser.app / "Contents/MacOS" / browser.info["CFBundleExecutable"]).resolve()
    listing = subprocess.run(["ps", "-axww", "-o", "pid=,comm="], capture_output=True, text=True, check=True).stdout
    return [line.strip() for line in listing.splitlines()
            if Path(line.strip().partition(" ")[2].strip()).resolve() == program]


def open_app(browser: Browser) -> float:
    """Starts the app as Finder does, and returns when. macOS would only bring forward one that still runs."""
    if left := processes(browser):
        raise BrowserError(f"The app was to start, but it still runs: {left}")
    began = time.monotonic()
    browser.window_id = None
    browser.start_app()
    browser.pid = wait_until(browser.running, 30, 0.05) or 0
    browser.desktop.patience = {browser.pid: browser.patience}
    return began


def start(case: UpdateCase, update: Update, build: str) -> None:
    """Starts the app. A question about the Keychain can be there before the first window."""
    browser, shown = case.browser, None
    case.started = began = open_app(browser)
    while time.monotonic() < began + (START_LIMIT if shown is None else shown + QUIET):
        case.count_questions()
        if shown is None and browser.pid and browser.window():
            shown = time.monotonic() - began
        time.sleep(0.3)
    update.starts.append({"case": case.name, "build": build, "seconds until the window": shown and round(shown, 1)})
    case.save("starts.json", update.starts)
    if shown is None:
        raise BrowserError(f"{build} showed no window")
    case.look("started")


def switch_space(case: UpdateCase, key: str = "]") -> None:
    """Goes to the next Space, or back with the other key, and waits until the app has nothing left to do."""
    case.desktop.key(key, "ctrl+alt")
    speed.wait_for_calm(case)


def missing_spaces(case: UpdateCase, workspace: dict, most: int | None = None) -> list[object]:
    """Goes through the first Spaces with the keyboard, or through all. Each has to bring its own page on screen.

    Ends where it started.
    """
    wrong: list[object] = []
    expected = saved_data.selected_pages(workspace)
    names = list(expected)[:most]
    for number, name in enumerate(names):
        if number:
            case.desktop.key("]", "ctrl+alt")
        missing = [page for page in expected[name] if not comes_on_screen(case, page, case.patient(15))]
        if missing or not expected[name]:
            wrong.append({"Space": name, "expected": expected[name], "not on screen": missing})
        if len(expected[name]) > 1:
            case.look("split")
    back = ["]"] if len(names) == len(expected) else ["["] * (len(names) - 1)  # The first one follows the last one.
    for key in back:
        switch_space(case, key)
    case.count_questions()
    return wrong


def windows_shown(case: UpdateCase) -> dict:
    """How many windows there are. The page of the second one says that it was opened, and how wide."""
    second = case.site.wait(SECOND_WINDOW[-1], "load", since=case.started, timeout=case.patient(30))
    return {"windows": len(case.browser.large_windows()), "Mini windows": len(mini_windows(case)),
            "width of the second one": second and second["state"]["outerWidth"]}


def load(case: UpdateCase, path: str, page: str) -> float:
    """Opens the page in a new tab. Returns since when it can have reported.

    0.3.4 can lose the first letters while it has work left, and Return then opens a search for the rest. Where the
    scenario allows it, the address is typed once more when the app is at rest and that tab is closed.
    """
    lost = case.browser.lost_addresses
    for is_last in (lost is None, True):
        before = set() if is_last else saved_data.tab_ids(saved_workspace(case))
        speed.type_address(case, path)
        started = time.monotonic()
        case.desktop.key("return")
        if case.site.wait(page, "load", since=started, timeout=case.patient(20)):
            return started
        case.look(f"not-loaded-{page}")
        case.desktop.key("escape")
        if is_last:
            break
        speed.wait_for_calm(case)
        lost.append({"typed": path, "not loaded": page, "opened and closed": close_new_tab(case, before)})
    raise BrowserError(f"{page} did not load")


def saved_workspace(case: UpdateCase) -> dict:
    return saved_data.read_json(case.browser.data_directories()[0] / "workspace.json")


def close_new_tab(case: UpdateCase, before: set[str]) -> str | None:
    """Closes the tab on screen if it is none of those from before, and returns its address.

    Without a new one Command-W would close a tab of the large session.
    """
    tab = saved_data.tab_on_screen(saved_workspace(case))
    if not tab or tab["id"] in before:
        return None
    case.browser.close_tab()
    speed.wait_for_calm(case)
    return tab["url"]


def extension_works(case: UpdateCase) -> bool:
    """Whether a white page of the first profile turns dark."""
    page = "white-later"
    started = load(case, f"/darkened.html?name={page}", page)
    dark = wait_until(lambda: any(is_dark(item["data"]) for item in case.site.events(page, "colour", since=started)),
                      case.patient(15), 0.5)
    case.look(page)
    case.browser.close_tab()
    return bool(dark)


def who_is_signed_in(case: UpdateCase) -> list[str | None]:
    """What the server says in the first two Spaces, which belong to two profiles."""
    users = [signed_in_as(case, "switch")]
    switch_space(case)
    users.append(signed_in_as(case, "regular"))
    switch_space(case, "[")
    case.count_questions()
    return users


def signed_in_as(case: UpdateCase, page: str) -> str | None:
    started = load(case, f"/account.html?name={page}", page)
    state = account(case.browser, page, started, case.patient(10))
    case.look(f"account-{page}")
    case.browser.close_tab()
    return state and state["user"]


def take_pictures(case: UpdateCase) -> None:
    """Settings, the history and the bookmarks, for a person to look at. The files say what is in them."""
    press_key(case.browser, "comma", "cmd")
    if wait_until(lambda: settings_window(case), 10):
        case.look("settings")
        case.desktop.key("w", "cmd")
        if not wait_until(lambda: not settings_window(case), 10):
            raise BrowserError("Command-W did not close Settings")
    for name, key, modifiers in (("history", "y", "cmd"), ("bookmarks", "b", "cmd+alt")):
        press_key(case.browser, key, modifiers)
        speed.wait_for_calm(case)
        case.look(name)
        # The history page of engine 73 stays open. It is no tab, and the next tab that opens takes its place.
        case.desktop.key("escape")
        speed.wait_for_calm(case)


def settings_window(case: UpdateCase) -> bool:
    return any(item["title"] == "Settings" for item in case.browser.ordinary_windows())


# The old version makes the data

def first_spaces(update: Update) -> tuple[list[str], list[str]]:
    """The names of the first two Spaces that the old version made, and their profiles."""
    def read() -> tuple[list[str], list[str]]:
        spaces = saved_data.read_json(update.data / "workspace.json")["catalog"]["spaces"][:2]
        return [space["name"] for space in spaces], [space["profileID"] for space in spaces]

    names, profiles = read()
    if len(set(profiles)) < 2:
        # 0.3.7 starts with one Space; creating a second Space with the default "New profile" adds a second profile.
        browser = update.browser
        press(browser, "Add Folder or Space")
        press(browser, "New Space", "AXMenuItem")
        press(browser, "Space name", "AXTextField")
        browser.desktop.key("a", "cmd")
        browser.desktop.type("Work")
        time.sleep(0.5)
        press(browser, "Create", "AXButton")
        wait_until(lambda: len(set(read()[1])) == 2, 10, 0.5)
        names, profiles = read()
        press(browser, f"Switch to {names[0]}")
        wait_until(lambda: text_of(browser.element(HEADER) or {}).startswith(names[0]), 8, 0.3)
    if len(set(profiles)) != 2:
        raise BrowserError("The old version did not start with two Spaces of two profiles")
    return names, profiles


def write_large_session(update: Update, profiles: list[str]) -> None:
    """Puts the large session in the place of the small one. These profiles keep what they have in the engine."""
    folder, origin = update.data, update.browser.site.origin
    for name in ("workspace.json", "preferences.json"):
        for file in folder.glob(f"{name}*"):
            file.unlink()
    session = saved_data.large_session(origin, profiles)
    second = [saved_data.new_tab(origin, name) for name in SECOND_WINDOW]
    downloads = Path.home() / "Downloads/Office"
    downloads.mkdir(parents=True, exist_ok=True)
    preferences = saved_data.changed_preferences(session, downloads, STORE.rpartition("/")[2])
    (folder / "workspace.json").write_text(json.dumps(saved_data.large_workspace(session, second)), encoding="utf-8")
    (folder / "preferences.json").write_text(json.dumps(preferences), encoding="utf-8")
    kinds: dict[type, Callable[[object], list[str]]] = {
        bool: lambda value: ["-bool", "YES" if value else "NO"], int: lambda value: ["-int", str(value)],
        str: lambda value: ["-string", str(value)]}
    for name, value in SETTINGS.items():
        subprocess.run(["defaults", "write", update.identifier, name, *kinds[type(value)](value)], check=True)


def bookmark_page(case: UpdateCase) -> None:
    press_key(case.browser, "d", "cmd")
    press(case.browser, "Save", "AXButton")
    case.look("bookmarked")


def add_extension(case: UpdateCase) -> bool:
    before = open_white_page(case, "white-before")
    case.check("control: a white page is white without the extension", before and not is_dark(before), before)
    try:
        open_store(case)
        press_add(case)
    except StoreUnavailable as error:
        case.look("store-unavailable")
        case.not_tested("an extension is there before the update", str(error))
        return False
    accept_consent(case)
    time.sleep(8)
    state = open_white_page(case, "white-after")
    return case.check("the extension from the store changes the page", is_dark(state), state)


def open_mini_window(case: UpdateCase) -> None:
    started = open_link(case, MINI)
    loaded = case.site.wait(MINI, "load", since=started, timeout=case.patient(20))
    case.look("mini-window")
    case.check("a link of another app opens in a Mini window", loaded and mini_windows(case))


def finish(case: UpdateCase) -> None:
    """Quits after the app had time to save."""
    time.sleep(SAVE_SECONDS)
    quit_app(case)


def make_data(case: UpdateCase, update: Update) -> None:
    """By hand while the old version has two empty Spaces. The large session then takes their place."""
    browser = case.browser
    update.install(OLD)
    browser.reset_profile()
    browser.launch()
    browser.skip_first_run()
    names, profiles = first_spaces(update)
    open_account(browser, "one")
    case.check("the first profile signs in", is_user(sign_in(browser, "one", "alice"), "alice"))
    open_page(case, f"/titled.html?name={KEPT}", KEPT)
    bookmark_page(case)
    case.open(f"{case.site.origin}/permissions.html?name=asks", "asks")
    case.check("the page gets the microphone", grant_in_old_version(case, "asks", "microphone"))
    browser.close_tab()
    update.extension = add_extension(case)
    case.desktop.key("]", "ctrl+alt")
    if not wait_until(lambda: text_of(browser.element(HEADER) or {}).startswith(names[1]), 8, 0.3):
        raise BrowserError(f"{names[1]} did not come")
    open_account(browser, "two")
    case.check("the second profile signs in", is_user(sign_in(browser, "two", "bob"), "bob"))
    finish(case)
    write_large_session(update, profiles)
    update.made = True


def noting_lost_addresses(action: Callable[[UpdateCase, Update], None]) -> Callable[[UpdateCase, Update], None]:
    """Goes on although the old version can lose letters of an address. That is not the question here."""
    def noted(case: UpdateCase, update: Update) -> None:
        lost = case.browser.lost_addresses = []
        try:
            action(case, update)
        finally:
            case.browser.lost_addresses = None
            case.check("control: addresses that the old version did not take whole are written down", True, lost)
    return noted


def show_data(case: UpdateCase, update: Update) -> None:
    """What the old version shows of the large session and keeps on its own. A Mini window is open when it quits."""
    if not (update.data / "workspace.json").is_file():
        raise BrowserError("There is no large session")
    update.install(OLD)
    start(case, update, OLD)
    windows = windows_shown(case)
    case.check("control: the old version opens its second window",
               windows["windows"] == 2 and windows["width of the second one"], windows)
    differ = missing_spaces(case, saved_data.read_json(update.data / "workspace.json"), SPACES_OF_OLD)
    case.check("control: the old version shows its first Spaces with their selected tab, and the split",
               not differ, differ)
    take_pictures(case)
    if update.extension:
        case.check(f"control: {EXTENSION} changes the page", extension_works(case))
    users = who_is_signed_in(case)
    case.check("control: the old version keeps both sign-ins", users == ["alice", "bob"], users)
    update.shown = {"windows": windows, "signed in": users}
    case.save("shown.json", update.shown)
    open_mini_window(case)
    finish(case)
    update.workspace = saved_data.read_json(update.data / "workspace.json")
    before, found = update.read(), saved_data.counts(update.workspace)
    case.save("saved.json", before)
    enough = all(found[kind] >= least for kind, least in saved_data.LEAST.items())
    if not case.check("control: the old version has saved the large session", enough,
                      {"saved": found, "at least": saved_data.LEAST}):
        return
    if strange := saved_data.strange_pages(update.workspace, case.site.origin):
        case.not_tested(FIT_TO_COMPARE, f"the new build would be blamed for {strange}")
        return
    case.check(FIT_TO_COMPARE, True)
    case.check("control: the old version has kept every changed setting",
               before["settings"] == SETTINGS, before["settings"])
    check_kinds(case, before)
    update.keep_copy()
    update.before, update.questions = before, len(case.questions)
    update.resets = saved_data.engine_resets(update.data / "Chromium")


def check_kinds(case: UpdateCase, before: dict[str, Items]) -> None:
    """A kind that is not in the files could not be missed after the update."""
    engine = before[saved_data.ENGINE_KIND]
    kinds = ("history", "cookie", "bookmark", "permission media_stream_mic")
    absent = [kind for kind in kinds if not any(f", {kind} " in name for name in engine)]
    case.check("control: history, sign-ins, a bookmark and a permission are in the files", not absent, absent)


# Speed

def measure(build: str) -> Callable[[UpdateCase, Update], None]:
    def action(case: UpdateCase, update: Update) -> None:
        update.require_data()
        update.put_copy_back()
        update.install(build)
        start(case, update, build)
        far = speed.far_space(case.browser.window(), saved_data.selected_pages(update.workspace))
        found = update.speed[build] = speed.one_round(case, far, "speed")
        case.save("speed.json", update.speed)
        stop(case.browser)
        report_speed(case, found)
    return action


def report_speed(case: UpdateCase, found: dict[str, dict]) -> None:
    pages = [found[part]["seconds"] for part in ("page", "page in the far Space")]
    case.check("measured: seconds from Return to the loaded page", None not in pages, pages)
    # Only the page of the far Space says that the list in the pictures is the right one.
    seconds = found["list"]["seconds"] if found["list"]["seconds until its page"] is not None else None
    case.check("measured: seconds from the key for a far Space to its list", seconds is not None, seconds)


# The new build

def plant_old_ai_control(update: Update) -> list[Path]:
    """The files that AI control of earlier test builds left, with it switched on. Returns where it could listen."""
    ended = subprocess.Popen(["true"])
    ended.wait()
    cache = subprocess.run(["getconf", "DARWIN_USER_CACHE_DIR"], capture_output=True, text=True, check=True).stdout
    sockets = [Path(cache.strip()) / "shaar" / name for name in ("ctl.sock", "control.sock")]
    folder = update.data / "ai-control"
    for place in (folder, sockets[0].parent):
        place.mkdir(mode=0o700, parents=True, exist_ok=True)
    profile = update.workspace["catalog"]["profiles"][0]["id"]
    entry = {"version": 1, "number": 7, "profiles": [{"id": profile, "turnedOn": 3}], "approvals": [], "stops": [],
             "knowsStopsOfFile": True}
    endpoint = {"schemaVersion": 1, "socketPath": str(sockets[0]), "pid": ended.pid,
                "startedAt": "2026-12-01T09:00:00Z", "channel": "preview"}
    texts = {"control.json": json.dumps(entry), "control.unsaved": "", "control.lock": "", "ipc.lock": "",
             "activity.jsonl": "{\"kind\": \"connected\"}\n", "activity.1.jsonl": "not a line of JSON\n",
             "endpoint.json": json.dumps(endpoint)}
    for name, text in texts.items():
        (folder / name).write_text(text, encoding="utf-8")
        (folder / name).chmod(0o600)
    sockets[0].unlink(missing_ok=True)
    with socket.socket(socket.AF_UNIX) as left_behind:
        left_behind.bind(str(sockets[0]))
    return sockets


def answers(path: Path) -> bool:
    with socket.socket(socket.AF_UNIX) as caller:
        caller.settimeout(3)
        with contextlib.suppress(OSError):
            caller.connect(str(path))
            return True
    return False


def check_nothing_lost(case: UpdateCase, update: Update, after: dict[str, Items], *kinds: str) -> None:
    """Compares what is saved now with what the old version had saved, in all kinds or only in these."""
    before = {kind: items for kind, items in update.before.items() if not kinds or kind in kinds}
    for kind, missing in saved_data.all_lost(before, after).items():
        if case.questions and update.crossed:
            missing = {name: value for name, value in missing.items() if ", cookie " not in name}
        case.save(f"missing {kind}.json", missing)
        case.check(f"nothing is missing: {kind}", not missing, saved_data.shortened(missing))
    resets = saved_data.engine_resets(update.data / "Chromium")
    new = {profile: added for profile, names in resets.items()
           if (added := [name for name in names if name not in update.resets.get(profile, [])])}
    case.check("the engine has put back no setting", not new, new)


def check_questions(case: UpdateCase, update: Update) -> None:
    if update.crossed:
        case.not_tested(NO_MORE_QUESTIONS, f"{CROSS_SIG_REASON} (questions: {len(case.questions)})")
    else:
        case.check(NO_MORE_QUESTIONS, len(case.questions) <= update.questions,
                   {"the old version": update.questions, "now": case.questions})


def check_signed_in(case: UpdateCase, update: Update, users: list[str | None]) -> None:
    if case.questions and update.crossed and users != update.shown["signed in"]:
        case.not_tested(SIGNED_IN, CROSS_SIG_REASON)
    else:
        case.check(SIGNED_IN, users == update.shown["signed in"], users)


def first_start(case: UpdateCase, update: Update) -> None:
    """Only starts and quits, so that every difference in the files comes from the update."""
    update.require_data()
    update.put_copy_back()
    update.install(NEW)
    sockets = plant_old_ai_control(update)
    start(case, update, NEW)
    first = next(iter(saved_data.selected_pages(update.workspace).values()))
    opened = all(comes_on_screen(case, page, case.patient(15)) for page in first)
    case.check("the session opens by itself", opened, first)
    shown = windows_shown(case)
    case.check("the same windows are open", shown == update.shown["windows"],
               {"the old version": update.shown["windows"], "now": shown})
    listening = [path.name for path in sockets if answers(path)]
    switch = update.settings().get(AI_CONTROL_SWITCH, False)
    case.check("old files of AI control switch nothing on", not listening and not switch,
               {"listening": listening, "switch": switch})
    check_questions(case, update)
    finish(case)
    check_nothing_lost(case, update, update.read())


def in_use(case: UpdateCase, update: Update) -> None:
    update.require_data()
    update.install(NEW)
    start(case, update, NEW)
    differ = missing_spaces(case, update.workspace)
    case.check("every Space shows its selected tab, and the split", not differ, differ)
    closed = saved_data.last_closed(update.workspace)
    press_key(case.browser, "t", "cmd+shift")
    case.check("Shift-Command-T opens the tab that was closed last",
               closed and comes_on_screen(case, closed, case.patient(15)), closed)
    case.look("reopened")
    case.browser.close_tab()
    take_pictures(case)
    if update.extension:
        case.check(f"{EXTENSION} still changes the page", extension_works(case))
    else:
        case.not_tested(f"{EXTENSION} still changes the page", "it could not be installed in the old version")
    check_signed_in(case, update, who_is_signed_in(case))
    check_questions(case, update)
    finish(case)
    update.used = update.read()
    check_nothing_lost(case, update, update.used, *IN_USE)


def way_back(case: UpdateCase, update: Update) -> None:
    """The old version opens what the new build has saved. A loss is written down and fails nothing."""
    if not update.used:
        raise BrowserError("The new build left no data to go back with")
    update.install(OLD)
    found: dict[str, object] = {}
    try:
        start(case, update, OLD)
        found["windows"] = windows_shown(case)
        found["signed in"] = who_is_signed_in(case)
        finish(case)
    except (BrowserError, DesktopError) as error:
        case.look("way-back-stopped")
        found["stopped"] = str(error)
        stop(case.browser)
    found["questions about the Keychain"] = case.questions
    missing = saved_data.all_lost(update.used, update.read())
    case.save("way-back.json", {**found, "lost": missing})
    summary = {kind: saved_data.shortened(items) for kind, items in missing.items() if items}
    case.check("control: what the old version loses on the way back is written down", True, {**found, "lost": summary})


def killed_early(seconds: int) -> Callable[[UpdateCase, Update], None]:
    def action(case: UpdateCase, update: Update) -> None:
        update.require_data()
        update.put_copy_back()
        update.install(NEW)
        browser = case.browser
        began = open_app(browser)
        time.sleep(max(0, began + seconds - time.monotonic()))
        case.save("killed-after.json", round(time.monotonic() - began, 2))
        kill(browser)
        start(case, update, NEW)
        shown = windows_shown(case)
        case.check("the next start opens the same windows", shown == update.shown["windows"],
                   {"the old version": update.shown["windows"], "now": shown})
        finish(case)
        check_nothing_lost(case, update, update.read())
        start(case, update, NEW)
        check_signed_in(case, update, who_is_signed_in(case))
        finish(case)
    return action


# The Keychain

@contextlib.contextmanager
def shared_keychain(folder: Path, *apps: Path) -> Iterator[None]:
    """For a build without a release signature the test makes a keychain of its own, open to these builds."""
    keychain = folder / "update.keychain-db"
    readers = ",".join(["apple-tool:", *map(app_signature, apps)])
    secret = secrets.token_hex(16)
    default = named_keychains(security("default-keychain", "-d", "user"))
    with own_keychain(keychain):
        security("set-keychain-settings", keychain)  # Without this it closes after some minutes.
        for name in KEYCHAIN_SERVICES:
            security("add-generic-password", "-a", name.partition(" ")[0], "-s", name, "-w", secret, "-A", keychain)
            security("set-generic-password-partition-list", "-S", readers, "-s", name, "-k", PASSWORD, keychain)
        security("default-keychain", "-d", "user", "-s", keychain)
        try:
            yield
        finally:
            security("default-keychain", "-d", "user", "-s", *default)


CASES: dict[str, Callable[[UpdateCase, Update], None]] = {
    f"{CASE}, the old version makes it": noting_lost_addresses(make_data),
    f"{CASE}, the old version shows it": noting_lost_addresses(show_data),
    f"{CASE}, speed of the old version": measure(OLD),
    f"{CASE}, first start": first_start,
    f"{CASE}, in use": in_use,
    f"{CASE}, the way back": way_back,
    f"{CASE}, speed of the new build": measure(NEW),
    **{f"{CASE}, killed {seconds} seconds after its first start": killed_early(seconds) for seconds in KILL_AFTER},
}


def cases_for(control: bool) -> dict[str, Callable[[UpdateCase, Update], None]]:
    """The old version can stand still so often that all kills would not fit into a job. One is enough."""
    left_out = [f"{CASE}, killed {seconds} seconds after its first start" for seconds in KILL_AFTER[1:] if control]
    return {name: action for name, action in CASES.items() if name not in left_out}


def run_in_order(browser: Browser, evidence: Evidence, update: Update) -> None:
    """The old version makes the data, then shows it. Without that the other cases have nothing to say."""
    cases = [(name, partial(action, update=update)) for name, action in cases_for(update.control).items()]
    for group, is_ready in ((cases[:1], None), (cases[1:2], lambda: update.made), (cases[2:], lambda: update.before)):
        if is_ready and not is_ready():
            UpdateCase(browser, evidence, CASE).not_tested("the cases after it",
                                                           "the old version left no data to compare with")
            return
        run_cases(browser, evidence, dict(group), UpdateCase)


def same_program(info: dict, *apps: Path) -> bool:
    """The build under test can have the number of the old version as well, so only the program itself tells."""
    return filecmp.cmp(*(app / "Contents/MacOS" / info["CFBundleExecutable"] for app in apps), shallow=False)


def run(browser: Browser, evidence: Evidence) -> None:
    browser.site.RequestHandlerClass = AccountHandler
    app = browser.app
    try:
        with tempfile.TemporaryDirectory() as directory, replaced_app(browser):
            folder = Path(directory)
            install_old_version(browser, folder)
            parked = app.with_name(PARKED[NEW])
            signings = [toolchain.inspect_bundle(place).get("signing", "") for place in (app, parked)]
            update = Update(browser, folder, is_cross_signature_adhoc(*signings),
                            same_program(browser.info, app, parked))
            forget_keychain_item()
            with shared_keychain(folder, app, parked) if update.crossed else contextlib.nullcontext():
                run_in_order(browser, evidence, update)
                stop(browser)
    finally:
        browser.patience, browser.desktop.patience = 0, {}
        browser.site.RequestHandlerClass = Handler
        remove(app.with_name(PARKED[OLD]))
