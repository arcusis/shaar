# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Test how the scenario reads the name of a tab, without a window."""

from pathlib import Path
import sys
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from browser import BrowserError
from scenarios import tab_names


def case_with(label, field=None):
    case = mock.Mock()
    case.browser.elements.return_value = [{"label": label, "frame": {"x": 0, "y": 0, "width": 10, "height": 10}}]
    case.browser.element.return_value = field
    return case


class TabNamesTests(unittest.TestCase):
    def test_a_name_counts_only_together_with_the_title_of_the_page(self):
        named, plain = case_with("Mail, Page first, Pinned"), case_with("Page first, Pinned")
        self.assertTrue(tab_names.is_named(named, "first"))
        self.assertFalse(tab_names.has_no_name(named, "first"))
        self.assertTrue(tab_names.has_no_name(plain, "first"))
        self.assertFalse(tab_names.is_named(plain, "first"))

    def test_nothing_is_typed_while_there_is_no_field(self):
        """The letters would go into the page."""
        case = case_with("Page first")
        with (mock.patch.object(tab_names, "wait_until", return_value=None), mock.patch("time.sleep"),
              self.assertRaisesRegex(BrowserError, "no field")):
            tab_names.type_name(case, "first", "Mail", "return")
        case.desktop.type.assert_not_called()
        case.desktop.key.assert_not_called()

    def test_the_scenario_uses_the_names_of_the_app(self):
        sources = ROOT / "Sources/ArcusisBrowser"
        self.assertIn(f'ShellL10n.string("{tab_names.RENAME}")',
                      (sources / "SidebarTabMenu.swift").read_text(encoding="utf-8"))
        self.assertIn(f'accessibilityIdentifier("{tab_names.FIELD}")',
                      (sources / "SidebarTabList.swift").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
