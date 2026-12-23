# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page in a tab without the local network opens no file panel, and the app still hands files over."""

import hashlib
import json
import re
import unittest
from pathlib import Path

from test_agent_tab_mark_patch import LAYER, MARK, PATCHES, added, file_change

ROOT = Path(__file__).resolve().parents[2]
PATCH = PATCHES / "0209-shaar-tabs-without-file-panels.patch"
FIELD = "content/browser/web_contents/web_contents_impl.cc"
PICKERS = "content/browser/file_system_access/file_system_access_manager_impl.cc"


class FilePanelTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.patch = PATCH.read_text()

    def test_the_patch_is_listed_with_its_digest_after_the_mark(self):
        patches = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())["patches"]
        listed = {Path(entry["file"]).name: entry["sha256"] for entry in patches}
        self.assertEqual(listed[PATCH.name], hashlib.sha256(PATCH.read_bytes()).hexdigest())
        names = list(listed)
        self.assertLess(names.index(MARK.name), names.index(PATCH.name))

    def test_a_file_field_is_cancelled_before_anything_opens(self):
        """The page's own request, where leaving early runs the cancellation."""
        change = file_change(self.patch, FIELD)
        self.assertEqual(change.count("\n@@ "), 1)
        self.assertRegex(change, r"@@ void WebContentsImpl::RunFileChooser\(\n"
                                 r"   absl::Cleanup cancel_chooser = \[&listener\] \{\n"
                                 r"     listener->FileSelectionCanceled\(\);\n   \};\n"
                                 r"\+  if \(IsLocalNetworkRefused\(this\)\) \{\n(?:\+    //.*\n)+"
                                 r"\+    return;\n\+  \}\n   if \(visibility_")

    def test_the_pickers_end_as_a_cancelled_one(self):
        """All three pickers come through this function. The page gets the AbortError of a cancelled panel."""
        change = file_change(self.patch, PICKERS)
        self.assertIn("@@ void ShowFilePickerOnUIThread(\n", change)
        condition = change[change.index("   if (!web_contents ||"):]
        self.assertIn("+      IsLocalNetworkRefused(web_contents) || ", condition)
        self.assertLess(condition.index("IsLocalNetworkRefused"), condition.index("FileSystemAccessStatus::kOperationAborted"))

    def test_only_these_two_places_change(self):
        """DOM.setFileInputFiles and the listing of a folder that was handed over open no panel."""
        self.assertEqual(re.findall(r"^diff --git a/(\S+)", self.patch, re.M), [PICKERS, FIELD])
        self.assertEqual(added(self.patch).count("IsLocalNetworkRefused("), 2)

    def test_the_interface_says_so(self):
        header = (LAYER / "public/shaar_engine.h").read_text() + added(MARK.read_text())
        self.assertIn("it is told that the user cancelled", header)
        self.assertIn("DOM.setFileInputFiles", header)


if __name__ == "__main__":
    unittest.main()
