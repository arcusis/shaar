# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import hashlib
import json
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0165-shaar-fedcm-detached-widget.patch"
LIFECYCLE = (
    ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/lifecycle/shaar_lifecycle.cc"
)
LIFECYCLE_TEST = (
    ROOT
    / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/lifecycle/shaar_module_registry_unittest.cc"
)
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"


class FedCmDetachedWidgetPatchTests(unittest.TestCase):
    def test_patch_null_checks_top_level_widget(self):
        patch = PATCH.read_text()
        self.assertIn(
            "a/chrome/browser/ui/views/webid/fedcm_account_selection_view_desktop.cc",
            patch,
        )
        self.assertIn("views::Widget::GetWidgetForNativeWindow(top_level_native_window);", patch)
        self.assertIn("/*context=*/top_level_widget ? gfx::NativeWindow()", patch)
        self.assertIn(": top_level_native_window,", patch)
        self.assertIn("/*parent=*/top_level_widget ? top_level_widget->GetNativeView()", patch)
        self.assertIn(": gfx::NativeView()));", patch)

    def test_lifecycle_disables_fedcm_alongside_https_first_dialog_ui(self):
        self.assertIn(
            'arguments.push_back("--disable-features=HttpsFirstDialogUi,FedCm");',
            LIFECYCLE.read_text(),
        )
        self.assertIn(
            '"--disable-features=HttpsFirstDialogUi,FedCm"',
            LIFECYCLE_TEST.read_text(),
        )

    def test_manifest_lists_exact_patch_digest(self):
        manifest = json.loads(MANIFEST.read_text())
        relative = str(PATCH.relative_to(ROOT))
        matching = [entry for entry in manifest["patches"] if entry["file"] == relative]
        self.assertEqual(len(matching), 1)
        self.assertEqual(
            matching[0]["sha256"],
            hashlib.sha256(PATCH.read_bytes()).hexdigest(),
        )


if __name__ == "__main__":
    unittest.main()
