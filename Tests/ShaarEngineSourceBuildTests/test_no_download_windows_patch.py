# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Chromium opens no download window of its own when Shaar embeds the engine (#3948)."""

import hashlib
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = ENGINE / "patches/0188-shaar-no-download-windows.patch"
LAYER_TEST = "chrome/browser/shaar/downloads/shaar_download_bubble_unittest.cc"
TOOLBAR = "chrome/browser/ui/views/download/bubble/download_toolbar_ui_controller.cc"


def hunks(source, path):
    """The text of each hunk the patch makes in one file."""
    body = source.split(f"+++ b/{path}\n", 1)[1].split("\ndiff --git ", 1)[0]
    return body.split("\n@@ ")


class NoDownloadWindowsPatchTests(unittest.TestCase):
    def setUp(self):
        self.source = PATCH.read_text()

    def test_shaar_may_not_open_download_windows(self):
        self.assertIn("+bool MayOpenDownloadWindows() {\n"
                      "+  return !base::CommandLine::ForCurrentProcess()"
                      "->HasSwitch(\"shaar-embedder\");", self.source)

    def test_both_windows_are_stopped_where_they_are_created(self):
        toolbar = hunks(self.source, TOOLBAR)
        bubble = next(hunk for hunk in toolbar if "DownloadToolbarUIController::ShowBubble(" in hunk)
        self.assertLess(bubble.index("+  if (!download::MayOpenDownloadWindows()) {\n+    return;"),
                        bubble.index("if (!pending_bubble_"))
        animation = next(hunk for hunk in toolbar
                         if "has_pending_download_started_animation_ = false;" in hunk)
        self.assertLess(animation.index("+  if (!download::MayOpenDownloadWindows() ||"),
                        animation.index("tabs::TabInterface* const tab"))

    def test_held_downloads_keep_their_one_hour_limit(self):
        controller = "\n".join(hunks(self.source, "chrome/browser/download/download_ui_controller.cc"))
        self.assertIn("+    delegate->ScheduleCancelForEphemeralWarning(item->GetGuid());", controller)
        self.assertIn("+  ScheduleCancelForUnlistedWarning(profile_, item);", controller)

    def test_manifest_lists_the_patch_and_the_layer_test(self):
        manifest = json.loads((ENGINE / "source-build.json").read_text())
        self.assertIn({"file": str(PATCH.relative_to(ROOT)),
                       "sha256": hashlib.sha256(PATCH.read_bytes()).hexdigest()},
                      manifest["patches"])
        self.assertEqual(manifest["layer"]["files"][LAYER_TEST],
                         hashlib.sha256((ENGINE / "layer" / LAYER_TEST).read_bytes()).hexdigest())
        build = (ENGINE / "layer/chrome/browser/shaar/BUILD.gn").read_text()
        tests = build.split('test("shaar_layer_unittests")', 1)[1].split("\n}\n", 1)[0]
        self.assertIn('"downloads/shaar_download_bubble_unittest.cc"', tests)


if __name__ == "__main__":
    unittest.main()
