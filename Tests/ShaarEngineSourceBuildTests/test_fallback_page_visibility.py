# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Fallback page selection must mirror the owning native window state."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar"
WINDOWS_TABS = LAYER / "windows_tabs"


class FallbackPageVisibilityTests(unittest.TestCase):
    def test_selection_maps_window_visibility_into_web_contents(self):
        source = (WINDOWS_TABS / "shaar_page_view_binding.mm").read_text()
        self.assertIn("selected->GetNativeView().GetNativeNSView().window", source)
        self.assertIn("WindowVisibility::DecideOnce(window)", source)

    def test_only_the_page_visibility_owner_writes_for_presented_pages(self):
        writes = ("UpdateWebContentsVisibility(", "->WasHidden(", "->WasShown(", "->WasOccluded(")
        writers = {
            path.name
            for path in LAYER.rglob("*")
            if path.suffix in (".cc", ".mm") and "unittest" not in path.name
            and any(write in path.read_text() for write in writes)
        }
        self.assertEqual(writers, {
            "shaar_page_visibility.mm",
            # Pages that Shaar does not present.
            "shaar_devtools.cc", "shaar_extension_views.mm", "shaar_page_view_binding.mm",
        })

    def test_native_regression_covers_hidden_visible_occluded_and_minimized(self):
        source = (WINDOWS_TABS / "shaar_page_view_host_unittest.mm").read_text()
        self.assertIn("FallbackSelectionTracksOwningWindowVisibility", source)
        self.assertIn("void OnVisibilityChanged(content::Visibility visibility) override", source)
        self.assertIn("changes.push_back(visibility);", source)
        fallback = source.split("FallbackSelectionDeliversOnlyRealVisibilityChanges", 1)[1].split("\n}", 1)[0]
        self.assertIn("EXPECT_TRUE(observer.changes.empty());", fallback)
        self.assertEqual(fallback.count("ShowSelectedWebContents(nullptr, web_contents());"), 3)
        self.assertEqual(fallback.count("testing::ElementsAre(content::Visibility::VISIBLE)"), 2)
        host = source.split("HostTracksWindowOcclusionWithoutOrderingIt", 1)[1].split("\n}", 1)[0]
        self.assertIn(
            "testing::ElementsAre(content::Visibility::VISIBLE, content::Visibility::OCCLUDED, "
            "content::Visibility::HIDDEN)", " ".join(host.split()))


if __name__ == "__main__":
    unittest.main()
