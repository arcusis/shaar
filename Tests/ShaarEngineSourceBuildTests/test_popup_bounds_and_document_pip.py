# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Popups keep the bounds a page asks for, and Document Picture-in-Picture is never a tab."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
LAYER = ENGINE / "layer/chrome/browser/shaar"


class PopupBoundsAndDocumentPictureInPictureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.patch = (ENGINE / "patches/0047-shaar-tab-adoption.patch").read_text()
        cls.tabs = (LAYER / "windows_tabs/shaar_windows_tabs_lifecycle.cc").read_text()

    def test_patch_hands_the_window_features_to_the_layer(self):
        call = self.patch.split("AdoptPageWebContents(", 1)[1].split("return nullptr;", 1)[0]
        self.assertIn("window_features", call)

    def test_adoption_sends_bounds_and_leaves_picture_in_picture_to_chromium(self):
        adopt = self.tabs.split("bool AdoptPageWebContents(", 1)[1]
        early = adopt.index("!IsTabDisposition(disposition)")
        self.assertLess(early, adopt.index("SHAAR_WINDOW_PRIVATE"))
        self.assertIn("PopupBounds(disposition, window_features)", adopt)

    def test_back_to_tab_asks_the_app_for_the_opener(self):
        activate = self.patch.split("window_->Activate();", 1)[1]
        self.assertIn("RequestPictureInPictureOpener(contents);", activate)
        request = self.tabs.split("void RequestPictureInPictureOpener(", 1)[1].split("\n}", 1)[0]
        self.assertIn("contents->HasPictureInPictureDocument()", request)
        bridge = (ROOT / "Sources/ChromiumBridge/ChromiumShaarBackend.mm").read_text()
        self.assertIn('payload.Set("kind", "activationRequested")', request)
        self.assertIn('[kind isEqualToString:@"activationRequested"]', bridge)

    def test_private_tab_asks_the_app_for_every_floating_window(self):
        request = self.tabs.split("void RequestPictureInPictureOpener(", 1)[1].split("\n}", 1)[0]
        self.assertIn("AsksForPictureInPictureOpener(opener->private_session != nullptr", request)
        self.assertLess(
            request.index("if (!opener)"), request.index("AsksForPictureInPictureOpener("))

    def test_engine_uses_the_standalone_document_window(self):
        lifecycle = (LAYER / "lifecycle/shaar_lifecycle.cc").read_text()
        self.assertIn('"DocumentPipStandaloneWindow"', lifecycle)

    def test_test_features_join_the_document_window_feature(self):
        switches = (LAYER / "lifecycle/shaar_lifecycle.cc").read_text()
        rejected = switches.index("for (const std::string& existing : arguments) {")
        self.assertLess(switches.index('if (name == "enable-features")'), rejected)
        self.assertIn("AppendTestingFeatures(arguments, features);", switches)
        test = (LAYER / "lifecycle/shaar_module_registry_unittest.cc").read_text()
        self.assertIn("TestFeaturesJoinTheEngineFeatures", test)

    def test_automatic_video_request_cannot_close_the_document(self):
        media = (LAYER / "media/shaar_media.cc").read_text()
        guard = media.index("operation == SHAAR_OP_MEDIA_ENTER_PIP &&")
        self.assertIn("GetChildWebContents()", media[guard:guard + 160])
        self.assertLess(guard, media.index("? SHAAR_MEDIA_PIP_ENTER : SHAAR_MEDIA_PIP_EXIT"))


if __name__ == "__main__":
    unittest.main()
