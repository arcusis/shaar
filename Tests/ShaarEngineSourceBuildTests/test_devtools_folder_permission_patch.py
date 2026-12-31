# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""DevTools folder access asks the user in a native macOS sheet over the Shaar window (#1597)."""

import hashlib
import json
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
PATCH = "ThirdParty/ChromiumEngine/patches/0236-shaar-devtools-folder-permission.patch"
LAYER_H = "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools_folder_permission.h"
LAYER_MM = "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools_folder_permission.mm"
LAYER_TEST = "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools_folder_permission_unittest.mm"


class DevToolsFolderPermissionPatchTests(unittest.TestCase):
    def test_patch_is_listed_with_matching_digest(self):
        manifest = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())
        digests = {entry["file"]: entry["sha256"] for entry in manifest["patches"]}
        self.assertEqual(digests[PATCH], hashlib.sha256((ROOT / PATCH).read_bytes()).hexdigest())

    def test_embedder_hook_runs_before_views_modal_dialog(self):
        patch = (ROOT / PATCH).read_text()
        self.assertLess(
            patch.index('HasSwitch("shaar-embedder")'),
            patch.index("features::kDevToolsNewPermissionDialog"),
        )
        self.assertIn("shaar::devtools::ConfirmDirectoryPermission(", patch)

    def test_native_sheet_never_auto_approves_queues_behind_chooser_and_logs_refusals(self):
        header = (ROOT / LAYER_H).read_text()
        mm = (ROOT / LAYER_MM).read_text()
        unit = (ROOT / LAYER_TEST).read_text()
        self.assertNotIn("has_attached_sheet", header)
        self.assertNotIn("attachedSheet", mm)
        self.assertIn("beginSheetModalForWindow:host", mm)
        self.assertIn('allow_button.keyEquivalent = @"";', mm)
        self.assertIn("NSAlertFirstButtonReturn", mm)
        self.assertIn("CanPromptForDirectoryPermission", mm)
        self.assertIn("WebContentsDestroyed", mm)
        self.assertIn("LOG(WARNING)", mm)
        self.assertIn("ResolveHostWindow", mm)
        self.assertIn("attachedSheet", unit)


if __name__ == "__main__":
    unittest.main()
