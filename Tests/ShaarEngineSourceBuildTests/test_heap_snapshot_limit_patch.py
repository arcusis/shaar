# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Pin the 64MB heap snapshot cap."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools.cc"


class HeapSnapshotLimitPatchTests(unittest.TestCase):
    def test_cap_is_64mb(self):
        source = SOURCE.read_text()
        self.assertIn("kMaxHeapSnapshotBytes = 64 * 1024 * 1024", source)
        self.assertIn("chunk->size() > kMaxHeapSnapshotBytes", source)
        self.assertIn("heap_snapshot_chunks_.size() > kMaxHeapSnapshotBytes - chunk->size()", source)


if __name__ == "__main__":
    unittest.main()
