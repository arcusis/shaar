# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0010-shaar-devtools-window.patch"


class DevToolsOpenInNewTabInitiatorPatchTests(unittest.TestCase):
    def test_devtools_window_open_in_new_tab_preserves_initiator_params(self):
        patch = PATCH.read_text()
        # Must not short-circuit DevToolsWindow::OpenInNewTab before Chromium builds OpenURLParams.
        self.assertNotIn(
            """   if (!content::ChildProcessSecurityPolicy::GetInstance()->CanRequestURL(
           child_id, fixed_url)) {
     fixed_url = GURL(url::kAboutBlankURL);
   }
+  if (base::CommandLine::ForCurrentProcess()->HasSwitch("shaar-embedder")) {""",
            patch,
        )
        # Fallback when inspected_web_contents is absent or OpenURL returns null must still guard
        # shaar-embedder so ScopedTabbedBrowserDisplayer never creates a Chrome window.
        fallback_guard = (
            '+    if (base::CommandLine::ForCurrentProcess()->HasSwitch("shaar-embedder")) {\n'
            '+      shaar::windows_tabs::RouteDevToolsOpenURL(inspected_web_contents,\n'
            '+                                                profile_, fixed_url);\n'
            '+      return;\n'
            '+    }'
        )
        fallback_comment = (
            "// Either there is no inspected WebContents, or its delegate did not handle"
        )
        self.assertIn(fallback_guard, patch)
        self.assertIn(fallback_comment, patch)
        self.assertLess(patch.index(fallback_guard), patch.index(fallback_comment))

    def test_devtools_ui_bindings_open_in_new_tab_preserves_initiator_id(self):
        patch = PATCH.read_text()
        # DevToolsUIBindings::OpenInNewTab must always forward initiator_id to delegate_->OpenInNewTab.
        self.assertNotIn(
            "+      shaar::windows_tabs::RouteDevToolsOpenURL(web_contents_, profile_, gurl))",
            patch,
        )
        # DefaultBindingsDelegate::OpenInNewTab must let browser->OpenURL(params, ...) run with
        # opaque initiator_origin, falling back to RouteDevToolsOpenURL only when !browser.
        self.assertNotIn(
            """ void DefaultBindingsDelegate::OpenInNewTab(
     const std::string& url,
     const std::optional<std::string>& initiator_id) {
+  if (base::CommandLine::ForCurrentProcess()->HasSwitch("shaar-embedder")) {""",
            patch,
        )
        self.assertIn(
            '   if (browser) {\n'
            '     browser->OpenURL(params, /*navigation_handle_callback=*/{});\n'
            '+  } else if (base::CommandLine::ForCurrentProcess()->HasSwitch(\n'
            '+                 "shaar-embedder")) {',
            patch,
        )


if __name__ == "__main__":
    unittest.main()
