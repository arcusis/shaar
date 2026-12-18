# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep the Chromium 157 navigation callback's complete type available."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0049-shaar-devtools-lease-navigation.patch"
FOLLOWUP_PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0053-shaar-devtools-document-navigation.patch"


class DevToolsLeaseNavigationPatchTests(unittest.TestCase):
    def test_navigation_callback_has_complete_type(self):
        source = PATCH.read_text()
        self.assertIn('+#include "content/public/browser/navigation_handle.h"', source)
        self.assertIn("+  void DidFinishNavigation(content::NavigationHandle* navigation) override", source)
        self.assertIn("navigation->HasCommitted()", source)

    def test_followup_patch_accepts_navigation_header(self):
        source = FOLLOWUP_PATCH.read_text()
        self.assertIn(' #include "content/public/browser/navigation_handle.h"', source)
        self.assertIn('+#include "net/http/http_response_headers.h"', source)


if __name__ == "__main__":
    unittest.main()
