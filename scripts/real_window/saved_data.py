# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the app keeps on disk: makes a large session, reads everything back, and tells what is missing.

Nothing here needs a window. The app must not run while its databases are read.
"""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
import json
import os
from pathlib import Path
import shutil
import sqlite3
import stat
import tempfile
from urllib.parse import parse_qs, urlsplit
import uuid


PROFILES = ("Home", "Office", "Studio", "School", "Club", "Travel")
SPACES, TABS_PER_SPACE = 20, 50
PINNED, IN_PINNED_FOLDER = 4, 2  # The first tabs of a Space. The last of them lie in a folder.
SPLIT_SPACE, SPLIT = 3, slice(4, 6)  # The third Space starts with its first two loose tabs side by side.
IN_FOLDER, IN_INNER_FOLDER = slice(10, 18), slice(18, 20)
FAVORITES_PER_PROFILE, CLOSED_PER_SPACE = 3, 2
# What 0.3.4 has to save at least, over both windows.
LEAST = {"profiles": len(PROFILES), "Spaces": SPACES, "windows": 2, "tabs": SPACES * TABS_PER_SPACE,
         "pinned tabs": SPACES * PINNED, "folders": SPACES * 3, "splits": 1,
         "Favorites": len(PROFILES) * FAVORITES_PER_PROFILE, "closed tabs": SPACES * CLOSED_PER_SPACE}
SYMBOLS, TINTS = ("house", "briefcase", "book", "leaf"), ("lavender", "ocean", "rose", "forest")

# Permissions that a person gives. The engine keeps much more beside them that changes on its own.
PERMISSIONS = ("media_stream_mic", "media_stream_camera", "notifications", "geolocation", "popups", "sound", "images",
               "javascript", "automatic_downloads", "clipboard")
ENGINE_SETTINGS = ("https_only_mode_enabled", "credentials_enable_service", "enable_do_not_track",
                   "autofill.profile_enabled", "autofill.credit_card_enabled", "download.default_directory",
                   "download.prompt_for_download", "profile.default_content_setting_values",
                   "default_search_provider_data.template_url_data.keyword")

Items = dict[str, object]
ENGINE_KIND = "history, sign-ins, bookmarks, permissions and extensions"


# A large session, in the format of 0.3.4

def new_id() -> str:
    return str(uuid.uuid4()).upper()


def space_name(number: int) -> str:
    return f"Space {number:02}"


def tab_name(space: int, tab: int) -> str:
    return f"s{space:02}-t{tab:02}"


def new_tab(origin: str, name: str, **other: object) -> dict:
    return {"id": new_id(), "url": f"{origin}/titled.html?name={name}", "title": f"Page {name}", "isPinned": False,
            **other}


def new_folder(name: str, pinned: bool, **other: object) -> dict:
    return {"id": new_id(), "name": name, "isPinned": pinned, "isCollapsed": False, **other}


def new_space(origin: str, number: int, profile: dict) -> dict:
    tabs = [new_tab(origin, tab_name(number, tab)) for tab in range(1, TABS_PER_SPACE + 1)]
    pinned, open_folder = new_folder("Always", True), new_folder("Plans", False)
    inner = new_folder("Later", False, parentID=open_folder["id"], isCollapsed=True)
    for tab in tabs[:PINNED]:
        tab["isPinned"] = True
    for folder, members in ((pinned, tabs[PINNED - IN_PINNED_FOLDER:PINNED]), (open_folder, tabs[IN_FOLDER]),
                            (inner, tabs[IN_INNER_FOLDER])):
        for tab in members:
            tab["folderID"] = folder["id"]
    return {"id": new_id(), "profileID": profile["id"], "name": space_name(number),
            "symbol": SYMBOLS[number % len(SYMBOLS)], "tint": TINTS[number % len(TINTS)], "tabs": tabs,
            "selectedTabID": tabs[PINNED + number % 2]["id"], "folders": [pinned, open_folder, inner], "splits": []}


def large_session(origin: str, made: list[str]) -> dict:
    """What the large window holds. The first profiles are those that the engine has already made."""
    ids = [*made, *(new_id() for _ in PROFILES[len(made):])]
    profiles = [{"id": ids[number], "name": name, "tint": TINTS[number % len(TINTS)]}
                for number, name in enumerate(PROFILES)]
    spaces = [new_space(origin, number, profiles[(number - 1) % len(profiles)]) for number in range(1, SPACES + 1)]
    divided = spaces[SPLIT_SPACE - 1]
    divided["splits"] = [{"id": new_id(), "tabIDs": [tab["id"] for tab in divided["tabs"][SPLIT]], "ratio": 0.4}]
    favorites = [{"id": new_id(), "profileID": profile["id"], "title": f"Favorite {profile['name']} {number}",
                  "originalURL": f"{origin}/titled.html?name=favorite-{profile['name'].lower()}-{number}"}
                 for profile in profiles for number in range(1, FAVORITES_PER_PROFILE + 1)]
    pages = [{"favoriteID": item["id"], "tab": {"id": new_id(), "url": item["originalURL"], "title": item["title"],
                                                "isPinned": False}} for item in favorites]
    closed = [{"tab": new_tab(origin, f"closed-{number:02}-{index}"), "spaceID": space["id"],
               "profileID": space["profileID"], "index": index}
              for number, space in enumerate(spaces, 1) for index in range(CLOSED_PER_SPACE)]
    return {"version": 4, "profiles": profiles, "spaces": spaces, "selectedSpaceID": spaces[0]["id"],
            "closedTabs": closed, "favorites": favorites, "favoritePages": pages}


def large_workspace(session: dict, second_tabs: list[dict]) -> dict:
    """A workspace.json with this session in a large window, and a smaller window beside its sidebar.

    Pinned tabs belong to all windows. Each window has a page of its own for every one of them.
    """
    second, pins = second_session(session, second_tabs)
    pinned = [tab["id"] for space in session["spaces"] for tab in space["tabs"] if tab["isPinned"]]
    windows = [{"id": new_id(), "session": session, "pins": [{"tabID": tab, "pinID": tab} for tab in pinned]},
               {"id": new_id(), "session": second, "pins": pins,
                "geometry": {"x": 220, "y": 40, "width": 780, "height": 620}}]
    catalog = {"profiles": session["profiles"], "favorites": session["favorites"],
               "spaces": [shared_space(space) for space in session["spaces"]]}
    return {"version": 2, "catalog": catalog, "windows": windows, "focusedWindowID": windows[0]["id"]}


def shared_space(space: dict) -> dict:
    """A Space without what belongs to one window only."""
    shared = {name: value for name, value in space.items() if name != "selectedTabID"}
    return {**shared, "tabs": [tab for tab in space["tabs"] if tab["isPinned"]], "splits": [],
            "folders": [{**folder, "isCollapsed": False} for folder in space["folders"]]}


def second_session(session: dict, tabs: list[dict]) -> tuple[dict, list[dict]]:
    """The other window, with these tabs in the first Space, and which of its pinned tabs is which."""
    spaces = [shared_space(space) for space in session["spaces"]]
    pins = []
    for space in spaces:
        copies = [{**tab, "id": new_id()} for tab in space["tabs"]]
        pins += [{"tabID": copy["id"], "pinID": tab["id"]} for copy, tab in zip(copies, space["tabs"])]
        space["tabs"] = copies
    spaces[0]["tabs"] += tabs
    spaces[0]["selectedTabID"] = tabs[-1]["id"]
    pages = [{**page, "tab": {**page["tab"], "id": new_id()}} for page in session["favoritePages"]]
    return {**session, "spaces": spaces, "closedTabs": [], "favoritePages": pages}, pins


def changed_preferences(session: dict, downloads: Path, extension: str) -> dict:
    """A preferences.json in which nothing is as in a new installation."""
    ids = [profile["id"] for profile in session["profiles"]]
    return {"version": 2, "sidebarInitiallyVisible": True,  # Hidden, no step below could reach it.
            "profileSearchEngines": [ids[0], "duckDuckGo", ids[1], "kagi", ids[2], "ecosia"],
            "profileDownloadDirectories": [ids[1], str(downloads)],
            "pinnedExtensions": [ids[0], [extension]],
            "extensionDeveloperMode": [ids[4], True],
            "autoPictureInPictureOffSites": [ids[0], ["example.com"], ids[3], ["example.org"]],
            "profileHttpsOnlyMode": [ids[2], False, ids[5], False],  # Two that the engine has not made yet.
            "miniLinkRoutes": {"example.com": session["spaces"][3]["id"]}}


# Reading

def workspace_items(workspace: dict) -> Items:
    """Everything that belongs to the person, each under a name of its own. The order of tabs is an item too."""
    items: Items = {f"profile {item['id']}": item for item in workspace["catalog"]["profiles"]}
    items["order of Spaces"] = [space["id"] for space in workspace["catalog"]["spaces"]]
    items["windows"] = sorted(window["id"] for window in workspace["windows"])
    items |= {f"window {window['id']}, pins": sorted(window["pins"], key=lambda pin: pin["pinID"])
              for window in workspace["windows"]}
    places = [("shared", workspace["catalog"]),
              *((f"window {window['id']}", window["session"]) for window in workspace["windows"])]
    for place, session in places:
        items |= {f"{place}, {name}": value for name, value in session_items(session)}
    return items


def session_items(session: dict) -> Iterator[tuple[str, object]]:
    if "selectedSpaceID" in session:
        yield "selected Space", session["selectedSpaceID"]
    for favorite in session["favorites"]:
        yield f"Favorite {favorite['id']}", favorite
    for page in session.get("favoritePages", []):
        yield f"page of Favorite {page['favoriteID']}", page
    for closed in session.get("closedTabs", []):
        yield f"closed tab {closed['tab']['id']}", closed
    for space in session["spaces"]:
        yield f"Space {space['id']}", {key: value for key, value in space.items() if not isinstance(value, list)}
        yield f"order of tabs in {space['id']}", [tab["id"] for tab in space["tabs"]]
        for kind in ("tabs", "folders", "splits"):
            for item in space.get(kind, []):
                yield f"{kind.removesuffix('s')} {item['id']}", {**item, "in Space": space["id"]}


def counts(workspace: dict) -> dict[str, int]:
    """How much of each kind there is, over all windows."""
    sessions = [window["session"] for window in workspace["windows"]]
    spaces = [space for session in sessions for space in session["spaces"]]
    tabs = [tab for space in spaces for tab in space["tabs"]]
    return {"profiles": len(workspace["catalog"]["profiles"]), "Spaces": len(workspace["catalog"]["spaces"]),
            "windows": len(sessions), "tabs": len(tabs), "pinned tabs": sum(tab["isPinned"] for tab in tabs),
            "folders": sum(len(space["folders"]) for space in spaces),
            "splits": sum(len(space.get("splits", [])) for space in spaces),
            "Favorites": len(workspace["catalog"]["favorites"]),
            "closed tabs": sum(len(session["closedTabs"]) for session in sessions)}


def by_profile(value: object) -> object:
    """A table with profiles as keys is saved as a list in which key and value take turns, in any order."""
    if isinstance(value, list) and value and len(value) % 2 == 0 and all(map(is_id, value[::2])):
        return dict(zip(value[::2], value[1::2]))
    return value


def is_id(value: object) -> bool:
    try:
        return isinstance(value, str) and bool(uuid.UUID(value))
    except ValueError:
        return False


def preference_items(preferences: dict) -> Items:
    return {name: by_profile(value) for name, value in preferences.items() if name != "version"}


def rows(database: Path, query: str) -> list[str]:
    """Reads a copy, because opening a database can change it."""
    if not database.is_file():
        return []
    with tempfile.TemporaryDirectory() as folder:
        for file in database.parent.glob(f"{database.name}*"):
            if file.name.removeprefix(database.name) in ("", "-journal", "-wal", "-shm"):
                shutil.copy(file, folder)
        connection = sqlite3.connect(Path(folder) / database.name)
        try:
            return sorted(" ".join(map(str, row)) for row in connection.execute(query))
        finally:
            connection.close()


def bookmarks(node: object) -> Iterator[str]:
    if isinstance(node, dict):
        if node.get("type") == "url":
            yield f"{node['name']} {node['url']}"
        for child in node.values():
            yield from bookmarks(child)
    elif isinstance(node, list):
        for child in node:
            yield from bookmarks(child)


def read_json(file: Path) -> dict:
    return json.loads(file.read_text(encoding="utf-8")) if file.is_file() else {}


def files_with(word: str, folder: Path, since: float) -> list[Path]:
    """The files in this folder that changed after this time of day and have the word in their name or contents."""
    forms = [word.encode("utf-8"), word.encode("utf-16-le")]

    def has_word(path: Path) -> bool:
        with contextlib.suppress(OSError):  # Gone meanwhile, or macOS lets nobody read it.
            status = path.lstat()
            if stat.S_ISREG(status.st_mode) and max(status.st_mtime, status.st_ctime) >= since:
                return word in path.name or any(form in path.read_bytes() for form in forms)
        return False

    return sorted(path for place, _, names in os.walk(folder) for name in names if has_word(path := Path(place, name)))


def value_at(tree: dict, path: str) -> object:
    for name in path.split("."):
        tree = tree.get(name) if isinstance(tree, dict) else None
    return tree


def permissions(preferences: dict) -> Items:
    exceptions = value_at(preferences, "profile.content_settings.exceptions") or {}
    return {f"{kind} {site}": entry.get("setting") for kind in PERMISSIONS
            for site, entry in exceptions.get(kind, {}).items()}


def engine_items(folder: Path) -> Items:
    """What each profile of the engine holds: history, cookies, bookmarks, permissions, extensions and settings."""
    items: Items = {}
    for file in sorted(folder.rglob("Preferences")):
        place, name = file.parent, str(file.parent.relative_to(folder))
        preferences = read_json(file)
        cookies = next((path for path in (place / "Network/Cookies", place / "Cookies") if path.is_file()),
                       place / "Cookies")
        found = {"history": rows(place / "History", "SELECT url FROM urls"),
                 "cookie": rows(cookies, "SELECT host_key, name, path FROM cookies WHERE is_persistent = 1"),
                 "bookmark": bookmarks(read_json(place / "Bookmarks").get("roots")),
                 "extension": (path.name for path in (place / "Extensions").glob("*") if len(path.name) == 32)}
        items |= {f"{name}, {kind} {entry}": True for kind, entries in found.items() for entry in entries}
        items |= {f"{name}, permission {key}": value for key, value in permissions(preferences).items()}
        items |= {f"{name}, setting {key}": value for key in ENGINE_SETTINGS
                  if (value := value_at(preferences, key)) is not None}
    return items


def engine_resets(folder: Path) -> dict[str, list[str]]:
    """The settings of each profile that the engine has ever put back to their first value, by its own account."""
    resets: dict[str, set[str]] = {}
    for file in sorted(folder.rglob("*Preferences")):
        found = value_at(read_json(file), "prefs.tracked_preferences_reset") or []
        resets.setdefault(str(file.parent.relative_to(folder)), set()).update(found)
    return {profile: sorted(names) for profile, names in resets.items() if names}


def page_name(tab: dict) -> str:
    """The name under which the page of this tab reports to the test server."""
    return parse_qs(urlsplit(tab.get("url", "")).query).get("name", [""])[0]


def largest_session(workspace: dict) -> dict:
    return max((window["session"] for window in workspace["windows"]),
               key=lambda session: sum(len(space["tabs"]) for space in session["spaces"]))


def split_tabs(split: dict) -> list[str]:
    """The tabs side by side. 0.3.4 also reads two tabs and a ratio, but saves a tree of panes."""
    return split["tabIDs"] if "tabIDs" in split else panes(split["root"])


def panes(node: dict) -> list[str]:
    return [node["pane"]] if "pane" in node else [tab for child in node["children"] for tab in panes(child)]


def selected_tabs(workspace: dict) -> dict[str, list[dict]]:
    """The tabs that each Space of the large window shows: the selected one, or the two of a split."""
    found = {}
    for space in largest_session(workspace)["spaces"]:
        selected = space.get("selectedTabID")
        splits = map(split_tabs, space.get("splits", []))
        shown = next((tabs for tabs in splits if selected in tabs), [selected])
        found[space["name"]] = [tab for tab in space["tabs"] if tab["id"] in shown]
    return found


def selected_pages(workspace: dict) -> dict[str, list[str]]:
    return {space: [page_name(tab) for tab in tabs] for space, tabs in selected_tabs(workspace).items()}


def strange_pages(workspace: dict, origin: str) -> dict[str, list[str]]:
    """The Spaces that show nothing, or a page that is not of the large session, with the addresses there."""
    ours = f"{origin}/titled.html?name="
    return {space: [tab["url"] for tab in tabs] for space, tabs in selected_tabs(workspace).items()
            if not tabs or not all(tab["url"].startswith(ours) for tab in tabs)}


def tab_ids(workspace: dict) -> set[str]:
    """The tabs of the large window."""
    return {tab["id"] for space in largest_session(workspace)["spaces"] for tab in space["tabs"]}


def tab_on_screen(workspace: dict) -> dict | None:
    """The selected tab of the selected Space in the large window."""
    session = largest_session(workspace)
    space = next(space for space in session["spaces"] if space["id"] == session["selectedSpaceID"])
    return next((tab for tab in space["tabs"] if tab["id"] == space.get("selectedTabID")), None)


def last_closed(workspace: dict) -> str:
    """The page that Shift-Command-T opens in the selected Space of the large window."""
    session = largest_session(workspace)
    closed = [item["tab"] for item in session["closedTabs"] if item["spaceID"] == session["selectedSpaceID"]]
    return page_name(closed[-1]) if closed else ""


# Comparing

def holds(before: object, after: object) -> bool:
    """Whether everything of `before` is still there. A newer build may add fields of its own."""
    if isinstance(before, dict):
        return isinstance(after, dict) and all(key in after and holds(value, after[key])
                                               for key, value in before.items())
    return before == after


def lost(before: Items, after: Items) -> Items:
    """What is missing or has another value, with both values."""
    return {name: {"before": value, "after": after.get(name)} for name, value in before.items()
            if name not in after or not holds(value, after[name])}


def all_items(folder: Path, settings: Items) -> dict[str, Items]:
    """Everything that the app has saved in its folder, by kind, with its settings in macOS."""
    return {"windows, Spaces and tabs": workspace_items(read_json(folder / "workspace.json")),
            "choices for profiles": preference_items(read_json(folder / "preferences.json")),
            "settings": settings,
            ENGINE_KIND: engine_items(folder / "Chromium")}


def all_lost(before: dict[str, Items], after: dict[str, Items]) -> dict[str, Items]:
    return {kind: lost(items, after[kind]) for kind, items in before.items()}


def shortened(items: Items, most: int = 12) -> Items:
    """Enough for the summary of a run. The whole list goes into a file of its own."""
    return {"number": len(items), "first": dict(list(items.items())[:most])} if items else {}
