# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Pin the developer-only heap profiler commands and their snapshot assembly."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
DEVTOOLS = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools.cc"
HEADER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"


class HeapProfilerPatchTests(unittest.TestCase):
    def test_heap_commands_are_developer_only_and_assemble_chunks(self):
        source = DEVTOOLS.read_text()
        self.assertIn('"HeapProfiler.takeHeapSnapshot", false, true}', source)
        self.assertIn('"HeapProfiler.startTrackingHeapObjects", false, true}', source)
        self.assertIn('"HeapProfiler.stopTrackingHeapObjects", false, true}', source)
        self.assertIn("HeapProfiler.addHeapSnapshotChunk", source)
        self.assertIn("heap snapshot is empty", source)
        header = HEADER.read_text()
        self.assertIn("SHAAR_DEVTOOLS_HEAP_PROFILER_TAKE_HEAP_SNAPSHOT = 77", header)
        self.assertIn("SHAAR_DEVTOOLS_HEAP_PROFILER_STOP_TRACKING_HEAP_OBJECTS = 79", header)
        self.assertNotIn("SHAAR_DEVTOOLS_HEAP_PROFILER_TAKE_HEAP_SNAPSHOT = 72", header)


if __name__ == "__main__":
    unittest.main()
