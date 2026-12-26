# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Pin the Chromium chooser handoff used by the native device chooser."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar"
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0069-shaar-device-chooser.patch"


class DeviceChooserPatchTests(unittest.TestCase):
    def test_usb_controller_is_hooked_into_shaar_chooser(self):
        source = PATCH.read_text()
        self.assertIn("UsbChooserController::UsbChooserController", source)
        self.assertIn('SetShaarTransport("usb")', source)
        self.assertIn('HasSwitch("shaar-embedder")', source)
        self.assertIn(
            "return shaar::chooser::ShowDeviceChooser(owner, std::move(controller));", source)

    def test_chooser_validates_opaque_options_and_tracks_the_owner(self):
        source = (LAYER / "chooser/shaar_device_chooser.cc").read_text()
        self.assertIn('"deviceChooserRequested"', source)
        self.assertIn('"deviceChooserUpdated"', source)
        self.assertIn('"deviceChooserDismissed"', source)
        self.assertIn(
            '!Publish("deviceChooserUpdated"))\n      RequestFinish(/*cancel=*/true);', source)
        self.assertIn("shaar_device_chooser_register", source)
        self.assertIn("base::UnguessableToken::Create().ToString()", source)
        self.assertNotIn("NextID()", source)
        self.assertIn('option.Set("optionId", option_id)', source)
        self.assertIn("shown_options_.clear()", source)
        self.assertIn("shown_options_.find(option_id)", source)
        self.assertNotIn('option.Set("index"', source)
        self.assertIn("public content::WebContentsObserver", source)
        self.assertIn("void WebContentsDestroyed() override", source)
        self.assertIn("void DidFinishNavigation(content::NavigationHandle* navigation)", source)
        self.assertIn("frame->GetGlobalId() == frame_id_", source)
        self.assertIn(
            "shown->second >= std::min(controller_->NumOptions(), kMaximumOptions)", source)

    def test_chooser_rejects_indices_and_invalid_ids(self):
        source = (LAYER / "chooser/shaar_device_chooser_unittest.cc").read_text()
        self.assertIn("ShaarDeviceChooserTest", source)
        self.assertIn('index_only.Set("index", 0)', source)
        self.assertIn('bad_option.Set("optionId", "not an id")', source)
        self.assertNotIn("optionID", source)


if __name__ == "__main__":
    unittest.main()
