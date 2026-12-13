# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import hashlib
import json
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0164-shaar-detached-context-menu.patch"
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"


class DetachedContextMenuPatchTests(unittest.TestCase):
    def test_patch_resolves_browser_widget_or_parent_view_window(self):
        patch = PATCH.read_text()
        self.assertIn(
            "a/chrome/browser/ui/cocoa/renderer_context_menu/render_view_context_menu_mac_cocoa.mm",
            patch,
        )
        self.assertIn(
            '#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"',
            patch,
        )
        self.assertIn('#include "ui/base/base_window.h"', patch)
        self.assertIn("if (headless::IsHeadlessMode()) {", patch)
        self.assertIn("if (BrowserWindowInterface* browser = GetBrowser()) {", patch)
        self.assertIn("views::Widget::GetWidgetForNativeWindow(window->GetNativeWindow())", patch)
        self.assertIn("if (!widget && (!parent_view_ || ![parent_view_ window])) {", patch)
        self.assertIn("MenuControllerParamsForWidget(widget)", patch)
        self.assertIn("views::ElementTrackerViews::GetContextForWidget(widget)", patch)
        self.assertIn("ui::ElementContext()", patch)

    def test_native_menu_support_is_discoverable_before_first_callback(self):
        patch = PATCH.read_text()
        self.assertIn("@protocol ShaarPageMenuExtension <NSObject>", patch)
        self.assertIn("(void)@protocol(ShaarPageMenuExtension);", patch)

    def test_menu_extension_is_direct_scoped_and_bounded(self):
        patch = PATCH.read_text()
        self.assertIn("shaarExtendPageMenu:fromView:withContext:", patch)
        self.assertIn("view = view.superview", patch)
        self.assertNotIn("NSNotification", patch)
        self.assertNotIn("unfiltered_link_url", patch)
        self.assertIn("params.is_editable || params.is_subframe", patch)
        self.assertIn("params.has_image_contents", patch)
        self.assertIn("params.selection_text.size() <= 256 * 1024", patch)
        self.assertIn("params.link_text.size() <= 512", patch)
        self.assertIn("url.SchemeIsHTTPOrHTTPS()", patch)
        self.assertIn("url.spec().size() > 8192", patch)
        self.assertLess(
            patch.index("ExtendShaarPageMenu(menu_controller_.menu, parent_view_, params_)"),
            patch.index("+  ui::ShowContextMenu("),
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
