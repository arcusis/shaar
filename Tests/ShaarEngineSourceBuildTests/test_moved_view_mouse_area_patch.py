# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page that moves while it stays visible goes on getting mouse moves (#4093)."""

from pathlib import Path
import hashlib
import json
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = "ThirdParty/ChromiumEngine/patches/0204-shaar-mouse-area-of-a-moved-view.patch"


class MovedViewMouseAreaPatchTests(unittest.TestCase):
    def test_patch_is_listed_with_its_digest(self):
        patches = json.loads((ENGINE / "source-build.json").read_text())["patches"]
        digests = {entry["file"]: entry["sha256"] for entry in patches}
        self.assertEqual(digests[PATCH], hashlib.sha256((ROOT / PATCH).read_bytes()).hexdigest())

    def test_a_new_place_renews_the_area(self):
        added = [line[1:] for line in (ROOT / PATCH).read_text().splitlines() if line.startswith("+")]
        moved = added[added.index("- (void)viewDidMoveToWindow {"):]
        self.assertIn("  if (self.window && !self.hiddenOrHasHiddenAncestor) {", moved)
        self.assertIn("    [self renewTracking];", moved)


if __name__ == "__main__":
    unittest.main()
