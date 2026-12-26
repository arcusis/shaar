# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0120-shaar-native-printing.patch"


class PrintSelectionOptionPatchTests(unittest.TestCase):
    def test_native_panel_selection_option_is_conditional(self):
        source = PATCH.read_text()
        self.assertIn("NSPrintPanelShowsCopies", source)
        self.assertIn("NSPrintPanelShowsPageRange", source)
        self.assertIn("if (has_selection)", source)
        self.assertIn("panel.options |= NSPrintPanelShowsPrintSelection;", source)

    def test_selection_option_is_cleared_when_page_has_no_selection(self):
        source = PATCH.read_text()
        self.assertIn("} else {", source)
        self.assertIn(
            "panel.options &= ~NSPrintPanelShowsPrintSelection;", source
        )


if __name__ == "__main__":
    unittest.main()
