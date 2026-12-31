# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""CPU accounting for the floating video comparison."""

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import floating_video_cpu as cpu


class VideoCPUTests(unittest.TestCase):
    def test_process_groups(self):
        rows = """10 0:10.11 /Applications/Shaar.app/Main
11 0:02.22 /Applications/Shaar.app/Helper --type=gpu-process
12 0:03.00 /Applications/Shaar.app/Helper --type=renderer
13 0:01.00 /Applications/Shaar.app/Helper --type=renderer
14 0:03.00 /Other --type=renderer"""
        sample = cpu.process_times(rows, 10, "/Applications/Shaar.app")
        self.assertEqual(sample["renderer"], {12: 3, 13: 1})
        self.assertEqual(sample["browser"], {10: 10.11})
        self.assertEqual(sample["gpu"], {11: 2.22})

    def test_core_percent(self):
        first = {"gpu": {7: 1.5}}
        self.assertEqual(cpu.usage(first, {"gpu": {7: 2.5}}, 20)["gpu"],
                         {"seconds": 1, "core_percent": 5})
        with self.assertRaises(cpu.BrowserError):
            cpu.usage(first, {"gpu": {8: 3}}, 20)

    def test_tucked(self):
        for x in (-292, 996):
            self.assertTrue(cpu.tucked({"x": x, "width": 320}, 1024))
        self.assertFalse(cpu.tucked({"x": 700, "width": 320}, 1024))

    def test_retiring_spare_renderer_keeps_last_observed_cpu(self):
        first = {"renderer": {1: 1.0, 2: 0.1}}
        last = {"renderer": {1: 2.0}}
        self.assertEqual(cpu.usage(first, last, 20)["renderer"]["seconds"], 1.0)
