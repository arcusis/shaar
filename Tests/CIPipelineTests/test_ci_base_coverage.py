# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The coverage of the base commit comes from its own merge queue run, and from nowhere else."""

import importlib.util
import json
import os
from contextlib import redirect_stdout
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import ci_base_coverage as BASE_COVERAGE  # noqa: E402

COMPARISON_SPEC = importlib.util.spec_from_file_location("check_coverage", ROOT / "scripts/check-coverage.py")
COMPARISON = importlib.util.module_from_spec(COMPARISON_SPEC)
COMPARISON_SPEC.loader.exec_module(COMPARISON)

BASE = "a" * 40
SOURCE = 7
OWN_RUN = "9"


def queue_run(**changes):
    return dict({"id": SOURCE, "head_sha": BASE, "event": "merge_group", "status": "in_progress"}, **changes)


class FakeGitHub:
    """Answers for the queue runs and the artifacts, which can change with every look."""

    def __init__(self, looks, metadata=None, toolchain="toolchain-1"):
        self.looks = looks  # One (runs, artifact names) for each look at the runs.
        self.metadata = metadata or {"revision": BASE, "toolchain": "toolchain-1"}
        self.toolchain = toolchain
        self.report = {}
        self.clock = 0.0

    def api(self, path):
        if "/workflows/" in path:
            runs, self.names = self.looks.pop(0) if len(self.looks) > 1 else self.looks[0]
            return {"workflow_runs": runs}
        name = path.split("?name=")[1]
        present = name in self.names or name == f"coverage-toolchain-{OWN_RUN}"
        return {"artifacts": [{"name": name, "expired": self.names.get(name, False)}] if present else []}

    def download(self, _repository, _run_id, name, directory):
        directory.mkdir()
        if name.startswith("coverage-toolchain-"):
            (directory / "toolchain.json").write_text(json.dumps({"toolchain": self.toolchain}))
            return
        (directory / "coverage.json").write_text(json.dumps(self.report))
        (directory / "metadata.json").write_text(json.dumps(self.metadata))

    def sleep(self, seconds):
        self.clock += seconds


class BaseCoverageTests(unittest.TestCase):
    ready = {f"coverage-candidate-{SOURCE}": False}

    def reuse(self, github, *, changed=0):
        """The output of the script, its message, and whether the report was put in place."""
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            environment = {"GITHUB_REPOSITORY": "arcusis/shaar", "GITHUB_RUN_ID": OWN_RUN, "CI_BASE_SHA": BASE,
                           "GITHUB_STEP_SUMMARY": str(root / "summary"), "GITHUB_OUTPUT": str(root / "output")}
            with (patch.dict(os.environ, environment, clear=True), patch.object(BASE_COVERAGE, "ROOT", root),
                  patch.object(BASE_COVERAGE, "github_api", github.api),
                  patch.object(BASE_COVERAGE, "download", github.download),
                  patch.object(BASE_COVERAGE.time, "monotonic", lambda: github.clock),
                  patch.object(BASE_COVERAGE.time, "sleep", github.sleep),
                  patch.object(BASE_COVERAGE.subprocess, "run",
                               return_value=subprocess.CompletedProcess([], changed)),
                  redirect_stdout(io.StringIO()) as log):
                self.assertEqual(BASE_COVERAGE.main(), 0)
            report = root / "build/ci/coverage-base"
            placed = sorted(path.name for path in report.iterdir()) if report.exists() else []
            return (root / "output").read_text(), log.getvalue(), placed

    def assert_built_here(self, github, reason, **options):
        output, log, placed = self.reuse(github, **options)
        self.assertEqual((output, placed), ("found=false\n", []))
        self.assertIn("The base commit is built here: ", log)
        self.assertIn(reason, log)

    def test_report_of_the_same_commit_and_toolchain_is_reused(self):
        output, log, placed = self.reuse(FakeGitHub([([queue_run()], self.ready)]))
        self.assertEqual((output, placed), ("found=true\n", ["coverage.json", "metadata.json"]))
        self.assertIn(f"/actions/runs/{SOURCE}", log)

    def test_files_that_the_change_deleted_do_not_count_in_a_reused_report(self):
        """The report arrives with every file of the base commit. The comparison leaves the deleted ones out."""
        def report(files):
            return {"type": "llvm.coverage.json.export", "data": [{"files": [
                {"filename": f"/checkout/Sources/{path}", "summary": {"lines": {"covered": covered, "count": 100}}}
                for path, covered in files.items()]}]}

        kept = {"BrowserCore/Core.swift": 80, "ArcusisBrowser/Weak.swift": 40}
        github = FakeGitHub([([queue_run()], self.ready)])
        github.report = report(kept | {"ArcusisBrowser/Deleted.swift": 100})
        with tempfile.TemporaryDirectory() as directory:
            sources, reused = Path(directory) / "Sources", Path(directory) / "reused"
            for path in kept:
                (sources / path).parent.mkdir(parents=True)
                (sources / path).touch()
            with (patch.object(BASE_COVERAGE, "github_api", github.api),
                  patch.object(BASE_COVERAGE, "download", github.download),
                  patch.object(BASE_COVERAGE, "measured_differently", return_value=False)):
                BASE_COVERAGE.reuse("arcusis/shaar", OWN_RUN, BASE, reused)
            with redirect_stdout(io.StringIO()):
                base = COMPARISON.comparable_base(json.loads((reused / "coverage.json").read_text()), sources)
        self.assertEqual(base["ArcusisBrowser"], (40, 100))
        self.assertEqual(COMPARISON.regressions(base, COMPARISON.module_coverage(report(kept))), [])
        fewer = COMPARISON.module_coverage(report(kept | {"ArcusisBrowser/Weak.swift": 39}))
        self.assertEqual(len(COMPARISON.regressions(base, fewer)), 1)

    def test_waits_for_a_run_that_is_still_at_work(self):
        github = FakeGitHub([([queue_run()], {}), ([queue_run()], {}), ([queue_run()], self.ready)])
        self.assertEqual(self.reuse(github)[0], "found=true\n")
        self.assertEqual(github.clock, 2 * BASE_COVERAGE.POLL_SECONDS)

    def test_base_is_built_without_a_run_that_can_deliver(self):
        for runs in ([], [queue_run(status="completed")], [queue_run(head_sha="b" * 40)],
                     [queue_run(event="pull_request")]):
            with self.subTest(runs=runs):
                github = FakeGitHub([(runs, {})])
                self.assert_built_here(github, "no merge queue run has measured the base commit")
                self.assertEqual(github.clock, 0)

    def test_base_is_built_when_the_wait_takes_too_long(self):
        github = FakeGitHub([([queue_run()], {})])
        self.assert_built_here(github, "did not come in time")
        self.assertLessEqual(github.clock, BASE_COVERAGE.WAIT_SECONDS)

    def test_expired_report_is_not_used(self):
        github = FakeGitHub([([queue_run(status="completed")], {f"coverage-candidate-{SOURCE}": True})])
        self.assert_built_here(github, "no merge queue run")

    def test_report_with_another_commit_or_toolchain_is_not_used(self):
        for metadata in ({"revision": "b" * 40, "toolchain": "toolchain-1"},
                         {"revision": BASE, "toolchain": "toolchain-2"}):
            with self.subTest(metadata=metadata):
                self.assert_built_here(FakeGitHub([([queue_run()], self.ready)], metadata),
                                       "another commit or toolchain")

    def test_base_is_measured_again_when_the_way_to_measure_changed(self):
        self.assert_built_here(FakeGitHub([([queue_run()], self.ready)]), "in another way", changed=1)

    def test_failed_question_builds_the_base(self):
        github = FakeGitHub([([queue_run()], self.ready)])
        github.api = lambda _path: {}
        self.assert_built_here(github, "KeyError")


class BuildWorkflowTests(unittest.TestCase):
    def section(self, file, job):
        workflow = (ROOT / ".github/workflows" / file).read_text()
        return workflow.split(f"\n  {job}:\n", 1)[1].split("\n\n  ", 1)[0]

    def test_base_is_built_unless_its_report_was_uploaded(self):
        reuse = self.section("ci-build.yml", "reuse-base")
        self.assertIn("uploaded: ${{ steps.upload.outcome }}", reuse)
        self.assertIn("continue-on-error: true", reuse)
        limit = int(reuse.split("timeout-minutes: ")[1].split()[0])
        self.assertLess(BASE_COVERAGE.WAIT_SECONDS, limit * 60)
        self.assertIn("if: ${{ !cancelled() && needs.reuse-base.result != 'cancelled' && "
                      "needs.reuse-base.outputs.uploaded != 'success' }}", self.section("ci-build.yml", "base"))

    def test_comparison_needs_the_unit_tests_and_a_base_report(self):
        compare = self.section("ci-build.yml", "compare")
        self.assertIn("needs.unit.result == 'success' && contains(fromJSON('[\"success\", \"skipped\"]'), "
                      "needs.base.result)", compare)
        self.assertIn("name: coverage-base-${{ github.run_id }}", compare)
        self.assertIn("CI_BASE_SHA: ${{ inputs.base_sha }}", compare)

    def test_skipped_base_job_does_not_skip_the_jobs_after_the_build(self):
        for job in ("coverage", "sanitizers", "scale-benchmark", "dead-code"):
            with self.subTest(job=job):
                section = self.section("source-checks.yml", job)
                self.assertIn("if: ${{ !cancelled() && ", section)
                self.assertIn("needs.build.result == 'success'", section)


if __name__ == "__main__":
    unittest.main()
