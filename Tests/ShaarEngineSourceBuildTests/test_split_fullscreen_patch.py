# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page in either pane of Split View may fill the screen."""

import re
import unittest

from test_agent_tab_mark_patch import PATCHES, added, file_change

PATCH = PATCHES / "0166-shaar-embedded-tab-fullscreen.patch"
CONTROLLER = "chrome/browser/ui/exclusive_access/fullscreen_controller.cc"


class SplitFullscreenTests(unittest.TestCase):
    def test_only_a_visible_page_of_shaar_may_enter_beside_the_active_tab(self):
        patch = PATCH.read_text()
        self.assertEqual(re.findall(r"^\+\+\+ b/(\S+)", patch, re.M), [
            "chrome/browser/ui/exclusive_access/fullscreen_controller.h", CONTROLLER])
        change = added(file_change(patch, CONTROLLER))
        rule = change.split("bool IsShownBesideActiveTab(", 1)[1].split("\n}", 1)[0]
        self.assertIn('HasSwitch("shaar-embedder") &&', rule)
        self.assertIn("GetVisibility() == content::Visibility::VISIBLE", rule)

    def test_no_page_takes_the_screen_from_another(self):
        self.assertIn("(exclusive_access_tab() || !IsShownBesideActiveTab(web_contents))", PATCH.read_text())


if __name__ == "__main__":
    unittest.main()
