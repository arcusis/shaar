# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit tests for scripts/lab/bench.py."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from lab import bench, common


class BenchTests(unittest.TestCase):
    def test_validate_rounds_enforces_minimum_ten(self) -> None:
        self.assertEqual(bench.validate_rounds(10), 10)
        self.assertEqual(bench.validate_rounds(20), 20)
        with self.assertRaises(ValueError):
            bench.validate_rounds(9)
        with self.assertRaises(ValueError):
            bench.validate_rounds(1)

    def test_round_order_alternates(self) -> None:
        orders = [bench.round_order(i) for i in range(6)]
        self.assertEqual(
            orders,
            [
                ("old", "new"),
                ("new", "old"),
                ("old", "new"),
                ("new", "old"),
                ("old", "new"),
                ("new", "old"),
            ],
        )

    def test_resolve_commands_template_and_direct(self) -> None:
        self.assertEqual(
            bench.resolve_commands(
                old_cmd="echo old",
                new_cmd="echo new",
                old_target=None,
                new_target=None,
                cmd_template=None,
            ),
            ("echo old", "echo new"),
        )
        old_c, new_c = bench.resolve_commands(
            old_cmd=None,
            new_cmd=None,
            old_target="/tmp/old app",
            new_target="/tmp/new app",
            cmd_template="run {target}",
        )
        self.assertEqual(old_c, "run '/tmp/old app'")
        self.assertEqual(new_c, "run '/tmp/new app'")

        with self.assertRaises(ValueError):
            bench.resolve_commands(
                old_cmd=None,
                new_cmd=None,
                old_target="/tmp/a",
                new_target="/tmp/b",
                cmd_template="missing placeholder",
            )

    def test_run_bench_alternates_records_stats_and_writes_json(self) -> None:
        executed: list[str] = []
        now = 0.0

        def fake_clock() -> float:
            return now

        def fake_exec(_host: str, command: str) -> None:
            nonlocal now
            executed.append(command)
            now += 2.0 if command == "OLD" else 1.5

        test_mac_snapshot = common.MachineSnapshot(
            hostname="test-mac.example",
            authorized_marker=True,
            load=common.LoadAverage(2.0, 1.8, 1.5),
            cpu_count=12,
            free_disk_gb=74.0,
            screen_locked=True,
            on_console=True,
            connected_audio_devices=(),
        )

        with tempfile.TemporaryDirectory() as tmp:
            json_path = Path(tmp) / "bench.json"
            config = bench.BenchConfig(
                old_cmd="OLD",
                new_cmd="NEW",
                rounds=10,
                warmup=1,
                host="test-lab-host",
                json_out=json_path,
            )
            report = bench.run_bench(
                config,
                snapshot_fn=lambda _host: test_mac_snapshot,
                load_fn=lambda _host: common.LoadAverage(2.5, 2.0, 1.9),
                exec_fn=fake_exec,
                clock=fake_clock,
            )

            # 1 warmup (OLD, NEW) + 10 alternating rounds = 22 executions.
            self.assertEqual(len(executed), 22)
            self.assertEqual(executed[0:2], ["OLD", "NEW"])
            self.assertEqual(executed[2:6], ["OLD", "NEW", "NEW", "OLD"])

            self.assertEqual(report.rounds, 10)
            self.assertAlmostEqual(report.old_summary.median, 2.0)
            self.assertAlmostEqual(report.new_summary.median, 1.5)
            self.assertAlmostEqual(report.median_delta_seconds, -0.5)
            self.assertAlmostEqual(report.median_delta_pct, -25.0)
            self.assertEqual(report.new_wins, 10)
            self.assertEqual(report.old_wins, 0)
            self.assertFalse(report.high_load_warning)
            self.assertTrue(json_path.is_file())
            saved = json.loads(json_path.read_text(encoding="utf-8"))
            self.assertEqual(saved["rounds"], 10)
            self.assertEqual(saved["new_wins"], 10)

    def test_high_load_warning_triggered_at_threshold(self) -> None:
        samples = [
            bench.RoundSample(i + 1, bench.round_order(i), 2.0, 1.8, 12.5, 11.0)
            for i in range(10)
        ]
        report = bench.compute_bench_report("test-mac.example", samples, warmup=1)
        self.assertTrue(report.high_load_warning)
        rendered = bench.format_bench_report(report)
        self.assertIn("WARNING", rendered)

    def test_run_bench_refuses_personal_mac(self) -> None:
        personal = common.MachineSnapshot(
            hostname="personal-laptop.example",
            authorized_marker=False,
            load=common.LoadAverage(1.0, 1.0, 1.0),
            cpu_count=16,
            free_disk_gb=200.0,
            screen_locked=False,
            on_console=True,
            connected_audio_devices=(),
        )
        config = bench.BenchConfig(old_cmd="OLD", new_cmd="NEW", rounds=10, host="local", allowed_hosts=())
        with self.assertRaises(common.LabSafetyError):
            bench.run_bench(config, snapshot_fn=lambda _host: personal)


if __name__ == "__main__":
    unittest.main()
