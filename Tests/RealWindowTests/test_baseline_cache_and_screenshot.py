# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit tests for screencapture retry, baseline result caching/reuse, and hot-path waits."""

import contextlib
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
import baseline_cache
import browser
import desktop
from evidence import NOT_TESTED, PASS, Check
import install_build
import select_runs
import verify_shards


COMMIT = "a" * 40
TOOLCHAIN = {"minos": "26.0", "sdk": "26.0", "linker": "27200.0", "libs": {"AppKit": "2775.30.113"},
             "dt_xcode_build": "27C47", "dt_sdk_build": "26C57",
             "engine": "engine-1.2.3-shaar.70", "engine_uuid": "4C4C4490-5555-3144-A1D1-2F2B2B1A0001"}


class ScreenshotRetryTests(unittest.TestCase):
    def make_desktop(self):
        return object.__new__(desktop.Desktop)

    def test_retries_once_on_screencapture_nonzero_exit(self):
        desk = self.make_desktop()
        calls = []

        def fake_run(cmd, check, timeout):
            calls.append(cmd)
            if len(calls) == 1:
                raise subprocess.CalledProcessError(1, cmd)
            Path(cmd[-1]).write_bytes(b"PNG")
            return subprocess.CompletedProcess(cmd, 0)

        with tempfile.TemporaryDirectory() as directory,                 mock.patch.object(desktop.subprocess, "run", side_effect=fake_run),                 mock.patch.object(desktop.time, "sleep") as sleep,                 contextlib.redirect_stdout(io.StringIO()):
            target = Path(directory) / "shot.png"
            desk.screenshot(target)
            self.assertEqual(len(calls), 2)
            self.assertTrue(target.is_file())
            sleep.assert_called_once_with(0.5)

    def test_does_not_retry_more_than_once(self):
        desk = self.make_desktop()
        calls = []

        def always_fail(cmd, check, timeout):
            calls.append(cmd)
            raise subprocess.CalledProcessError(1, cmd)

        with tempfile.TemporaryDirectory() as directory,                 mock.patch.object(desktop.subprocess, "run", side_effect=always_fail),                 mock.patch.object(desktop.time, "sleep"),                 contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaises(subprocess.CalledProcessError):
                desk.screenshot(Path(directory) / "shot.png")
            self.assertEqual(len(calls), 2)

    def test_zero_exit_without_file_raises_desktop_error_without_retry(self):
        desk = self.make_desktop()
        with tempfile.TemporaryDirectory() as directory,                 mock.patch.object(desktop.subprocess, "run") as run_mock:
            with self.assertRaises(desktop.DesktopError):
                desk.screenshot(Path(directory) / "missing.png")
            self.assertEqual(run_mock.call_count, 1)

    def test_timeout_is_not_retried(self):
        desk = self.make_desktop()
        with tempfile.TemporaryDirectory() as directory,                 mock.patch.object(desktop.subprocess, "run",
                                  side_effect=subprocess.TimeoutExpired("screencapture", 30)) as run_mock:
            with self.assertRaises(subprocess.TimeoutExpired):
                desk.screenshot(Path(directory) / "shot.png")
            self.assertEqual(run_mock.call_count, 1)


class BaselineCacheTests(unittest.TestCase):
    def make_tree(self, root: Path):
        (root / "scripts/real_window/scenarios").mkdir(parents=True)
        (root / "scripts/real_window/scenarios/core.py").write_text("print(1)\n", encoding="utf-8")
        (root / "Tests/RealWindowTests/pages").mkdir(parents=True)
        (root / "Tests/RealWindowTests/pages/index.html").write_text("<h1>hi</h1>", encoding="utf-8")
        (root / "Tests/RealWindowTests/builds.json").write_text('{"baseline": {"release": "v0.3.6"}}', encoding="utf-8")
        (root / "Tests/RealWindowTests/test_unit.py").write_text("x = 1\n", encoding="utf-8")

    def test_suite_version_tracks_suite_and_ignores_unit_tests(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.make_tree(root)
            rec = {"release": "v0.3.6", "known_failures": {}}
            v1 = baseline_cache.suite_version(root, "macos-26", rec)
            (root / "Tests/RealWindowTests/test_unit.py").write_text("x = 2\n", encoding="utf-8")
            self.assertEqual(baseline_cache.suite_version(root, "macos-26", rec), v1)
            self.assertNotEqual(baseline_cache.suite_version(root, "xcode-27", rec), v1)
            (root / "scripts/real_window/scenarios/core.py").write_text("print(2)\n", encoding="utf-8")
            self.assertNotEqual(baseline_cache.suite_version(root, "macos-26", rec), v1)

    def test_save_load_and_validation(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "baseline.json"
            build = {"package": {"release": "v0.3.6"}, "toolchain": TOOLCHAIN, "counts": {"pass": 1},
                     "not_tested": {}, "known_failures": {}, "proven_sites": [], "problems": []}
            snap = baseline_cache.build_snapshot(
                version="deadbeef", baseline_release="v0.3.6", runner="macos-26",
                source_run=10, source_attempt=1, source_commit=COMMIT,
                shards=["core", "tabs"], build_result=build, checked_names=["a / b"],
            )
            baseline_cache.save_snapshot(path, snap)
            loaded = baseline_cache.load_snapshot(
                path, expected_version="deadbeef", expected_release="v0.3.6",
                expected_runner="macos-26", expected_shards=["core"],
            )
            self.assertEqual(loaded["checked_names"], ["a / b"])

            with self.assertRaises(baseline_cache.BaselineCacheError):
                baseline_cache.load_snapshot(
                    path, expected_version="wrong", expected_release="v0.3.6",
                    expected_runner="macos-26", expected_shards=["core"],
                )
            with self.assertRaises(baseline_cache.BaselineCacheError):
                baseline_cache.load_snapshot(
                    path, expected_version="deadbeef", expected_release="v0.3.6",
                    expected_runner="macos-26", expected_shards=["core", "missing_shard"],
                )
            with self.assertRaises(baseline_cache.BaselineCacheError):
                baseline_cache.build_snapshot(
                    version="deadbeef", baseline_release="v0.3.6", runner="macos-26",
                    source_run=10, source_attempt=1, source_commit=COMMIT,
                    shards=["core"], build_result={**build, "problems": ["fail"]}, checked_names=[],
                )

    def test_verify_shards_saves_and_reuses_baseline_snapshot(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for build, checks in (
                ("baseline", [Check("a", "kept", PASS), Check("a", "only_old", PASS)]),
                ("candidate", [Check("a", "kept", PASS), Check("a", "cam", NOT_TESTED, "no cam")]),
            ):
                d = root / f"real-window-{build}-core-10-1"
                d.mkdir()
                info = {"toolchain": TOOLCHAIN, "install": {"release": "v0.3.6"} if build == "baseline"
                        else {"run": 5, "headSha": COMMIT, "sha256": "1"}}
                (d / "results.json").write_text(json.dumps({"build": info, "checks": [vars(c) for c in checks]}))
            records = root / "builds.json"
            records.write_text(json.dumps({"baseline": {"release": "v0.3.6", "known_failures": {}},
                                           "candidate": {"known_failures": {}}}))
            pin = root / "pin.json"
            pin.write_text(json.dumps({"releaseTag": TOOLCHAIN["engine"]}))
            cache_file = root / "cache/baseline.json"
            out1 = root / "out1.json"
            out2 = root / "out2.json"
            env = {"GITHUB_SHA": COMMIT, "GITHUB_RUN_ID": "10", "GITHUB_RUN_ATTEMPT": "1", "GITHUB_STEP_SUMMARY": ""}

            argv1 = ["verify_shards.py", "--artifacts", str(root), "--builds", '["baseline", "candidate"]',
                     "--shards", '[{"name": "core", "scenarios": "a"}]', "--full-run", "true",
                     "--release", "true", "--test-jobs", "success", "--output", str(out1),
                     "--save-baseline", str(cache_file)]
            with mock.patch.object(sys, "argv", argv1), mock.patch.dict(os.environ, env),                     mock.patch.object(verify_shards, "BUILDS", records),                     mock.patch.object(verify_shards, "ENGINE_PIN", pin),                     contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(verify_shards.main(), 0)
            self.assertTrue(cache_file.is_file())

            argv2 = ["verify_shards.py", "--artifacts", str(root), "--builds", '["candidate"]',
                     "--shards", '[{"name": "core", "scenarios": "a"}]', "--full-run", "true",
                     "--release", "true", "--test-jobs", "success", "--output", str(out2),
                     "--baseline-cache", str(cache_file)]
            with mock.patch.object(sys, "argv", argv2), mock.patch.dict(os.environ, env),                     mock.patch.object(verify_shards, "BUILDS", records),                     mock.patch.object(verify_shards, "ENGINE_PIN", pin),                     contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(verify_shards.main(), 0)

            res2 = json.loads(out2.read_text(encoding="utf-8"))
            self.assertEqual(sorted(res2["builds"]), ["baseline", "candidate"])
            self.assertEqual(res2["missing_from_candidate"], ["a / only_old"])
            self.assertEqual(res2["builds"]["baseline"]["reused_from"]["run"], 10)

            stale = json.loads(cache_file.read_text(encoding="utf-8"))
            stale["suite_version"] = "stale"
            cache_file.write_text(json.dumps(stale), encoding="utf-8")
            with mock.patch.object(sys, "argv", argv2), mock.patch.dict(os.environ, env),                     mock.patch.object(verify_shards, "BUILDS", records),                     mock.patch.object(verify_shards, "ENGINE_PIN", pin),                     contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(verify_shards.main(), 1)

    def test_select_runs_reuses_valid_baseline_cache_and_skips_baseline_jobs(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            pin, output, cache_file = root / "pin.json", root / "output", root / "baseline.json"
            pin.write_text(json.dumps({"releaseTag": TOOLCHAIN["engine"]}), encoding="utf-8")
            records = json.loads(select_runs.BUILDS.read_text(encoding="utf-8"))
            baseline_rec = records["baseline"]
            version = baseline_cache.suite_version(select_runs.ROOT, "macos-26", baseline_rec)
            snap = baseline_cache.build_snapshot(
                version=version, baseline_release=baseline_rec["release"], runner="macos-26",
                source_run=10, source_attempt=1, source_commit=COMMIT,
                shards=[name for name, _ in select_runs.SHARDS],
                build_result={"package": {"release": baseline_rec["release"]}, "problems": []},
                checked_names=["a / b"],
            )
            baseline_cache.save_snapshot(cache_file, snap)

            with mock.patch.object(select_runs, "ENGINE_PIN", pin), mock.patch("builtins.print"),                     mock.patch.dict("os.environ", GITHUB_OUTPUT=str(output), GITHUB_REPOSITORY="owner/repo"),                     mock.patch.object(install_build, "newest_production_run", return_value=199),                     mock.patch("sys.argv", ["select_runs.py", "--release", "true", "--baseline-cache", str(cache_file)]):
                select_runs.main()
            parsed = dict(line.split("=", 1) for line in output.read_text(encoding="utf-8").splitlines())
            self.assertEqual(json.loads(parsed["builds"]), ["candidate"])
            self.assertEqual(parsed["baseline_reused"], "true")
            self.assertIn(baseline_rec["release"], parsed["baseline_cache_key"])


class HotPathWaitTests(unittest.TestCase):
    def test_loaded_state_waits_for_state_event_instead_of_fixed_sleep(self):
        site = mock.Mock()
        site.wait.side_effect = [{"received": 10.0, "state": {"ok": True}}, {"received": 10.2}]
        app = object.__new__(browser.Browser)
        app.site = site
        app.patience = 0.0
        with mock.patch.object(browser.time, "sleep") as sleep:
            state = app.loaded_state("p1", 9.5)
        self.assertEqual(state, {"ok": True})
        sleep.assert_not_called()
        self.assertEqual(site.wait.call_count, 2)
        self.assertEqual(site.wait.call_args_list[1].args[:2], ("p1", "state"))


if __name__ == "__main__":
    unittest.main()
