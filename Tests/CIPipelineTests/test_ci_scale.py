# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Exercise the scale gate with both complete and damaged Swift benchmark logs."""

import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))

import ci_scale


class ScaleReportTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)
        self.summary = self.directory / "summary"
        self.metrics = self.directory / "metrics.json"
        self.lines = [
            f"SIDEBAR tabs=10000 {name}: lists={lists} rows={rows if rows is not None else 500} ms=1.5"
            for name, (lists, rows) in ci_scale.WORK_LIMITS.items()
        ] + [
            f"COMMAND_SEARCH_BENCHMARK tabs={tabs} query={query} warmup=20 batches=9 "
            "iterations=40 median_batch_ms=3.25"
            for tabs in (300, 2400) for query in ("empty", "late")
        ]

    def report(self, lines):
        (self.directory / "benchmarks.log").write_text("Test run started.\n" + "\n".join(lines) + "\n")
        with patch.dict(os.environ, GITHUB_STEP_SUMMARY=str(self.summary)):
            ci_scale.report_benchmarks(self.directory)

    def test_times_are_reported_without_a_wall_clock_threshold(self):
        self.summary.write_text("Toolchain\n")
        self.report([line.replace("ms=1.5", "ms=1.5e6") for line in self.lines])
        metrics = json.loads(self.metrics.read_text())
        self.assertEqual(len(metrics["sidebar"]), 16)
        self.assertEqual(metrics["sidebar"][0]["ms"], 1500000)
        self.assertEqual(len(metrics["command_search"]), 4)
        self.assertEqual(metrics["command_search"][-1], dict(
            tabs=2400, query="late", warmup=20, batches=9, iterations=40, median_batch_ms=3.25))
        self.assertEqual(metrics["regressions"], [])
        summary = self.summary.read_text()
        self.assertTrue(summary.startswith("Toolchain\n"))
        self.assertIn("| title of a visible tab | 1 | 1 | 1500000.000 |", summary)
        self.assertIn("| 2400 | late | 40 | 3.250 |", summary)

    def test_selection_can_reveal_more_rows_but_must_only_rebuild_one_list(self):
        for rows in (2, 13, 30):
            lines = [f"SIDEBAR tabs=10000 select: lists=1 rows={rows} ms=1.5" if " select:" in line
                     else line for line in self.lines]
            self.report(lines)
        with self.assertRaisesRegex(ValueError, "select: lists=2 exceeds 1"):
            self.report([line.replace("select: lists=1", "select: lists=2") for line in lines])

    def test_extra_list_or_row_fails_after_both_reports_are_written(self):
        for field in ("lists", "rows"):
            with self.subTest(field=field):
                lines = [line.replace(f"{field}=0", f"{field}=1") if "title in another Space:" in line
                         else line for line in self.lines]
                with self.assertRaisesRegex(ValueError, f"{field}=1 exceeds 0"):
                    self.report(lines)
                metrics = json.loads(self.metrics.read_text())
                self.assertIn(f"{field}=1 exceeds 0", metrics["regressions"][0])
                self.assertIn(metrics["regressions"][0], self.summary.read_text())

    def test_requires_a_complete_unique_run_for_the_expected_workloads(self):
        text = "\n".join(self.lines)
        for damaged in ("", "\n".join(self.lines[1:]), "\n".join(self.lines[:-1]),
                        text + "\n" + self.lines[0], text + "\n" + self.lines[-1],
                        text.replace("10000", "1000"), text.replace("2400", "300"),
                        text.replace("rows=0", "rows=?"), text.replace("3.25", "nan"),
                        text.replace("1.5", "-1")):
            with self.assertRaises(ValueError):
                ci_scale.parse_benchmarks(damaged)

    def test_evidence_and_summary_reject_symlinks(self):
        other = self.directory / "other"
        other.write_text("unchanged")
        for output in (self.metrics, self.summary):
            output.symlink_to(other)
            with self.assertRaisesRegex(ValueError, "symlink"):
                self.report(self.lines)
            self.assertEqual(other.read_text(), "unchanged")
            output.unlink()


if __name__ == "__main__":
    unittest.main()
