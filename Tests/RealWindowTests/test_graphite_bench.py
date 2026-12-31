# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Graphite benchmark controls, without launching a browser."""

from pathlib import Path
import sys
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import a1_graphite_ab_bench as bench


class GraphiteTests(unittest.TestCase):
    def test_order(self):
        self.assertEqual(list(bench.pairs()), [(1, True), (1, False), (2, False),
                                               (2, True), (3, True), (3, False)])

    def test_address_entry(self):
        browser, tool = Mock(), Mock()
        tool.ask.return_value = [{"id": "normal", "url": bench.SPEEDOMETER_URL}]
        tool.value.return_value = True
        self.assertEqual(bench.foreground(browser, tool, bench.SPEEDOMETER_URL), "normal")
        browser.enter_address.assert_called_once_with(bench.SPEEDOMETER_URL)
        tool.ask.assert_called_once_with("tab", "list")

    def test_short_motionmark(self):
        tool = Mock()
        tool.value.side_effect = [True, True, "12.30 @ 60fps"]
        self.assertEqual(bench.run_motionmark(tool, "normal"), {"score": 12.3})
        self.assertIn('"test-interval"] = 10', tool.value.call_args_list[1].args[1])

    def test_score_saved_before_final_gpu_sample(self):
        case = Mock()
        case.browser.app = Path("fixture")
        case.name = "speedometer"
        with patch.object(bench, "gpu_helper_stats", side_effect=[{"rss_mib": 5, "graphite_flag": True},
                                                                  bench.BrowserError("gone")]), \
                patch.object(bench, "foreground", return_value="tab"):
            rows = []
            bench.measure(case, True, 1, "url", lambda *_: {"score": 42}, rows)
        self.assertEqual(rows[0]["score"], 42)
        case.save.assert_any_call("result.json", {"score": 42})
        case.check.assert_any_call("GPU after", False, "gone")

    def test_scroll_requires_video(self):
        tool = Mock()
        tool.value.return_value = {"frames": 120, "late": 0, "videoFrames": 0, "scroll": 300}
        with self.assertRaises(bench.BrowserError):
            bench.run_scroll(tool, "tab")

    def test_late_report(self):
        windows = [(10, "on"), (30, "off")]
        self.assertEqual(bench.case_at(windows, 29), "on")
        self.assertEqual(bench.case_at(windows, 30), "off")
        self.assertIsNone(bench.case_at(windows, 9))
