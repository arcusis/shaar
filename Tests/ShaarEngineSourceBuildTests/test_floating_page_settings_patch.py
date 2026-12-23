# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A floating page window has the settings of its profile, also after Chromium sends them again."""

import hashlib
import json
import re
import unittest
from pathlib import Path

from test_agent_tab_mark_patch import MARK, PATCHES, added, file_change

ROOT = Path(__file__).resolve().parents[2]
PATCH = PATCHES / "0217-shaar-floating-page-settings.patch"
FOLDER = "chrome/browser/ui/views/picture_in_picture"


class FloatingPageSettingsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.patch = PATCH.read_text()

    def test_the_patch_is_listed_with_its_digest(self):
        patches = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())["patches"]
        listed = {Path(entry["file"]).name: entry["sha256"] for entry in patches}
        self.assertEqual(listed[PATCH.name], hashlib.sha256(PATCH.read_bytes()).hexdigest())

    def test_only_the_floating_page_window_changes(self):
        self.assertEqual(re.findall(r"^diff --git a/(\S+)", self.patch, re.M),
                         [f"{FOLDER}/BUILD.gn", f"{FOLDER}/document_pip_host.cc"])
        self.assertNotRegex(self.patch, r"(?m)^-(?!-- )")

    def test_its_page_follows_the_profile_before_any_other_helper(self):
        change = file_change(self.patch, f"{FOLDER}/document_pip_host.cc")
        self.assertIn(" void DocumentPipHost::CreateChildWebContentsHelpers(\n", change)
        self.assertRegex(change, r"child_web_contents\) \{\n(\+  //.*\n)+"
                                 r"\+  PrefsTabHelper::CreateForWebContents\(child_web_contents\);\n")

    def test_the_helper_keeps_the_rule_of_a_marked_tab(self):
        helper = file_change(MARK.read_text(), "chrome/browser/ui/prefs/prefs_tab_helper.cc")
        self.assertEqual(added(helper).count("local_network::ApplyToRendererPreferences("), 2)


if __name__ == "__main__":
    unittest.main()
