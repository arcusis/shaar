# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""View Page Source and View Frame Source open the source of websites (#4077)."""

import unittest
from pathlib import Path

from test_agent_tab_mark_patch import PATCHES, added

REMOVED = PATCHES / "0193-shaar-remove-view-source-context-menu.patch"
OFFERED = PATCHES / "0225-shaar-source-of-websites.patch"
TABS = Path(__file__).resolve().parents[2] / (
    "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/windows_tabs/shaar_windows_tabs_lifecycle.cc")


class ViewSourceTests(unittest.TestCase):
    def test_every_block_of_the_older_patch_is_taken_out_again(self):
        blocks = added(REMOVED.read_text()).count("IsShaarEmbedder()")
        removed = [line for line in OFFERED.read_text().splitlines()
                   if line.startswith("-") and "IsShaarEmbedder()" in line]
        self.assertEqual(len(removed), blocks)

    def test_both_commands_ask_for_the_address_of_their_page(self):
        change = added(OFFERED.read_text())
        self.assertIn("return MayShowSourceOf(params_.page_url) && IsViewSourceEnabled();", change)
        self.assertIn("return MayShowSourceOf(params_.frame_url) && IsViewSourceEnabled();", change)

    def test_a_source_address_needs_the_menu_command(self):
        adoption = TABS.read_text().split("bool AdoptPageWebContents(", 1)[1]
        check = adoption.index("if (target_url.SchemeIs(content::kViewSourceScheme) != shows_source) {")
        self.assertLess(check, adoption.index("AppendWebContents("))


if __name__ == "__main__":
    unittest.main()
