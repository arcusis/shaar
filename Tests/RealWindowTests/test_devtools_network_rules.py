# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit tests for the DevTools shared network rules real-window scenario (#1597)."""

from __future__ import annotations

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
import evidence
from scenarios import devtools_network_rules as scenario
import steps


FRAME = {"x": 10, "y": 10, "width": 120, "height": 28}


def node(role: str, label: str = "", value: str = "", title: str = "", frame: dict | None = FRAME) -> dict:
    item: dict = {"role": role}
    if label:
        item["label"] = label
    if value:
        item["value"] = value
    if title:
        item["title"] = title
    if frame is not None:
        item["frame"] = frame
    return item


class FakeDevToolsState:
    """Minimal in-memory model of two tabs with DevTools Network rules drawers."""

    def __init__(self, *, share_project_rules: bool = True, restore_site_rules: bool = True,
                 allow_add_folder: bool = True, prompt_allow: bool = True):
        self.share_project_rules = share_project_rules
        self.restore_site_rules = restore_site_rules
        self.allow_add_folder = allow_add_folder
        self.prompt_allow = prompt_allow

        self.active_tab = "site-a"
        self.tab_scope = {"site-a": scenario.THIS_SITE, "site-b": scenario.THIS_SITE}
        self.site_rules: dict[str, list[str]] = {"site-a": [], "site-b": []}
        self.project_rules: list[str] = []
        self.drawer_open = {"site-a": False, "site-b": False}
        self.menu_open = False
        self.menu_query = ""
        self.editor_open = False
        self.editor_url = ""
        self.scrolled_down = False
        self.pending_allow = False
        self.pending_folder: str | None = None
        self.panel_open = False
        self.typing_command = False
        self.command_buffer = ""
        self.windows_counter = 1

    def current_rules(self) -> list[str]:
        scope = self.tab_scope[self.active_tab]
        if scope == scenario.THIS_SITE:
            if not self.restore_site_rules and self.pending_folder is not None and self.active_tab == "site-a":
                return list(self.project_rules)
            return list(self.site_rules[self.active_tab])
        if self.active_tab == "site-b" and not self.share_project_rules:
            return []
        return list(self.project_rules)

    def nodes(self) -> list[dict]:
        items: list[dict] = []
        if not self.drawer_open[self.active_tab]:
            return items
        scope = self.tab_scope[self.active_tab]
        items.append(node("AXGroup", label=scenario.DRAWER_PANEL, frame={"x": 10, "y": 10, "width": 400, "height": 170}))
        items.append(node("AXPopUpButton", label=scenario.RULES_FOR, value=scope, frame={"x": 10, "y": 10, "width": 160, "height": 24}))
        items.append(node("AXButton", label=scenario.NEW_BUTTON, frame={"x": 200, "y": 10, "width": 60, "height": 24}))
        for index, rule in enumerate(self.current_rules()):
            items.append(node("AXStaticText", value=rule, frame={"x": 10, "y": 60 + index * 24, "width": 300, "height": 20}))
        if self.menu_open:
            items.append(node("AXMenuItem", label=scenario.THIS_SITE, frame={"x": 10, "y": 40, "width": 160, "height": 20}))
            if self.pending_folder:
                items.append(node("AXMenuItem", label=self.pending_folder, frame={"x": 10, "y": 64, "width": 160, "height": 20}))
            items.append(node("AXMenuItem", label=scenario.ADD_FOLDER, frame={"x": 10, "y": 88, "width": 160, "height": 20}))
        if self.editor_open:
            editor_height = 24 if self.scrolled_down else 1
            items.append(node("AXTextField", label=scenario.URL_LABEL, value=self.editor_url, frame={"x": 10, "y": 140, "width": 260, "height": editor_height}))
            items.append(node("AXButton", label=scenario.SAVE_BUTTON, frame={"x": 10, "y": 180, "width": 80, "height": editor_height}))
        if self.panel_open:
            items.append(node("AXButton", label="Select", frame={"x": 320, "y": 200, "width": 70, "height": 24}))
        if self.pending_allow:
            items.append(node("AXButton", label=scenario.ALLOW_BUTTON, frame={"x": 300, "y": 10, "width": 70, "height": 24}))
        return items

    def click(self, x: float, y: float) -> None:
        for item in self.nodes():
            f = item["frame"]
            if f["x"] <= x <= f["x"] + f["width"] and f["y"] <= y <= f["y"] + f["height"]:
                label = item.get("label", "")
                if label == scenario.RULES_FOR:
                    self.menu_open = True
                    self.menu_query = ""
                    return
                if label == scenario.ADD_FOLDER:
                    self.menu_open = False
                    self.panel_open = True
                    self.windows_counter += 1
                    return
                if item.get("role") == "AXMenuItem":
                    self.menu_open = False
                    self.tab_scope[self.active_tab] = label
                    return
                if label == scenario.NEW_BUTTON:
                    self.editor_open = True
                    self.editor_url = ""
                    self.scrolled_down = False
                    return
                if label == scenario.URL_LABEL:
                    return
                if label == scenario.SAVE_BUTTON:
                    self.editor_open = False
                    if self.tab_scope[self.active_tab] == scenario.THIS_SITE:
                        self.site_rules[self.active_tab].append(self.editor_url)
                    else:
                        self.project_rules.append(self.editor_url)
                    return
                if label == scenario.ALLOW_BUTTON:
                    self.pending_allow = False
                    if self.allow_add_folder and self.pending_folder:
                        self.tab_scope[self.active_tab] = self.pending_folder
                    return

    def key(self, name: str, modifiers: str = "") -> None:
        if name == "p" and modifiers == "cmd+shift":
            self.typing_command = True
            self.command_buffer = ""
        elif name == "return":
            if self.typing_command:
                self.typing_command = False
                if scenario.SHOW_NETWORK_RULES in self.command_buffer:
                    self.drawer_open[self.active_tab] = True
            elif self.menu_open:
                self.menu_open = False
                query = self.menu_query.lower()
                self.menu_query = ""
                options = [scenario.THIS_SITE]
                if self.pending_folder:
                    options.append(self.pending_folder)
                options.append(scenario.ADD_FOLDER)
                matched = next((opt for opt in options if opt.lower().startswith(query)), None)
                if matched == scenario.ADD_FOLDER:
                    self.panel_open = True
                    self.windows_counter += 1
                elif matched is not None:
                    self.tab_scope[self.active_tab] = matched
            elif self.editor_open:
                self.editor_open = False
                if self.tab_scope[self.active_tab] == scenario.THIS_SITE:
                    self.site_rules[self.active_tab].append(self.editor_url)
                else:
                    self.project_rules.append(self.editor_url)
            elif self.panel_open:
                self.panel_open = False
                if self.allow_add_folder:
                    self.pending_folder = scenario.project_label(scenario.PROJECT_FOLDER)
                    if self.prompt_allow:
                        self.pending_allow = True
                    else:
                        self.tab_scope[self.active_tab] = self.pending_folder
        elif name == "w" and modifiers == "cmd":
            self.active_tab = "site-a"

    def drag(self, start: tuple[float, float], target: tuple[float, float]) -> None:
        if target[1] < start[1]:
            self.drags = getattr(self, "drags", 0) + 1

    def scroll(self, _x: float, _y: float, pixels: int) -> None:
        self.scrolled_down = pixels < 0

    def type(self, text: str) -> str:
        if self.typing_command:
            self.command_buffer += text
        elif self.menu_open:
            self.menu_query += text
        elif self.editor_open:
            self.editor_url = text
        return text


class DevToolsNetworkRulesTests(unittest.TestCase):
    def test_second_site_starts_real_loopback_server_and_shuts_down(self):
        with scenario.second_site() as server:
            self.assertGreater(server.server_port, 0)
            self.assertEqual(server.origin, f"http://127.0.0.1:{server.server_port}")

    def test_helpers_extract_scope_and_rules(self):
        nodes = [
            node("AXPopUpButton", label=scenario.RULES_FOR, value="Project: demo"),
            node("AXStaticText", value=scenario.SHARED_RULE),
            node("AXButton", label="Hidden", frame={"x": 0, "y": 0, "width": 0, "height": 0}),
        ]
        control = scenario.scope_control(nodes)
        self.assertIsNotNone(control)
        self.assertEqual(scenario.scope_value(control), "Project: demo")
        self.assertTrue(scenario.has_rule(nodes, scenario.SHARED_RULE))
        self.assertFalse(scenario.has_rule(nodes, "https://missing.example/"))
        self.assertIsNone(scenario.find_control(nodes, "Hidden", roles=("AXButton",)))

    def run_simulated(self, state: FakeDevToolsState) -> list[evidence.Check]:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            ev = evidence.Evidence(root / "evidence")
            desktop = mock.MagicMock()
            desktop.click.side_effect = state.click
            desktop.scroll.side_effect = state.scroll
            desktop.drag.side_effect = lambda start, target: state.drag(start, target)
            desktop.key.side_effect = state.key
            desktop.type.side_effect = state.type
            desktop.windows.side_effect = lambda: [{"id": i} for i in range(state.windows_counter)]
            desktop.tree.side_effect = lambda pid: {"children": [{"role": "AXWindow", "children": state.nodes()}]}

            site_a = mock.MagicMock(server_port=41001, reports=[])
            site_b = mock.MagicMock(server_port=41002, reports=[])

            browser = mock.MagicMock(pid=101, desktop=desktop, site=site_a)
            browser.running.return_value = 101

            def enter_address(url: str, shortcut: str = "t") -> None:
                state.active_tab = "site-b"
                site_b.reports.append({"page": "site-b"})

            browser.enter_address.side_effect = enter_address
            case = steps.Case(browser, ev, "shared folder rules in DevTools")

            class FakeSecondSite:
                def __enter__(self):
                    return site_b

                def __exit__(self, *args):
                    return False

            with mock.patch.object(scenario, "PROJECT_FOLDER", root / "Shaar network rules project"), \
                    mock.patch.object(scenario, "remove", return_value=None), \
                    mock.patch.object(scenario, "second_site", return_value=FakeSecondSite()), \
                    mock.patch.object(scenario, "press_key", side_effect=lambda _b, k, m="": state.key(k, m)), \
                    mock.patch.object(scenario, "go_to", return_value=None), \
                    mock.patch.object(scenario.time, "sleep", return_value=None), \
                    mock.patch.object(steps.time, "sleep", return_value=None), \
                    mock.patch.object(scenario, "wait_until", side_effect=lambda cond, *a, **kw: cond()):
                scenario.shared_folder_rules(case)
            return ev.checks

    def test_full_shared_folder_flow_passes_with_allow_prompt(self):
        checks = self.run_simulated(FakeDevToolsState(prompt_allow=True))
        self.assertGreaterEqual(len(checks), 7)
        self.assertTrue(all(check.status == evidence.PASS for check in checks), checks)

    def test_add_folder_works_when_already_permitted_without_allow_prompt(self):
        checks = self.run_simulated(FakeDevToolsState(prompt_allow=False))
        self.assertTrue(all(check.status == evidence.PASS for check in checks), checks)

    def test_fails_when_second_site_does_not_show_shared_rules(self):
        checks = self.run_simulated(FakeDevToolsState(share_project_rules=False))
        failed = {c.name for c in checks if c.status == evidence.FAIL}
        self.assertIn("two sites on the same folder show the same rules", failed)

    def test_fails_when_switching_back_does_not_restore_site_rules(self):
        checks = self.run_simulated(FakeDevToolsState(restore_site_rules=False))
        failed = {c.name for c in checks if c.status == evidence.FAIL}
        self.assertIn("switching back to a single site shows its own rules", failed)

    def test_fails_when_add_folder_does_not_select_project(self):
        checks = self.run_simulated(FakeDevToolsState(allow_add_folder=False))
        failed = {c.name for c in checks if c.status == evidence.FAIL}
        self.assertIn("Add folder works in the app", failed)


if __name__ == "__main__":
    unittest.main()
