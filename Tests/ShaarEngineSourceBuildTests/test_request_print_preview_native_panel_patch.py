# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep renderer-initiated webnode print requests on the native print panel."""

import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
PATCH = (
    ROOT
    / "ThirdParty/ChromiumEngine/patches/0189-shaar-request-print-preview-native-panel.patch"
)
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"


class RequestPrintPreviewNativePanelPatchTests(unittest.TestCase):
    def test_webnode_request_routes_to_native_panel_and_clears_callback(self):
        patch = PATCH.read_text()
        self.assertIn("void PrintViewManager::PrintPreviewDone()", patch)
        self.assertIn("+  on_print_dialog_shown_callback_.Reset();", patch)
        self.assertIn("OnRequestPrintPreviewCallback", patch)
        self.assertIn('HasSwitch("shaar-embedder")', patch)
        self.assertIn("if (print_preview_state_ != NOT_PREVIEWING ||", patch)
        self.assertIn("is_switching_to_system_dialog_ || on_print_dialog_shown_callback_", patch)
        self.assertIn("GetPrintRenderFrame(render_frame_host);", patch)
        self.assertIn("PrintPreviewForWebNode(render_frame_host);", patch)
        self.assertIn(
            "PrintForSystemDialogNow(base::BindOnce(\n"
            "+            &PrintViewManager::PrintPreviewDone, weak_factory_.GetWeakPtr()))",
            patch,
        )
        self.assertIn("ShaarEmbedderWebNodeRequestPrintUsesNativePanel", patch)
        self.assertIn('AppendChild("pdf_child")', patch)
        self.assertIn("print_preview_rfh() ? print_preview_rfh()", patch)

    def test_fullscreen_exit_and_failure_cleanup_preserve_lifecycle_order(self):
        patch = PATCH.read_text()
        route = patch.split("OnRequestPrintPreviewCallback(", 1)[1]
        self.assertLess(
            route.index("web_contents()->ExitFullscreen(true);"),
            route.index("PrintPreviewForWebNode(render_frame_host);"),
        )
        self.assertLess(
            route.index("render_frame_host = content::RenderFrameHost::FromID(rfh_id);"),
            route.index("GetPrintRenderFrame(render_frame_host);"),
        )
        failure = route.split("if (!PrintForSystemDialogNow(", 1)[1]
        failure = failure.split("\n+    return;", 1)[0]
        self.assertLess(
            failure.index("if (!weak_this)"),
            failure.index("on_print_dialog_shown_callback_.Reset();"),
        )
        self.assertLess(
            failure.index("on_print_dialog_shown_callback_.Reset();"),
            failure.index("is_switching_to_system_dialog_ = false;"),
        )
        self.assertLess(
            failure.index("is_switching_to_system_dialog_ = false;"),
            failure.index("OnPrintPreviewRequestRejected(rfh_id);"),
        )

    def test_patch_applies_after_existing_print_patches(self):
        entries = json.loads(MANIFEST.read_text())["patches"]
        names = [entry["file"] for entry in entries]
        name = str(PATCH.relative_to(ROOT))
        for prior in (
            "ThirdParty/ChromiumEngine/patches/0120-shaar-print-view-manager.patch",
            "ThirdParty/ChromiumEngine/patches/0121-shaar-print-menu-native-panel.patch",
        ):
            with self.subTest(prior=prior):
                self.assertLess(names.index(prior), names.index(name))


if __name__ == "__main__":
    unittest.main()
