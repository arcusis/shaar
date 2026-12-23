# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Chromium never asks about running downloads in a window that nobody sees."""

import hashlib
import json
import re
import unittest
from pathlib import Path

from test_agent_tab_mark_patch import PATCHES, file_change

ROOT = Path(__file__).resolve().parents[2]
PATCH = PATCHES / "0219-shaar-no-question-about-downloads.patch"
CONTROLLER = "chrome/browser/ui/unload_controller.cc"
ADAPTER = ROOT / ("ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/downloads/"
                  "shaar_downloads_lifecycle_adapter.cc")


class DownloadQuestionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.patch = PATCH.read_text()

    def test_the_patch_is_listed_with_its_digest(self):
        patches = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())["patches"]
        listed = {Path(entry["file"]).name: entry["sha256"] for entry in patches}
        self.assertEqual(listed[PATCH.name], hashlib.sha256(PATCH.read_bytes()).hexdigest())

    def test_a_window_of_the_app_closes_before_anything_is_asked(self):
        self.assertEqual(re.findall(r"^diff --git a/(\S+)", self.patch, re.M), [CONTROLLER])
        self.assertNotRegex(self.patch, r"(?m)^-(?!-- )")
        change = file_change(self.patch, CONTROLLER)
        start = change.index(" bool UnloadController::CanCloseWithInProgressDownloads() {\n+")
        self.assertRegex(change[start:], r'HasSwitch\("shaar-embedder"\)\) \{\n\+    return true;\n')

    def test_a_private_session_never_gets_the_list_of_a_profile(self):
        source = ADAPTER.read_text()
        private = source.split("shaar_error_code HandlePrivateDownload(", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("Downloads::HandlePrivate(manager", private)
        self.assertNotIn("GetDownloadsData", private)
        regular = source.split("shaar_error_code HandleLifecycleDownload(", 1)[1]
        self.assertLess(regular.index("scope.private_session, operation"), regular.index("GetDownloadsData"))


if __name__ == "__main__":
    unittest.main()
