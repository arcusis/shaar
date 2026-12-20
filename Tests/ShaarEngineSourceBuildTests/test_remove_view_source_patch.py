# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Remove View Page Source and View Frame Source from Shaar context menus (issue #4076)."""

import hashlib
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"
PATCH_REL = "ThirdParty/ChromiumEngine/patches/0193-shaar-remove-view-source-context-menu.patch"
PATCH_PATH = ROOT / PATCH_REL


class RemoveViewSourcePatchTests(unittest.TestCase):
    def test_patch_is_registered_with_matching_sha256(self):
        spec = json.loads(MANIFEST.read_text())
        matches = [entry for entry in spec["patches"] if entry["file"] == PATCH_REL]
        self.assertEqual(len(matches), 1)
        digest = hashlib.sha256(PATCH_PATH.read_bytes()).hexdigest()
        self.assertEqual(matches[0]["sha256"], digest)

    def test_helper_gates_on_shaar_embedder_for_all_windows(self):
        patch = PATCH_PATH.read_text()
        self.assertIn(
            "+++ b/chrome/browser/renderer_context_menu/render_view_context_menu.cc",
            patch,
        )
        self.assertIn("+bool IsShaarEmbedder() {", patch)
        self.assertIn(
            '+  return base::CommandLine::ForCurrentProcess()->HasSwitch("shaar-embedder");',
            patch,
        )
        # Regular and private windows must be treated identically.
        self.assertNotIn("IsOffTheRecord", patch)
        self.assertNotIn("IsIncognito", patch)

    def test_append_developer_items_omits_page_and_frame_view_source(self):
        patch = PATCH_PATH.read_text()
        self.assertIn(
            "+  if (!IsShaarEmbedder() &&\n"
            "+      content_type_->SupportsGroup(ContextMenuContentType::ITEM_GROUP_PAGE)) {\n"
            "     menu_model_.AddItemWithStringId(IDC_VIEW_SOURCE,\n"
            "                                     IDS_CONTENT_CONTEXT_VIEWPAGESOURCE);",
            patch,
        )
        self.assertIn(
            "   if (content_type_->SupportsGroup(ContextMenuContentType::ITEM_GROUP_FRAME)) {\n"
            "-    menu_model_.AddItemWithStringId(IDC_CONTENT_CONTEXT_VIEWFRAMESOURCE,\n"
            "-                                    IDS_CONTENT_CONTEXT_VIEWFRAMESOURCE);\n"
            "+    if (!IsShaarEmbedder()) {\n"
            "+      menu_model_.AddItemWithStringId(IDC_CONTENT_CONTEXT_VIEWFRAMESOURCE,\n"
            "+                                      IDS_CONTENT_CONTEXT_VIEWFRAMESOURCE);\n"
            "+    }\n"
            "     bool should_add_reload_frame_item = true;",
            patch,
        )
        self.assertNotIn("IDC_CONTENT_CONTEXT_RELOADFRAME", patch)
        self.assertNotIn("IDC_CONTENT_CONTEXT_INSPECTELEMENT", patch)

    def test_command_enabling_and_execution_fail_closed_under_embedder(self):
        patch = PATCH_PATH.read_text()
        self.assertIn(
            "     case IDC_VIEW_SOURCE:\n"
            "     case IDC_CONTENT_CONTEXT_VIEWFRAMESOURCE:\n"
            "+      if (IsShaarEmbedder()) {\n"
            "+        break;\n"
            "+      }",
            patch,
        )
        self.assertIn(
            " bool RenderViewContextMenu::IsViewSourceEnabled() const {\n"
            "+  if (IsShaarEmbedder()) {\n"
            "+    return false;\n"
            "+  }",
            patch,
        )


if __name__ == "__main__":
    unittest.main()
