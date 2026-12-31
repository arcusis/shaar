# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit tests for scripts/lab/verify.py."""

from __future__ import annotations

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from lab import common, verify


REPO_ROOT = Path(__file__).resolve().parents[3]


class VerifyTests(unittest.TestCase):
    def test_select_tests_for_lab_files_only(self) -> None:
        selection = verify.select_tests_for_files(
            ["scripts/lab/verify.py", "scripts/lab/tests/test_verify.py"],
            REPO_ROOT,
        )
        self.assertTrue(selection.run_lab_tests)
        self.assertFalse(selection.python_full)
        self.assertEqual(selection.python_suites, ())
        self.assertFalse(selection.runs_swift)

    def test_select_tests_for_swift_source_change(self) -> None:
        selection = verify.select_tests_for_files(
            ["Sources/BrowserCore/Tabs.swift"],
            REPO_ROOT,
        )
        self.assertTrue(selection.runs_swift)
        self.assertIn("BrowserCoreTests", selection.swift_suites)
        self.assertIn("BrowserAppTests", selection.swift_suites)
        self.assertFalse(selection.run_lab_tests)

    def test_build_verify_plan_incremental_and_coverage_comparison(self) -> None:
        config = verify.VerifyConfig(
            source_dir=REPO_ROOT,
            host="test-lab-host",
            slot="lane-a-test",
            explicit_files=("Sources/BrowserCore/Tabs.swift",),
            coverage_baseline="$HOME/Library/Caches/shaar-lab/coverage/base.json",
            dry_run=True,
        )
        plan = verify.build_verify_plan(config)
        step_names = [step.name for step in plan.steps]
        self.assertEqual(
            step_names,
            [
                "prepare-dirs",
                "sync-worktree",
                "python-tests",
                "swift-build-tests",
                "swift-test",
                "coverage-export",
                "coverage-compare",
            ],
        )
        self.assertTrue(plan.enable_coverage)
        self.assertIn("worktrees/lane-a-test/scratch-cov", plan.remote_scratch_dir)

        swift_build = next(step for step in plan.steps if step.name == "swift-build-tests")
        assert isinstance(swift_build.command, str)
        self.assertIn("--enable-code-coverage", swift_build.command)
        self.assertIn("-instrprof-atomic-counter-update-all", swift_build.command)
        self.assertIn("--scratch-path", swift_build.command)

        cov_compare = next(step for step in plan.steps if step.name == "coverage-compare")
        assert isinstance(cov_compare.command, str)
        self.assertIn("scripts/check-coverage.py", cov_compare.command)
        self.assertIn("--base", cov_compare.command)
        self.assertIn("--candidate", cov_compare.command)

    def test_combining_record_and_compare_baseline_raises_value_error(self) -> None:
        config = verify.VerifyConfig(
            source_dir=REPO_ROOT,
            host="test-lab-host",
            explicit_files=("Sources/BrowserCore/Tabs.swift",),
            coverage_baseline="$HOME/Library/Caches/shaar-lab/coverage/base.json",
            record_baseline="$HOME/Library/Caches/shaar-lab/coverage/new-base.json",
            dry_run=True,
        )
        with self.assertRaises(ValueError):
            verify.build_verify_plan(config)

    def test_execute_verify_plan_blocks_personal_mac(self) -> None:
        config = verify.VerifyConfig(
            source_dir=REPO_ROOT,
            host="local",
            explicit_files=("scripts/lab/verify.py",),
            skip_sync=True,
            dry_run=False,
            allowed_hosts=(),
        )
        plan = verify.build_verify_plan(config)
        personal_snapshot = common.MachineSnapshot(
            hostname="personal-laptop.example",
            authorized_marker=False,
            load=common.LoadAverage(1.0, 1.0, 1.0),
            cpu_count=16,
            free_disk_gb=100.0,
            screen_locked=False,
            on_console=True,
            connected_audio_devices=(),
        )
        with self.assertRaises(common.LabSafetyError):
            verify.execute_verify_plan(plan, config, snapshot_fn=lambda _host: personal_snapshot)

    def test_build_verify_plan_refuses_unsafe_persistent_root_for_rsync(self) -> None:
        for bad_root in ("~", "/", "", "/tmp/shaar-lab", "~/Library/Caches/shaar-lab/.."):
            with self.subTest(persistent_root=bad_root):
                config = verify.VerifyConfig(
                    source_dir=REPO_ROOT,
                    host="test-lab-host",
                    persistent_root=bad_root,
                    explicit_files=("scripts/lab/verify.py",),
                    dry_run=True,
                )
                with self.assertRaises(common.LabSafetyError):
                    verify.build_verify_plan(config)

    def test_dry_run_exits_zero_without_touching_remote(self) -> None:
        code = verify.main(
            [
                "--source",
                str(REPO_ROOT),
                "--host",
                "test-lab-host",
                "--files",
                "scripts/lab/verify.py",
                "--dry-run",
            ]
        )
        self.assertEqual(code, 0)


if __name__ == "__main__":
    unittest.main()
