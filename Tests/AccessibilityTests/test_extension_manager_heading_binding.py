# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]


class ExtensionManagerHeadingBindingTests(unittest.TestCase):
    def test_manager_title_uses_the_voiceover_heading_trait(self):
        source = (ROOT / "Sources/ArcusisBrowser/ExtensionGrid.swift").read_text(encoding="utf-8")

        self.assertIn(
            "Text(title).font(.headline)"
            ".accessibilityAddTraits(ExtensionManagerPanel.headingTraits)", source)


if __name__ == "__main__":
    unittest.main()
