# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page in a tab without the local network opens no menu or panel, and takes neither pointer nor front."""

import hashlib
import json
import re
import unittest
from pathlib import Path

from test_agent_tab_mark_patch import MARK, PATCHES, added, file_change

ROOT = Path(__file__).resolve().parents[2]
PATCH = PATCHES / "0212-shaar-tabs-without-page-panels.patch"
PASSKEYS = "chrome/browser/chrome_content_browser_client.cc"
SUGGESTIONS = "chrome/browser/ui/autofill/chrome_autofill_client.cc"
WALLETS = "content/browser/digital_credentials/digital_identity_request_impl.cc"
SCREEN_COLOUR = "content/browser/eye_dropper_chooser_impl.cc"
LISTS = "content/browser/renderer_host/render_frame_host_impl.cc"
TAB = "content/browser/web_contents/web_contents_impl.cc"
SITE_SIGN_IN = "content/browser/webid/request_handler.cc"


class PagePanelTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.patch = PATCH.read_text()

    def part(self, path, function):
        """The change inside one function. Git names the function in the line that starts the part."""
        parts = re.split(r"^(?=@@ )", file_change(self.patch, path), flags=re.M)
        found = [part for part in parts if function in part.split("\n", 1)[0]]
        self.assertEqual(len(found), 1, f"{function} in {path}")
        return found[0]

    def test_the_patch_is_listed_with_its_digest_after_the_mark(self):
        patches = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())["patches"]
        listed = {Path(entry["file"]).name: entry["sha256"] for entry in patches}
        self.assertEqual(listed[PATCH.name], hashlib.sha256(PATCH.read_bytes()).hexdigest())
        names = list(listed)
        self.assertLess(names.index(MARK.name), names.index(PATCH.name))

    def test_only_these_places_change(self):
        files = [PASSKEYS, SUGGESTIONS, WALLETS, SCREEN_COLOUR, LISTS, TAB, SITE_SIGN_IN]
        files.extend(["content/browser/file_system_access/file_system_access_manager_impl.cc",
                      "content/browser/picture_in_picture/picture_in_picture_service_impl.cc"])
        self.assertCountEqual(re.findall(r"^diff --git a/(\S+)", self.patch, re.M), files)
        self.assertEqual(len(re.findall(r"\b(?:IsLocalNetworkRefused|IsRefused)\(", added(self.patch))), 13)

    def test_a_list_is_told_that_its_menu_did_not_open(self):
        """The same answer as in a hidden tab. Typed letters choose in the page and need no menu."""
        change = self.part(LISTS, "ShowPopupMenu(")
        self.assertRegex(change, r"\+  if \(delegate\(\)->GetVisibility\(\) != Visibility::VISIBLE \|\|\n"
                                 r"\+      IsLocalNetworkRefused\(WebContents::FromRenderFrameHost\(this\)\)\) \{\n")
        self.assertIn("     send_did_cancel(std::move(popup_client));\n     return;", change)

    def test_a_colour_or_date_field_gets_no_window(self):
        """Without a window the connection ends, and the field closes its panel itself."""
        change = self.part(TAB, "CreateNewPopupWidget(")
        self.assertRegex(change, r"\+  if \(visibility_ != Visibility::VISIBLE \|\| IsLocalNetworkRefused\(this\)\) \{\n"
                                 r"     // .*\n     return nullptr;\n")

    def test_a_field_shows_no_suggestions(self):
        change = self.part(SUGGESTIONS, "ShowAutofillSuggestionsImpl(")
        self.assertIn("+  if (shaar::local_network::IsRefused(web_contents())) {\n+    return;\n+  }\n", change)

    def test_no_colour_is_picked_from_the_screen(self):
        change = self.part(SCREEN_COLOUR, "EyeDropperChooserImpl::Choose(")
        self.assertRegex(change, r"\+  if \(!web_contents \|\| IsLocalNetworkRefused\(web_contents\)\) \{\n"
                                 r"     std::move\(callback\)\.Run\(/\*success=\*/false, /\*color=\*/0\);\n     return;")

    def test_the_pointer_stays_with_the_user(self):
        change = self.part(TAB, "RequestToLockPointer(")
        refusal = added(change).split("IsLocalNetworkRefused(this)", 1)[1]
        self.assertRegex(refusal, r"GotResponseToPointerLockRequest\(\n\s+blink::mojom::PointerLockResult::kUserRejected\);"
                                  r"\n\s+return;")

    def test_the_page_does_not_bring_itself_to_the_front(self):
        change = self.part(TAB, "GetRenderWidgetHostViewsInWebContentsTree(")
        self.assertIn('"WebContentsImpl::Activate"', change)
        self.assertIn("+  if (delegate_ && !IsLocalNetworkRefused(this)) {\n     delegate_->ActivateContents(this);", change)

    def test_sign_in_panels_are_answered_before_anything_is_shown(self):
        """Passkeys, sign-in with another site, and digital credentials, both reading and creating."""
        passkeys = self.part(PASSKEYS, "GetSensorDelegate()")
        self.assertRegex(passkeys, r"\+  if \(shaar::local_network::IsRefused\(\n(?:\+.*\n)+?\+    return nullptr;\n\+  \}\n"
                                   r"   return AuthenticatorRequestScheduler::CreateRequestDelegate\(")
        site = added(self.part(SITE_SIGN_IN, "RequestToken(")).split("IsLocalNetworkRefused(", 1)[1]
        self.assertIn("std::move(callback).Run(RequestTokenStatus::kError,", site)
        self.assertIn("return false;", site)
        for function in ("::Get(", "::Create("):
            wallet = self.part(WALLETS, function)
            self.assertIn("+  if (!render_frame_host().IsActive() || IsLocalNetworkRefused(web_contents) ||\n", wallet)
            self.assertIn("     CompleteRequestWithError(RequestStatusForMetrics::kErrorOther);", wallet)


if __name__ == "__main__":
    unittest.main()
