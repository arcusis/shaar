# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Chromium's own hidden window must not lay out a page while its tab is selected."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
HANDLERS = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/windows_tabs/shaar_windows_tabs_handlers.cc"


class PageSizeWhileSelectedTests(unittest.TestCase):
    def test_the_guard_covers_the_selection_and_the_way_back(self):
        body = HANDLERS.read_text().split("shaar_error_code HandleWindowActivateTab(", 1)[1].split("\n}\n", 1)[0]
        guard = body.index("\n  shaar::windows_tabs::ScopedPageSize page_size(call->scoped_browser);")
        select = body.index("ActivateTabAt(index)")
        back = body.index("\n  shaar::windows_tabs::ActivatePageHost(")
        self.assertLess(guard, select)
        self.assertLess(select, back)


if __name__ == "__main__":
    unittest.main()
