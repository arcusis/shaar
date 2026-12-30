# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Test section count parsing for Settings -> Extensions real-window pictures."""

from pathlib import Path
import sys
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from scenarios import extensions_settings_pictures as scenario


class ExtensionSectionCountsTests(unittest.TestCase):
    def test_parses_split_adjacent_ax_texts(self):
        texts = ["Extensions", "In all profiles", "3", "1Password", "Only in some", "27", "Dark Reader"]
        self.assertEqual(scenario.parse_section_counts(texts), (3, 27))

    def test_parses_combined_ax_texts(self):
        self.assertEqual(
            scenario.parse_section_counts(["In all profiles 3", "1Password", "Only in some 27"]),
            (3, 27),
        )
        self.assertEqual(
            scenario.parse_section_counts(["IN ALL PROFILES, 3", "ONLY IN SOME, 27"]),
            (3, 27),
        )

    def test_reads_headers_from_settings_window_tree_outside_list_node(self):
        tree = {
            "role": "AXApplication",
            "children": [
                {
                    "role": "AXWindow",
                    "title": "Settings",
                    "children": [
                        {"role": "AXGroup", "identifier": "settings.extensions.list", "children": []},
                        {"role": "AXStaticText", "value": "In all profiles"},
                        {"role": "AXStaticText", "value": "3"},
                        {"role": "AXStaticText", "value": "Only in some"},
                        {"role": "AXStaticText", "value": "27"},
                    ],
                }
            ],
        }
        browser = mock.Mock(pid=42)
        browser.desktop.tree.return_value = tree
        self.assertEqual(scenario.extension_section_counts(browser), (3, 27))

    def test_falls_back_to_row_identifiers_when_headers_absent(self):
        rows = [
            {"role": "AXRow", "identifier": f"settings.extensions.row.ext-{index:02d}"}
            for index in range(30)
        ]
        browser = mock.Mock(pid=42)
        browser.desktop.tree.return_value = {"role": "AXApplication", "children": rows}
        self.assertEqual(scenario.extension_section_counts(browser), (3, 27))
