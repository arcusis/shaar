# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Patch 0192 fixes macOS Finder drop handling in Chromium 157 / Shaar (#3992).

Three engine-side defects in the macOS drop path:
1. ungoogled-chromium's fix-building-without-safebrowsing.patch replaces
   HandleOnPerformingDrop with a raw pass-through that omits both
   drop_data.document_is_handling_drag = true and HandleDragEnded().
2. WebDragBookmarkHandlerMac::OnDrop() calls browser->GetWindow()->Show() on
   Chromium's hidden BrowserNativeWidgetWindow under --shaar-embedder instead
   of activating the page's visible host NSWindow.
3. WebDragDest::dropHitTestDidCompleteForView:/finishDropWithData: invoked
   _delegate->OnDrop() before dispatching DragTargetDrop and before resetting
   cached drop data.
"""

import hashlib
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = ENGINE / "patches/0192-shaar-finder-drop-handling.patch"
LAYER = ENGINE / "layer"
LAYER_TEST = "chrome/browser/shaar/windows_tabs/shaar_finder_drop_unittest.mm"
VIEW_DELEGATE = (
    "chrome/browser/ui/views/tab_contents/chrome_web_contents_view_delegate_views_mac.mm"
)
BOOKMARK_HANDLER = "chrome/browser/ui/cocoa/tab_contents/web_drag_bookmark_handler_mac.mm"
WEB_DRAG_DEST = "content/browser/web_contents/web_drag_dest_mac.mm"


def section(patch_text, path):
    text = patch_text[patch_text.index(f"diff --git a/{path}"):]
    following = text.find("diff --git ", 1)
    return text if following == -1 else text[:following]


def added(patch_text, path):
    return "\n".join(
        line[1:] for line in section(patch_text, path).splitlines()
        if line.startswith("+") and not line.startswith("+++")
    )


class FinderDropHandlingPatchTests(unittest.TestCase):
    def setUp(self):
        self.patch = PATCH.read_text()

    def test_on_performing_drop_restores_document_is_handling_drag_and_drag_end(self):
        delegate_added = added(self.patch, VIEW_DELEGATE)
        self.assertIn('#include "content/public/browser/web_contents_delegate.h"', delegate_added)
        self.assertIn("web_contents_->GetDelegate()->HandleDragEnded();", delegate_added)
        self.assertIn("resolved_drop_data.document_is_handling_drag = true;", delegate_added)
        self.assertIn("std::move(callback).Run(std::move(resolved_drop_data));", delegate_added)

    def test_bookmark_handler_focuses_only_visible_host_window_in_shaar(self):
        handler_added = added(self.patch, BOOKMARK_HANDLER)
        self.assertIn('HasSwitch("shaar-embedder")', handler_added)
        self.assertIn("web_contents_->GetNativeView().GetNativeNSView()", handler_added)
        self.assertIn("host_window.isVisible", handler_added)
        self.assertIn("!host_window.isMiniaturized", handler_added)
        self.assertIn("[host_window makeKeyAndOrderFront:nil];", handler_added)

    def test_web_drag_dest_resets_state_and_queues_drop_before_on_drop(self):
        dest_section = section(self.patch, WEB_DRAG_DEST)
        self.assertLess(
            dest_section.index("+    _dropDataUnfiltered.reset();\n+    _dropDataFiltered.reset();"),
            dest_section.index("webContentsViewDelegate->OnPerformingDrop("),
        )
        finish_hunk = dest_section.split("- (void)finishDropWithData:", 1)[1]
        self.assertLess(
            finish_hunk.index("context.target_rwh->DragTargetDrop("),
            finish_hunk.index("+    if (_delegate) {\n+      _delegate->OnDrop();"),
        )

    def test_manifest_and_build_gn_pin_patch_and_layer_unit_test(self):
        manifest = json.loads((ENGINE / "source-build.json").read_text())
        patches = {entry["file"]: entry["sha256"] for entry in manifest["patches"]}
        self.assertEqual(
            patches[str(PATCH.relative_to(ROOT))],
            hashlib.sha256(PATCH.read_bytes()).hexdigest(),
        )
        layer_files = manifest["layer"]["files"]
        self.assertEqual(
            layer_files[LAYER_TEST],
            hashlib.sha256((LAYER / LAYER_TEST).read_bytes()).hexdigest(),
        )
        digest = hashlib.sha256()
        for name, expected in sorted(layer_files.items()):
            self.assertEqual(hashlib.sha256((LAYER / name).read_bytes()).hexdigest(), expected)
            digest.update(name.encode() + b"\0" + expected.encode() + b"\n")
        self.assertEqual(manifest["layer"]["sha256"], digest.hexdigest())

        build = (LAYER / "chrome/browser/shaar/BUILD.gn").read_text()
        layer_tests = build.split('test("shaar_layer_unittests")', 1)[1].split("\n}\n", 1)[0]
        self.assertIn('"windows_tabs/shaar_finder_drop_unittest.mm"', layer_tests)


if __name__ == "__main__":
    unittest.main()
