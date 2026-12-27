# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the scenario reads the sidebar from the answers of the tool."""

from __future__ import annotations

from pathlib import Path
import sys
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "real_window"))

from scenarios import agent_organize as scenario


def tab(name: str, **facts: object) -> dict:
    return {"id": f"id-{name}", "url": f"http://127.0.0.1:9/titled.html?name={name}", **facts}


class AgentOrganizeTests(unittest.TestCase):
    def setUp(self):
        folder = {"id": "f", "name": "Travel"}
        answers = {"profiles": [{"spaces": [{"id": "s"}, {"id": "t", "folders": [folder]}]}],
                   "tab": [tab("a", isPinned=True), tab("b", folder="f"), tab("c"), tab("d", folder="f")]}
        self.tool = mock.Mock()
        self.tool.ask.side_effect = lambda word, *_: answers[word]

    def test_every_tab_is_in_one_list(self):
        self.assertEqual(scenario.lists(self.tool), {"pinned": ["a"], "Travel": ["b", "d"], "loose": ["c"]})
        self.assertEqual(scenario.ids(self.tool)["d"], "id-d")

    def test_only_wrong_lists_are_told(self):
        found = scenario.lists(self.tool)
        self.assertEqual(scenario.difference(found, dict(found)), {})
        self.assertEqual(scenario.difference(found, {**found, "Travel": ["d", "b"], "News": ["e"]}), {
            "Travel": {"found": ["b", "d"], "expected": ["d", "b"]}, "News": {"found": [], "expected": ["e"]}})

    def test_expanded_folder_matches_current_and_legacy_voiceover_labels(self):
        browser = mock.Mock()
        browser.element.side_effect = lambda text: {"label": text, "value": "expanded"} if text == "Travel, folder" else None
        self.assertIsNotNone(scenario.expanded_folder(browser, "Travel"))

        browser.element.side_effect = lambda text: {"label": text, "value": "collapsed"} if text == "Travel, folder" else None
        self.assertIsNone(scenario.expanded_folder(browser, "Travel"))

        browser.element.side_effect = lambda text: {"label": text} if text == "Travel, expanded" else None
        self.assertIsNotNone(scenario.expanded_folder(browser, "Travel"))

        browser.element.side_effect = lambda _: None
        self.assertIsNone(scenario.expanded_folder(browser, "Travel"))


if __name__ == "__main__":
    unittest.main()
