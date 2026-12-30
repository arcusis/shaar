# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from __future__ import annotations

import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))

import install_build
import select_runs
from scenarios import speed_abc


class SpeedAbcTests(unittest.TestCase):
    def _sample_rounds(self, count: int = 10) -> list[dict]:
        rounds = []
        for idx in range(count):
            base = 1.0 + idx * 0.01
            rounds.append({
                "round": idx + 1,
                "order": list(speed_abc.round_order(idx)),
                "builds": {
                    "A": {"calm_after_launch": True, "metrics": {m: round(base, 3) for m in speed_abc.METRICS}},
                    "B": {"calm_after_launch": True, "metrics": {m: round(base + 0.05, 3) for m in speed_abc.METRICS}},
                    "C": {"calm_after_launch": True, "metrics": {m: round(base + 0.15, 3) for m in speed_abc.METRICS}},
                },
            })
        return rounds

    def test_round_order_rotates_cleanly_across_ten_rounds(self):
        orders = [speed_abc.round_order(i) for i in range(10)]
        self.assertEqual(orders[0], ("A", "B", "C"))
        self.assertEqual(orders[1], ("B", "C", "A"))
        self.assertEqual(orders[2], ("C", "A", "B"))
        self.assertEqual(orders[3], ("A", "B", "C"))
        self.assertEqual(orders[9], ("A", "B", "C"))

    def test_summarize_samples_computes_median_mean_min_max_and_iqr(self):
        stats = speed_abc.summarize_samples([1.0, 2.0, 3.0, 4.0, 5.0])
        self.assertEqual(stats["n"], 5)
        self.assertEqual(stats["median"], 3.0)
        self.assertEqual(stats["mean"], 3.0)
        self.assertEqual(stats["min"], 1.0)
        self.assertEqual(stats["max"], 5.0)
        self.assertEqual(stats["q1"], 2.0)
        self.assertEqual(stats["q3"], 4.0)
        self.assertEqual(stats["iqr"], 2.0)

        empty = speed_abc.summarize_samples([])
        self.assertEqual(empty["n"], 0)
        self.assertIsNone(empty["median"])
        self.assertIsNone(empty["iqr"])

    def test_missing_measurements_reports_missing_metric_and_label_without_error(self):
        rounds = self._sample_rounds(10)
        rounds[4]["builds"]["C"]["metrics"]["page_load_1_s"] = None
        summary = speed_abc.build_summary(rounds)
        missing = speed_abc.missing_measurements(summary, 10)
        self.assertEqual(missing, ["page_load_1_s:C (n=9/10)"])

    def test_calm_counts_and_calm_only_summary_exclude_non_calm_rounds(self):
        rounds = self._sample_rounds(4)
        rounds[3]["builds"]["C"]["calm_after_launch"] = False
        rounds[3]["builds"]["C"]["metrics"]["page_load_1_s"] = 9.999

        counts = speed_abc.calm_counts(rounds)
        self.assertEqual(counts["A"], {"total": 4, "calm": 4, "not_calm": 0})
        self.assertEqual(counts["C"], {"total": 4, "calm": 3, "not_calm": 1})

        all_summary = speed_abc.build_summary(rounds, calm_only=False)
        calm_summary = speed_abc.build_summary(rounds, calm_only=True)
        self.assertEqual(all_summary["page_load_1_s"]["builds"]["C"]["n"], 4)
        self.assertEqual(calm_summary["page_load_1_s"]["builds"]["C"]["n"], 3)
        self.assertEqual(calm_summary["page_load_1_s"]["builds"]["C"]["max"], 1.17)
        self.assertEqual(calm_summary["page_load_1_s"]["deltas"]["C_vs_B"]["paired_n"], 3)

    def test_build_summary_and_markdown_table_include_seeds_calm_and_commit_note(self):
        rounds = self._sample_rounds(10)
        rounds[0]["builds"]["B"]["calm_after_launch"] = False
        summary = speed_abc.build_summary(rounds)
        calm_only = speed_abc.build_summary(rounds, calm_only=True)
        calm_stats = speed_abc.calm_counts(rounds)

        builds_info = {
            "A": {"source": "published release v0.3.7", "short_version": "0.3.7", "bundle_version": "100", "signing": "developer-id"},
            "B": {"source": "production unsigned run 52781552760 (5f72f763a)", "short_version": "0.3.8", "bundle_version": "101",
                  "signing": "adhoc", "run_id": 52781552760, "head_sha": "5f72f763a0000", "head_branch": "production"},
            "C": {"source": "candidate unsigned run 52790782662 (7da33475b)", "short_version": "0.3.8", "bundle_version": "102",
                  "signing": "adhoc", "run_id": 52790782662, "head_sha": "7da33475b0000", "head_branch": "chore/update-chromium-159"},
        }
        seed_versions = {"A": "157.0.7000.1", "B": "157.0.7000.1", "C": "159.0.7100.1"}
        table = speed_abc.format_summary_table(
            builds_info,
            summary,
            10,
            calm_stats=calm_stats,
            calm_only_summary=calm_only,
            seed_chromium_versions=seed_versions,
        )
        self.assertIn("3-Way A/B/C Speed Benchmark (10 alternating rounds, per-build seeds)", table)
        self.assertIn("seed Chromium: `159.0.7100.1`", table)
        self.assertIn("**B**: 1/10 not calm", table)
        self.assertIn("Results — Calm Rounds Only", table)
        self.assertIn("`5f72f763a`", table)
        self.assertIn("`7da33475b`", table)
        self.assertIn("`cold_launch_window_s`", table)
        self.assertIn("`space_switch_far_list_s`", table)

    def test_detect_seed_chromium_version_reads_last_version_and_local_state(self):
        with tempfile.TemporaryDirectory() as tmp:
            seed = Path(tmp)
            profile_dir = seed / "Chromium" / "Profiles" / "p1"
            profile_dir.mkdir(parents=True)
            (profile_dir / "Last Version").write_text("159.0.7400.12\n", encoding="utf-8")
            self.assertEqual(speed_abc.detect_seed_chromium_version(seed), "159.0.7400.12")

        with tempfile.TemporaryDirectory() as tmp:
            seed = Path(tmp)
            cr_dir = seed / "Chromium"
            cr_dir.mkdir(parents=True)
            (cr_dir / "Local State").write_text(
                json.dumps({"user_experience_metrics": {"stability": {"stats_version": "157.0.7200.5"}}}),
                encoding="utf-8",
            )
            self.assertEqual(speed_abc.detect_seed_chromium_version(seed), "157.0.7200.5")

    def test_benchmark_workspace_has_eight_spaces_and_selected_pages(self):
        ws = speed_abc.benchmark_workspace("http://127.0.0.1:9999", ["PROF-1"])
        spaces = ws["windows"][0]["session"]["spaces"]
        self.assertEqual(len(spaces), speed_abc.SEED_SPACES)
        self.assertEqual(len(spaces[0]["tabs"]), speed_abc.SEED_TABS_PER_SPACE)
        self.assertEqual(ws["windows"][0]["session"]["selectedSpaceID"], spaces[0]["id"])

    def test_select_runs_registers_speed_abc_only_by_name(self):
        self.assertIn("speed_abc", select_runs.ONLY_BY_NAME)
        shard_names = {name for name, _ in select_runs.SHARDS}
        self.assertIn("speed_abc", shard_names)

    def test_install_build_compare_run_installs_second_bundle_and_records_meta(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            apps = root / "Applications"
            apps.mkdir()
            meta_path = root / "install-meta.json"
            fake_pkg_c = root / "c.zip"
            fake_pkg_b = root / "b.zip"
            fake_pkg_c.write_bytes(b"candidate-c")
            fake_pkg_b.write_bytes(b"compare-b")

            def fake_download(repo, run_id, directory):
                return fake_pkg_c if run_id == 52790782662 else fake_pkg_b

            def fake_install(package, applications, name="Shaar.app"):
                target = applications / name
                target.mkdir()
                return target

            def fake_metadata(repo, run_id):
                return {"headSha": "aaa111" if run_id == 52790782662 else "bbb222", "headBranch": "main"}

            argv = [
                "install_build.py",
                "--build", "candidate",
                "--run", "52790782662",
                "--compare-run", "52781552760",
                "--applications", str(apps),
                "--meta", str(meta_path),
            ]
            env = {"GITHUB_ACTIONS": "true", "GITHUB_REPOSITORY": "arcusis/shaar"}
            with (
                mock.patch.object(sys, "argv", argv),
                mock.patch.dict(os.environ, env, clear=False),
                mock.patch.object(install_build, "download_candidate", side_effect=fake_download),
                mock.patch.object(install_build, "install", side_effect=fake_install),
                mock.patch.object(install_build, "candidate_metadata", side_effect=fake_metadata),
                mock.patch.object(install_build, "read_artifact_metadata", return_value={}),
            ):
                install_build.main()

            self.assertTrue((apps / "Shaar.app").is_dir())
            self.assertTrue((apps / install_build.COMPARE_APP_NAME).is_dir())
            saved = json.loads(meta_path.read_text(encoding="utf-8"))
            self.assertEqual(saved["run"], 52790782662)
            self.assertEqual(saved["compare"]["run"], 52781552760)
            self.assertEqual(saved["compare"]["headSha"], "bbb222")


if __name__ == "__main__":
    unittest.main()
