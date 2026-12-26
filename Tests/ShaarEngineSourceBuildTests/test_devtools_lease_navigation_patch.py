# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep the Chromium 157 navigation callback's complete type available."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools_panel.cc"


class DevToolsLeaseNavigationPatchTests(unittest.TestCase):
    def test_navigation_callback_has_complete_type(self):
        source = SOURCE.read_text()
        self.assertIn('#include "content/public/browser/navigation_handle.h"', source)
        self.assertIn("void DidFinishNavigation(content::NavigationHandle* navigation) override", source)
        self.assertIn("navigation->HasCommitted()", source)

    def test_navigation_source_includes_response_headers(self):
        self.assertIn('#include "net/http/http_response_headers.h"', SOURCE.read_text())


if __name__ == "__main__":
    unittest.main()
