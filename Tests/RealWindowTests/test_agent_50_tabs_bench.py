# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from __future__ import annotations

from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))

import select_runs
from scenarios import agent_50_tabs_bench


class Agent50TabsBenchTests(unittest.TestCase):
    def _sample_rounds(self, count: int = 10) -> list[dict]:
        rounds = []
        for idx in range(count):
            a_base = 10.0 + idx * 0.1
            b_base = 4.0 + idx * 0.05
            a_metrics = {
                m: round(a_base * (10.0 if m.endswith("_ms") else 1.0), 3)
                for m in agent_50_tabs_bench.ALL_METRICS
            }
            b_metrics = {
                m: round(b_base * (10.0 if m.endswith("_ms") else 1.0), 3)
                for m in agent_50_tabs_bench.ALL_METRICS
            }
            rounds.append({
                "round": idx + 1,
                "order": list(agent_50_tabs_bench.round_order(idx)),
                "builds": {
                    "A": {"errors": 0, "wrong_tab_hits": 0, "metrics": a_metrics},
                    "B": {"errors": 0, "wrong_tab_hits": 0, "metrics": b_metrics},
                },
            })
        return rounds

    def test_round_order_alternates_ab_and_ba_across_ten_rounds(self):
        orders = [agent_50_tabs_bench.round_order(i) for i in range(10)]
        self.assertEqual(orders[0], ("A", "B"))
        self.assertEqual(orders[1], ("B", "A"))
        self.assertEqual(orders[2], ("A", "B"))
        self.assertEqual(orders[9], ("B", "A"))
        self.assertEqual(sum(1 for o in orders if o == ("A", "B")), 5)
        self.assertEqual(sum(1 for o in orders if o == ("B", "A")), 5)

    def test_summarize_samples_computes_median_mean_min_max_and_iqr(self):
        stats = agent_50_tabs_bench.summarize_samples([1.0, 2.0, 3.0, 4.0, 5.0])
        self.assertEqual(stats["n"], 5)
        self.assertEqual(stats["median"], 3.0)
        self.assertEqual(stats["mean"], 3.0)
        self.assertEqual(stats["min"], 1.0)
        self.assertEqual(stats["max"], 5.0)
        self.assertEqual(stats["q1"], 2.0)
        self.assertEqual(stats["q3"], 4.0)
        self.assertEqual(stats["iqr"], 2.0)

        empty = agent_50_tabs_bench.summarize_samples([])
        self.assertEqual(empty["n"], 0)
        self.assertIsNone(empty["median"])
        self.assertIsNone(empty["iqr"])

    def test_extract_tab_refs_validates_target_and_rejects_foreign_markers(self):
        valid_outline = (
            '- heading "Bench tab-07"\n'
            '- textbox "Note for tab-07" [e1]\n'
            '- button "Apply tab-07" [e2]\n'
        )
        input_ref, button_ref, mismatch = agent_50_tabs_bench.extract_tab_refs(valid_outline, "tab-07")
        self.assertEqual((input_ref, button_ref, mismatch), ("e1", "e2", None))

        wrong_tab_outline = (
            '- heading "Bench tab-08"\n'
            '- textbox "Note for tab-08" [e1]\n'
            '- button "Apply tab-08" [e2]\n'
        )
        _, _, mismatch = agent_50_tabs_bench.extract_tab_refs(wrong_tab_outline, "tab-07")
        self.assertIsNotNone(mismatch)
        self.assertIn("foreign tab markers", mismatch)

        missing_button = '- textbox "Note for tab-07" [e1]\n'
        _, _, mismatch = agent_50_tabs_bench.extract_tab_refs(missing_button, "tab-07")
        self.assertIsNotNone(mismatch)
        self.assertIn("missing refs", mismatch)

    def test_verify_tab_states_detects_wrong_tab_mutations_and_missing_tabs(self):
        expected = {
            "tab-01": ("r01-B-tab-01", 1),
            "tab-02": ("init-tab-02", 0),
        }
        good = {
            "tab-01": {"tab": "tab-01", "value": "r01-B-tab-01", "clicks": 1, "status": "clicks=1;value=r01-B-tab-01;tab=tab-01"},
            "tab-02": {"tab": "tab-02", "value": "init-tab-02", "clicks": 0, "status": "clicks=0;value=init-tab-02;tab=tab-02"},
        }
        self.assertEqual(agent_50_tabs_bench.verify_tab_states(good, expected), [])

        bad = dict(good)
        bad["tab-02"] = {"tab": "tab-02", "value": "r01-B-tab-01", "clicks": 1, "status": "clicks=1;value=r01-B-tab-01;tab=tab-02"}
        mismatches = agent_50_tabs_bench.verify_tab_states(bad, expected)
        self.assertEqual(len(mismatches), 1)
        self.assertEqual(mismatches[0]["tab"], "tab-02")

        missing = {"tab-01": good["tab-01"]}
        mismatches = agent_50_tabs_bench.verify_tab_states(missing, expected)
        self.assertEqual(len(mismatches), 1)
        self.assertEqual(mismatches[0]["reason"], "missing_state")

    def test_build_summary_and_markdown_report_correctness_and_deltas(self):
        rounds = self._sample_rounds(10)
        correctness = agent_50_tabs_bench.correctness_totals(rounds)
        self.assertEqual(correctness["A"], {"rounds": 10, "errors": 0, "wrong_tab_hits": 0})
        self.assertEqual(correctness["B"], {"rounds": 10, "errors": 0, "wrong_tab_hits": 0})

        summary = agent_50_tabs_bench.build_summary(rounds)
        self.assertEqual(agent_50_tabs_bench.missing_measurements(summary, 10), [])
        delta = summary["total_batch_s"]["deltas"]["B_vs_A"]
        self.assertLess(delta["median_delta"], 0)
        self.assertEqual(delta["paired_n"], 10)

        builds_info = {
            "A": {"source": "published release v0.3.7", "short_version": "0.3.7", "bundle_version": "100", "signing": "developer-id"},
            "B": {"source": "candidate unsigned run 12345 (2fd56da5b)", "short_version": "0.3.8", "bundle_version": "101", "signing": "adhoc"},
        }
        md = agent_50_tabs_bench.format_summary_table(
            builds_info,
            summary,
            10,
            correctness,
            seed_chromium_versions={"A": "157.0.0.1", "B": "157.0.0.1"},
        )
        self.assertIn("50-Tab Multi-Agent A/B Benchmark (10 alternating rounds, per-build seeds)", md)
        self.assertIn("Condition 1 — Correctness", md)
        self.assertIn("| **A** | 10 | 0 | 0 | PASS |", md)
        self.assertIn("| **B** | 10 | 0 | 0 | PASS |", md)
        self.assertIn("`total_batch_s`", md)
        self.assertIn("`snapshot_op_ms`", md)
        self.assertIn("`reload_op_ms`", md)

    def test_missing_measurements_flags_incomplete_rounds(self):
        rounds = self._sample_rounds(10)
        rounds[3]["builds"]["B"]["metrics"]["reload_15_concurrent_s"] = None
        summary = agent_50_tabs_bench.build_summary(rounds)
        self.assertEqual(
            agent_50_tabs_bench.missing_measurements(summary, 10),
            ["reload_15_concurrent_s:B (n=9/10)"],
        )

    def test_benchmark_workspace_builds_50_distinct_local_http_tabs(self):
        ws = agent_50_tabs_bench.benchmark_workspace("http://127.0.0.1:8123", ["profile-1"])
        tabs = ws["windows"][0]["session"]["spaces"][0]["tabs"]
        self.assertEqual(len(tabs), 50)
        urls = [tab["url"] for tab in tabs]
        self.assertEqual(len(set(urls)), 50)
        self.assertEqual(urls[0], "http://127.0.0.1:8123/agent-bench.html?name=tab-01")
        self.assertEqual(urls[-1], "http://127.0.0.1:8123/agent-bench.html?name=tab-50")

    def test_detect_seed_chromium_version_reads_last_version(self):
        with tempfile.TemporaryDirectory() as tmp:
            seed = Path(tmp)
            last_version = seed / "Chromium" / "Profile" / "Last Version"
            last_version.parent.mkdir(parents=True)
            last_version.write_text("157.0.7000.1\n", encoding="utf-8")
            self.assertEqual(agent_50_tabs_bench.detect_seed_chromium_version(seed), "157.0.7000.1")

    def test_registered_in_select_runs_only_by_name_and_fixture_page_exists(self):
        self.assertIn("agent_50_tabs_bench", select_runs.ONLY_BY_NAME)
        shard_members = {m for _, members in select_runs.SHARDS for m in members}
        self.assertIn("agent_50_tabs_bench", shard_members)
        page = ROOT / "Tests/RealWindowTests/pages/agent-bench.html"
        self.assertTrue(page.is_file())
        html = page.read_text(encoding="utf-8")
        self.assertIn('id="note"', html)
        self.assertIn('id="act"', html)
        self.assertIn("Note for ", html)
        self.assertIn("Apply ", html)


if __name__ == "__main__":
    unittest.main()
