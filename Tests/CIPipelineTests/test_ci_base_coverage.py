# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A queue miss can use only a compatible production ancestor."""

import importlib.util
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import ci_base_coverage as coverage  # noqa: E402

SPEC = importlib.util.spec_from_file_location("check_coverage", ROOT / "scripts/check-coverage.py")
COMPARISON = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(COMPARISON)

TOOLCHAIN = "e" * 64


def report(files):
    return {"type": "llvm.coverage.json.export", "data": [{"files": [
        {"filename": f"/checkout/Sources/{path}", "summary": {"lines": {"covered": covered, "count": 100}}}
        for path, covered in files.items()]}]}


class BaseCoverageTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.cache = self.root / "summary.json"
        self.files = {"BrowserCore/Core.swift": 80, "ArcusisBrowser/Weak.swift": 40}

    def save(self, sha, **changes):
        data = coverage.pack(report(self.files), sha, TOOLCHAIN)
        self.cache.write_text(json.dumps(data | changes))

    def test_line_counts_round_trip_preserves_deletions_and_regression_detection(self):
        data = coverage.pack(report(self.files | {"ArcusisBrowser/Deleted.swift": 100}), "a" * 40, TOOLCHAIN)
        self.cache.write_text(json.dumps(data))
        for name in self.files:
            (self.root / name).parent.mkdir()
            (self.root / name).touch()
        restored = coverage.expand(coverage.read(self.cache))
        base = COMPARISON.comparable_base(restored, self.root)
        self.assertEqual(base["ArcusisBrowser"], (40, 100))
        self.assertEqual(COMPARISON.regressions(base, COMPARISON.module_coverage(report(self.files))), [])
        self.files["ArcusisBrowser/Weak.swift"] -= 1
        self.assertEqual(len(COMPARISON.regressions(base, COMPARISON.module_coverage(report(self.files)))), 1)

    def test_current_source_tree_fits_budget(self):
        files = {str(path.relative_to(ROOT / "Sources")): 100 for path in (ROOT / "Sources").rglob("*") if path.is_file()}
        data = coverage.pack(report(files), "a" * 40, TOOLCHAIN)
        self.assertLess(len(json.dumps(data).encode()), 200_000)
        self.assertEqual(len(data["files"]), len(files))

    def test_exact_hit_and_invalid_cache_misses(self):
        sha = "a" * 40
        self.save(sha)
        self.assertEqual(coverage.select(self.cache, sha, False, TOOLCHAIN), (sha, True))
        for changes in ({"revision": "b" * 40}, {"revision": "main"}, {"toolchain": "f" * 64},
                        {"files": []}, {"files": [["a", 2, 1]]}, {"files": [["a", True, 1]]},
                        {"files": [["../escape", 0, 1]]}, {"files": [["a", 1, 1]] * 2}):
            with self.subTest(changes=changes):
                self.save(sha, **changes)
                self.assertEqual(coverage.select(self.cache, sha, False, TOOLCHAIN), (sha, False))
        for payload in (b"{", b" " * 200_000, b"\xff"):
            self.cache.write_bytes(payload)
            self.assertEqual(coverage.select(self.cache, sha, False, TOOLCHAIN), (sha, False))
        with self.assertRaises(ValueError):
            coverage.select(self.cache, "main", False, TOOLCHAIN)

    def test_queue_miss_measures_only_production_and_rejects_future_and_speculative_commits(self):
        def git(*args):
            return subprocess.check_output(["git", "-c", "user.name=CI", "-c", "user.email=ci@example.org",
                                            "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
                                            *args], cwd=self.root, text=True).strip()

        git("init", "-q")
        def commit(name):
            git("commit", "--allow-empty", "-qm", name)
            return git("rev-parse", "HEAD")

        previous = commit("prior")
        production = commit("production")
        speculative = commit("first queue entry")
        synthetic = commit("second queue entry")
        git("checkout", "-q", "--detach", production)
        future = commit("later production")
        git("update-ref", "refs/remotes/origin/production", future)
        with patch.object(coverage, "ROOT", self.root):
            def select():
                return coverage.select(self.cache, synthetic, True, TOOLCHAIN)

            self.assertEqual(select(), (production, False))
            for sha in (previous, production, synthetic):
                self.save(sha)
                self.assertEqual(select(), (sha, True))
            for sha in (speculative, future):
                self.save(sha)
                self.assertEqual(select(), (production, False))
            self.save(production, toolchain="b" * 64)
            self.assertEqual(select(), (production, False))

    def test_comparison_expands_the_measured_base_and_rejects_mismatched_inputs(self):
        sha, base = "a" * 40, "b" * 40
        self.save(sha)
        directory = self.root / "build/ci/coverage-base"
        directory.mkdir(parents=True)
        baseline = coverage.pack(report(self.files), base, TOOLCHAIN)
        with (patch.object(coverage, "ROOT", self.root), patch.object(coverage, "CACHE", self.cache),
              patch.dict(os.environ, GITHUB_SHA=sha, CI_BASE_SHA=base, GITHUB_OUTPUT=str(self.root / "output")),
              patch.object(sys, "argv", ["ci_base_coverage.py", "compare"])):
            for changes in ({"revision": sha}, {"toolchain": "d" * 64}):
                (directory / "summary.json").write_text(json.dumps(baseline | changes))
                with self.assertRaises(ValueError):
                    coverage.main()
            (directory / "summary.json").write_text(json.dumps(baseline))
            coverage.main()
        for stage, expected in (("coverage-base", base), ("unit", sha)):
            output = directory.parent / stage
            self.assertEqual(json.loads((output / "metadata.json").read_text())["revision"], expected)
            counts = COMPARISON.module_coverage(json.loads((output / "coverage.json").read_text()))
            self.assertEqual(counts, {"BrowserCore": (80, 100), "ArcusisBrowser": (40, 100)})

    def test_promotion_rejects_other_revisions_and_exposes_only_valid_toolchain(self):
        sha = "a" * 40
        output = self.root / "output"
        with (patch.object(coverage, "CACHE", self.cache), patch.dict(os.environ, GITHUB_SHA=sha,
              GITHUB_OUTPUT=str(output)), patch.object(sys, "argv", ["ci_base_coverage.py", "promote"])):
            self.save("b" * 40)
            with self.assertRaises(ValueError):
                coverage.main()
            self.assertFalse(output.exists())
            self.save(sha)
            coverage.main()
            self.assertEqual(output.read_text(), f"toolchain={TOOLCHAIN}\n")


class BuildWorkflowTests(unittest.TestCase):
    def test_split_unit_tests_uses_three_clean_builds_and_merges_before_comparing(self):
        workflow = (ROOT / ".github/workflows/ci-build.yml").read_text()
        unit, compare = workflow.split("\n  compare:\n")
        self.assertIn("""inputs.split_unit_tests && '["1","2","3"]' || '["all"]'""", unit)
        self.assertIn('scripts/ci-stage.py unit --unit-shard "$UNIT_SHARD"', unit)
        self.assertIn("name: unit-profiles-${{ github.run_id }}-${{ matrix.shard }}", unit)
        self.assertIn("needs: [unit, base]", compare)
        for shard in ("1", "2", "3"):
            self.assertIn("name: unit-profiles-${{ github.run_id }}-" + shard, compare)
        self.assertLess(compare.index("ci-stage.py coverage-merge"), compare.index("ci_base_coverage.py unit"))
        self.assertLess(compare.index("ci_base_coverage.py unit"), compare.index("ci-stage.py coverage-compare"))

    def test_no_polling_and_cold_build_runs_in_parallel(self):
        workflow = (ROOT / ".github/workflows/ci-build.yml").read_text()
        self.assertNotIn("reuse-base:", workflow)
        base = workflow.split("\n  base:\n")[1].split("\n  compare:\n")[0]
        self.assertNotIn("needs:", base)
        self.assertIn("actions/cache/restore@", base)
        self.assertIn("restore-keys:", base)
        self.assertIn("coverage-v1-push-", base)
        self.assertIn("if: steps.baseline.outputs.hit != 'true'", base)
        self.assertIn("CI_BASE_SHA: ${{ steps.baseline.outputs.revision }}", base)
        self.assertIn("needs: [unit, base]", workflow)
        self.assertIn("CI_BASE_SHA: ${{ needs.base.outputs.revision }}", workflow)
        self.assertNotIn("time.sleep", (ROOT / "scripts/ci_base_coverage.py").read_text())

    def test_verified_queue_report_is_promoted_on_reduced_production_push(self):
        workflow = (ROOT / ".github/workflows/source-checks.yml").read_text()
        save = workflow.split("\n  coverage-cache:\n")[1]
        for required in ("needs.build.outputs.coverage == 'passed'", "github.event_name == 'push'",
                         "github.event_name == 'merge_group'", "needs.plan.outputs.queue_run || github.run_id",
                         "run-id: ${{ env.SOURCE_RUN }}", "scripts/ci_base_coverage.py promote", "actions/cache/save@",
                         "${{ steps.summary.outputs.toolchain }}-${{ github.sha }}"):
            self.assertIn(required, save)


if __name__ == "__main__":
    unittest.main()
