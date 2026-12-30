# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""An update keeps the key of earlier versions, although Shaar names its own data directory.

Chromium 159 gives browsers with --user-data-dir another key. The window test large_upgrade shows the effect:
without the patch every sign-in and every protected setting is gone after the update.
"""

import hashlib
import json
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
NAME = "ThirdParty/ChromiumEngine/patches/0231-shaar-key-of-its-own-data-directory.patch"


class DataDirectoryKeyPatchTests(unittest.TestCase):
    def test_the_patch_is_listed_with_its_digest(self):
        manifest = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())
        digests = {entry["file"]: entry["sha256"] for entry in manifest["patches"]}
        self.assertEqual(digests[NAME], hashlib.sha256((ROOT / NAME).read_bytes()).hexdigest())

    def test_shaar_is_asked_before_the_rule_for_other_data_directories(self):
        patch = (ROOT / NAME).read_text()
        self.assertLess(patch.index('HasSwitch("shaar-embedder") ||'),
                        patch.index("features::kKeychainKeyProviderUserDataDirProtection"))


if __name__ == "__main__":
    unittest.main()
