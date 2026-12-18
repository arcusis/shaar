# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Pin the iCloud Keychain window fallback and the engine team id."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0063-shaar-icloud-passkey-window.patch"
BRANDING = ROOT / "ThirdParty/ChromiumEngine/patches/0007-shaar-branding.patch"


class PasskeyWindowPatchTests(unittest.TestCase):
    def test_hosting_window_is_used_when_the_page_has_no_widget(self):
        source = PATCH.read_text()
        self.assertIn("web_contents->GetTopLevelNativeWindow()", source)
        self.assertIn("discovery_factory->set_nswindow(hosting)", source)
        self.assertIn("Shaar reparents the page", source)
        self.assertIn("return;", source)
        self.assertNotIn("IsICloudDriveEnabled", source)
        self.assertNotIn("credentials.get", source)

    def test_branding_patch_sets_the_engine_team_id(self):
        self.assertIn("-MAC_TEAM_ID=\n+MAC_TEAM_ID=F9Z784RA6D\n", BRANDING.read_text())


if __name__ == "__main__":
    unittest.main()
