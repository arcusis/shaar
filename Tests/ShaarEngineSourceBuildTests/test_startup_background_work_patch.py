# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Background work waits for the first page, although Chromium opens no window itself."""

import hashlib
import json
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
NAME = "ThirdParty/ChromiumEngine/patches/0232-shaar-background-work-after-the-first-page.patch"


class StartupBackgroundWorkPatchTests(unittest.TestCase):
    def test_the_patch_is_listed_with_its_digest(self):
        manifest = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())
        digests = {entry["file"]: entry["sha256"] for entry in manifest["patches"]}
        self.assertEqual(digests[NAME], hashlib.sha256((ROOT / NAME).read_bytes()).hexdigest())

    def test_shaar_is_asked_before_the_switch_for_no_window(self):
        patch = (ROOT / NAME).read_text()
        self.assertLess(patch.index('+  if (command_line.HasSwitch("shaar-embedder")) {'),
                        patch.index("HasSwitch(switches::kNoStartupWindow)"))


if __name__ == "__main__":
    unittest.main()
