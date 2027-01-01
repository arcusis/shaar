# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""DevTools Network rules shared across a Workspace project folder (#1597).

Proves three app-level behaviors in real Shaar windows:
1. "Add folder…" in the Rules for menu adds a real Workspace project folder.
2. Two distinct sites set to the same project folder show the same shared rules.
3. Switching back to "This site" restores that site's own rules without deleting either list.
"""

from __future__ import annotations

import contextlib
from collections.abc import Iterator
from pathlib import Path
import time

from browser import Browser, BrowserError
from desktop import center, remove, wait_until
from evidence import Evidence
from scenarios.session import press_key
from site_server import Site
from steps import Case, app_nodes, go_to, run_cases, wait_for_new_window, with_new_profile


PROJECT_FOLDER = Path.home() / "Shaar network rules project"
RULES_FOR = "Rules for"
THIS_SITE = "This site"
ADD_FOLDER = "Add folder\u2026"
SHOW_NETWORK_RULES = "Show Network rules"
NEW_BUTTON = "New"
URL_LABEL = "URL"
SAVE_BUTTON = "Save"
ALLOW_BUTTON = "Allow"
DRAWER_PANEL = "Network rules panel"
MIN_VISIBLE_HEIGHT = 12
SHARED_RULE = "https://shared-project.example/api/rules-proof"
SCOPE_ROLES = ("AXPopUpButton", "AXComboBox")
TEXT_FIELDS = ("label", "title", "value", "description")


def project_label(folder: Path) -> str:
    return f"Project: {folder.name}"


def node_texts(node: dict) -> tuple[str, ...]:
    return tuple(str(node[key]).strip() for key in TEXT_FIELDS if node.get(key))


def drawer_texts(nodes: list[dict]) -> list[str]:
    return [text for node in nodes for text in node_texts(node)]


def has_rule(nodes: list[dict], url: str) -> bool:
    return any(url in text for text in drawer_texts(nodes))


def has_frame(node: dict) -> bool:
    frame = node.get("frame")
    return bool(frame and frame.get("width", 0) > 0 and frame.get("height", 0) > 0)


def find_control(nodes: list[dict], label: str, roles: tuple[str, ...] | None = None,
                 prefix: bool = False) -> dict | None:
    for node in nodes:
        if roles and node.get("role") not in roles:
            continue
        if not has_frame(node):
            continue
        texts = node_texts(node)
        if any(text.startswith(label) if prefix else text == label for text in texts):
            return node
    return None


def scope_control(nodes: list[dict]) -> dict | None:
    return find_control(nodes, RULES_FOR, roles=SCOPE_ROLES)


def scope_value(control: dict | None) -> str:
    if not control:
        return ""
    for key in ("value", "title"):
        text = str(control.get(key) or "").strip()
        if text and text != RULES_FOR:
            return text
    return ""


@contextlib.contextmanager
def second_site() -> Iterator[Site]:
    server = Site()
    try:
        yield server
    finally:
        server.shutdown()
        server.server_close()


def open_network_rules_drawer(case: Case) -> dict:
    """Opens DevTools and the Network rules drawer, returning the Rules for control."""
    if existing := scope_control(app_nodes(case)):
        return existing
    press_key(case.browser, "i", "cmd+alt")
    time.sleep(2.5)
    for _ in range(2):
        case.desktop.key("p", "cmd+shift")
        time.sleep(0.8)
        case.desktop.type(SHOW_NETWORK_RULES)
        time.sleep(0.5)
        case.desktop.key("return")
        control = wait_until(lambda: scope_control(app_nodes(case)), 10, 0.3)
        if control:
            time.sleep(0.5)
            expand_drawer(case)
            return scope_control(app_nodes(case)) or control
        time.sleep(1.5)
    raise BrowserError("DevTools Network rules drawer (Rules for) did not appear")


def is_unclipped(node: dict | None, min_height: int = MIN_VISIBLE_HEIGHT) -> bool:
    return bool(node and has_frame(node) and node["frame"].get("height", 0) >= min_height)


def drawer_panel(nodes: list[dict]) -> dict | None:
    return find_control(nodes, DRAWER_PANEL, roles=("AXGroup",)) or scope_control(nodes)


def expand_drawer(case: Case) -> None:
    """Drags the DevTools bottom drawer splitter upward so both the rule list and editor fit unclipped."""
    nodes = app_nodes(case)
    panel = drawer_panel(nodes)
    if not panel or panel["frame"].get("height", 0) >= 340:
        return
    tab = find_control(nodes, "Network rules", roles=("AXRadioButton",))
    x = center(panel["frame"])[0]
    start_y = (tab["frame"]["y"] - 1) if tab else (panel["frame"]["y"] - 28)
    target_y = max(140.0, start_y - 340.0)
    case.desktop.drag((x, start_y), (x, target_y))
    time.sleep(0.5)


def scroll_drawer_to(
    case: Case,
    label: str,
    roles: tuple[str, ...],
    pixels: int = -300,
    attempts: int = 12,
) -> dict | None:
    """Scrolls the short DevTools bottom drawer until the target control is unclipped."""
    node = wait_until(lambda: find_control(app_nodes(case), label, roles=roles), 10, 0.3)
    if not node:
        return None
    for _ in range(attempts):
        if is_unclipped(node):
            return node
        panel = drawer_panel(app_nodes(case))
        if not panel:
            break
        case.desktop.scroll(*center(panel["frame"]), pixels)
        time.sleep(0.3)
        node = find_control(app_nodes(case), label, roles=roles)
    return node if is_unclipped(node) else None


def choose_scope(case: Case, target: str, prefix: bool = False) -> None:
    control = scroll_drawer_to(case, RULES_FOR, SCOPE_ROLES, pixels=300)
    if not control:
        raise BrowserError("Rules for menu is not visible")
    case.desktop.click(*center(control["frame"]))
    time.sleep(0.5)
    # Use macOS native NSMenu type-ahead + Return instead of clicking Chromium WebArea
    # AXMenuItem rects (which report the <select> button frame, not the NSMenu item rect).
    query = target.rstrip("\u2026")
    case.desktop.type(query)
    time.sleep(0.3)
    case.desktop.key("return")


def create_rule(case: Case, url: str) -> None:
    new_button = scroll_drawer_to(case, NEW_BUTTON, ("AXButton",), pixels=300)
    if not new_button:
        raise BrowserError("Network rules drawer has no New button")
    case.desktop.click(*center(new_button["frame"]))
    url_field = scroll_drawer_to(case, URL_LABEL, ("AXTextField",), pixels=-300)
    if not url_field:
        raise BrowserError("Network rules editor has no visible URL field")
    case.desktop.click(*center(url_field["frame"]))
    case.desktop.key("a", "cmd")
    case.desktop.type(url)
    case.desktop.key("return")
    if not wait_until(lambda: has_rule(app_nodes(case), url), 3, 0.2):
        save_button = scroll_drawer_to(case, SAVE_BUTTON, ("AXButton",), pixels=-300)
        if not save_button:
            raise BrowserError("Network rules editor has no visible Save button")
        case.desktop.click(*center(save_button["frame"]))
    if panel := drawer_panel(app_nodes(case)):
        case.desktop.scroll(*center(panel["frame"]), 360)
        time.sleep(0.3)
    if not wait_until(lambda: has_rule(app_nodes(case), url), 10, 0.3):
        raise BrowserError(f"Saved rule {url!r} did not appear in the drawer")


def add_project_folder(case: Case, folder: Path) -> str:
    """Runs Add folder… through macOS NSOpenPanel and Chromium's Allow confirmation."""
    wanted = project_label(folder)
    choose_scope(case, ADD_FOLDER, prefix=True)
    def chooser_ready() -> dict | None:
        nodes = app_nodes(case)
        return (
            find_control(nodes, "Select", roles=("AXButton",))
            or find_control(nodes, "Open", roles=("AXButton",))
        )
    if not wait_until(chooser_ready, 10, 0.25):
        case.look("chooser-missing")
        raise BrowserError("Folder chooser (Select/Open button) did not appear")
    case.look("chooser-open")
    go_to(case, folder)
    case.look("add-folder-panel")
    case.desktop.key("return")
    time.sleep(1.5)
    case.look("after-panel-return")

    def confirm_or_selected() -> str:
        nodes = app_nodes(case)
        if allow := find_control(nodes, ALLOW_BUTTON, roles=("AXButton",)):
            case.look("allow-folder-access")
            case.desktop.click(*center(allow["frame"]))
            time.sleep(0.5)
            nodes = app_nodes(case)
        current = scope_value(scope_control(nodes))
        return current if current == wanted else ""

    return wait_until(confirm_or_selected, 15, 0.4) or scope_value(scope_control(app_nodes(case)))


def shared_folder_rules(case: Case) -> None:
    remove(PROJECT_FOLDER)
    PROJECT_FOLDER.mkdir(parents=True, exist_ok=True)
    (PROJECT_FOLDER / "README.txt").write_text("Shaar real-window network rules proof.\n", encoding="utf-8")

    with second_site() as other_site:
        site_a_rule = f"http://127.0.0.1:{case.site.server_port}/api/site-a-only"
        site_b_url = f"http://127.0.0.1:{other_site.server_port}/plain.html?name=site-b"
        wanted_project = project_label(PROJECT_FOLDER)

        case.browser.open("/plain.html?name=site-a", "site-a")
        try:
            control = open_network_rules_drawer(case)
        except BrowserError as error:
            if str(error) != "DevTools Network rules drawer (Rules for) did not appear":
                raise
            case.check("Network rules offers a scope menu", False)
            return
        case.check("Network rules offers a scope menu", True)
        case.look("site-a-initial")
        case.check("control: site A starts on This site", scope_value(control) == THIS_SITE, scope_value(control))

        create_rule(case, site_a_rule)
        nodes = app_nodes(case)
        case.look("site-a-own-rule")
        case.check("site A saves its own rule under This site", has_rule(nodes, site_a_rule), site_a_rule)

        chosen = add_project_folder(case, PROJECT_FOLDER)
        nodes = app_nodes(case)
        case.look("site-a-project-folder")
        if not case.check("Add folder works in the app", chosen == wanted_project, [chosen, wanted_project]):
            return
        case.check("control: switching to the new project folder hides site A own rule",
                   not has_rule(nodes, site_a_rule), site_a_rule)

        create_rule(case, SHARED_RULE)
        nodes = app_nodes(case)
        case.look("site-a-shared-rule")
        case.check("project folder saves a shared rule", has_rule(nodes, SHARED_RULE), SHARED_RULE)

        case.browser.enter_address(site_b_url, shortcut="t")
        if not wait_until(lambda: any(r.get("page") == "site-b" for r in other_site.reports), 15, 0.2):
            raise BrowserError("Site B did not load in the second tab")
        control_b = open_network_rules_drawer(case)
        nodes_b = app_nodes(case)
        case.look("site-b-initial")
        case.check("control: site B starts on This site without the shared rule",
                   scope_value(control_b) == THIS_SITE and not has_rule(nodes_b, SHARED_RULE),
                   scope_value(control_b))

        choose_scope(case, wanted_project)
        shared_shown = bool(wait_until(lambda: has_rule(app_nodes(case), SHARED_RULE), 10, 0.3))
        nodes_b = app_nodes(case)
        case.look("site-b-shared-folder")
        case.check("two sites on the same folder show the same rules",
                   scope_value(scope_control(nodes_b)) == wanted_project
                   and shared_shown and not has_rule(nodes_b, site_a_rule),
                   {"scope": scope_value(scope_control(nodes_b)), "shared": shared_shown})

        # Close site B tab to return to site A tab and switch back to This site.
        press_key(case.browser, "w", "cmd")
        time.sleep(1.5)
        open_network_rules_drawer(case)
        choose_scope(case, THIS_SITE)
        own_restored = bool(wait_until(
            lambda: has_rule(app_nodes(case), site_a_rule) and not has_rule(app_nodes(case), SHARED_RULE),
            10, 0.3,
        ))
        nodes_back = app_nodes(case)
        case.look("site-a-back-to-this-site")
        case.check("switching back to a single site shows its own rules",
                   scope_value(scope_control(nodes_back)) == THIS_SITE and own_restored,
                   {"scope": scope_value(scope_control(nodes_back)), "own_restored": own_restored})


def run(browser: Browser, evidence: Evidence) -> None:
    try:
        run_cases(browser, evidence, {"shared folder rules in DevTools": with_new_profile(shared_folder_rules)})
    finally:
        remove(PROJECT_FOLDER)
