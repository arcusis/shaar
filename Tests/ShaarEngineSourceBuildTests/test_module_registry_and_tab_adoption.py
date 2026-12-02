# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Guard ReplyRelay ownership, zero-DOM submit validation, and private popup adoption."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar"
REGISTRY_CC = LAYER / "lifecycle/shaar_module_registry.cc"
LIFECYCLE_CC = LAYER / "windows_tabs/shaar_windows_tabs_lifecycle.cc"


class ModuleRegistryAndTabAdoptionTests(unittest.TestCase):
    def test_submit_avoids_double_json_parse_and_raw_relay_delete(self):
        source = REGISTRY_CC.read_text(encoding="utf-8")
        self.assertNotIn("base::JSONReader::Read", source)
        self.assertIn("ValidateArgsEnvelope(json)", source)
        self.assertNotIn("new ReplyRelay", source)
        self.assertNotIn("delete relay", source)
        self.assertIn("RegisterRelay(", source)
        self.assertIn("TakeRelay(relay_token)", source)
        self.assertIn("void DrainPendingRequests(shaar_engine* engine)", source)

    def test_shutdown_drains_pending_requests(self):
        lifecycle = LIFECYCLE_CC.read_text(encoding="utf-8")
        self.assertIn("shaar::lifecycle::DrainPendingRequests(nullptr);", lifecycle)

    def test_private_popup_adoption_stays_in_owning_private_session(self):
        lifecycle = LIFECYCLE_CC.read_text(encoding="utf-8")
        adopt_start = lifecycle.index("bool AdoptPageWebContents(")
        adopt_end = lifecycle.index("}  // namespace shaar::windows_tabs", adopt_start)
        adopt_body = lifecycle[adopt_start:adopt_end]

        self.assertIn("SHAAR_WINDOW_PRIVATE", adopt_body)
        self.assertIn("private_sessions->Resolve(", adopt_body)
        self.assertIn("(*contents)->GetBrowserContext() != otr", adopt_body)
        self.assertIn("handle->private_session = opener->private_session;", adopt_body)
        self.assertIn("handle->session_id = opener->session_id;", adopt_body)
        self.assertIn("{adopted->session_id.data(), adopted->session_id.size()}", adopt_body)

    def test_engine_created_tab_prefers_actual_opener_then_active_tab(self):
        lifecycle = LIFECYCLE_CC.read_text(encoding="utf-8")
        adopt_start = lifecycle.index(
            "void AdoptEngineCreatedTab(Browser* browser, content::WebContents* contents) {"
        )
        adopt_end = lifecycle.index("void RegisterEngineRequestedWindowHandler() {", adopt_start)
        adopt_body = lifecycle[adopt_start:adopt_end]

        self.assertIn("content::WebContents::FromRenderFrameHost(contents->GetOpener())", adopt_body)
        self.assertIn("browser->GetTabStripModel()->GetActiveWebContents()", adopt_body)
        self.assertIn("same_window_opener", adopt_body)


if __name__ == "__main__":
    unittest.main()
