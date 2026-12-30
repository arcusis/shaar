# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A failed private-window repetition fails "CI required"; other engine modes stay advisory (#3956)."""

from contextlib import redirect_stderr, redirect_stdout
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import ci_engine
import ci_support


def load(name: str, script: str):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / script)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


PLAN = load("private_window_ci_plan", "ci-plan.py")
GATE = load("private_window_ci_gate", "ci-gate.py")
WORKFLOW = (ROOT / ".github/workflows/source-checks.yml").read_text()
# The live value of the CI_ADVISORY_STAGES repository variable when this check became blocking.
ADVISORY = "engine,visuals,localization-captures"


def workflow_job(name: str) -> str:
    return re.split(r"\n  [a-z-]+:\n", WORKFLOW.split(f"\n  {name}:\n", 1)[1], maxsplit=1)[0]


class PrivateWindowGateTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.evidence = self.root / "shards"
        self.evidence.mkdir()

    def write_shards(self, iterations: int = 1, attempt: int = 1, failed: tuple[str, ...] = (),
                     omitted: tuple[str, ...] = (), shards: list[str] | None = None) -> None:
        """Write what each shard job uploads, for the modes the scheduler really assigns to it."""
        for shard in shards or ci_engine.private_shards(iterations):
            commands = [{"name": f"{mode}-{index}", "status": int(f"{mode}-{index}" in failed), "seconds": 1.0}
                        for mode, indexes in ci_engine.shard_modes(shard, iterations) for index in indexes
                        if f"{mode}-{index}" not in omitted]
            directory = self.evidence / f"ci-engine-shard-{shard}-4242-{attempt}"
            directory.mkdir()
            (directory / "commands.json").write_text(json.dumps(commands))

    def verdict(self, iterations: int = 1) -> int:
        with (patch.dict(os.environ, {"GITHUB_STEP_SUMMARY": str(self.root / "summary")}),
              redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO())):
            return ci_engine.main(["private-window-verdict", str(self.evidence),
                                   "--iterations", str(iterations)])

    def gate(self, engine: str, private_window: str) -> int:
        """Run the real gate on every job the required check waits for, planned from a code change."""
        (self.root / "event.json").write_text(json.dumps({"merge_group": {
            "base_sha": "b" * 40, "head_ref": "gh-readonly-queue/production/pr-7-" + "c" * 40}}))
        plan_env = {"GITHUB_EVENT_PATH": str(self.root / "event.json"), "GITHUB_EVENT_NAME": "merge_group",
                    "GITHUB_SHA": "c" * 40, "GITHUB_OUTPUT": str(self.root / "output"),
                    "GITHUB_STEP_SUMMARY": str(self.root / "summary")}
        with patch.dict(os.environ, plan_env), patch.object(PLAN.subprocess, "run") as command:
            command.return_value.returncode = 0
            command.return_value.stdout = b"Sources/ArcusisBrowser/BrowserEngine.swift\0"
            self.assertEqual(PLAN.main(), 0)
        planned = dict(line.split("=", 1) for line in (self.root / "output").read_text().splitlines())
        self.assertEqual(planned["full"], "true")
        stages = re.search(r"needs: \[(.*)\]", workflow_job("required"))[1].split(", ")
        needs = {stage: {"result": "success"} for stage in stages}
        needs.update({stage: {"result": "skipped"}
                      for stage in ("website", "sanitizers", "scale-benchmark", "dead-code")})
        needs["localization"]["outputs"] = {"browsing": "success"}
        needs["private-window"]["result"] = private_window
        gate_env = {"CI_NEEDS": json.dumps(needs), "CI_FULL": planned["full"], "CI_NIGHTLY": "false",
                    "CI_WEBSITE": planned["website"], "CI_BROWSING": "true", "CI_SHIPPING_GUARD": planned["shipping_guard"],
                    "CI_QUEUE_VERIFIED": planned["queue_verified"], "CI_ADVISORY_STAGES": ADVISORY,
                    "GITHUB_STEP_SUMMARY": str(self.root / "summary")}
        with patch.dict(os.environ, gate_env), redirect_stdout(io.StringIO()) as output:
            status = GATE.main()
        self.assertEqual(bool(status), "private-window: " in output.getvalue())
        return status

    def test_failed_private_window_repetition_fails_ci_required(self):
        for name in ("private-window-1", "private-window-2", "private-window-3"):
            with self.subTest(name=name):
                for directory in self.evidence.iterdir():
                    (directory / "commands.json").unlink()
                    directory.rmdir()
                self.write_shards(failed=(name,))
                self.assertEqual(self.verdict(), 1)
                self.assertIn(f"| {name} | failed |", (self.root / "summary").read_text())
        self.assertEqual(self.gate(engine="failure", private_window="failure"), 1)

    def test_other_engine_failures_stay_advisory(self):
        self.write_shards(failed=("baseline-1", "quit-exit-2", "private-multitab-1"))
        self.assertEqual(self.verdict(), 0)
        self.assertEqual(self.gate(engine="failure", private_window="success"), 0)

    def test_only_a_successful_check_satisfies_the_gate(self):
        for result in ("failure", "cancelled", "skipped"):
            with self.subTest(result=result):
                self.assertEqual(self.gate(engine="success", private_window=result), 1)

    def test_the_repository_variable_cannot_make_the_check_advisory(self):
        needs = {"private-window": {"result": "failure"}}
        self.assertIn("private-window: failure", GATE.gate_errors(
            needs, True, False, advisory={"engine", "private-window"}))

    def test_a_repetition_that_did_not_run_blocks(self):
        self.assertEqual(self.verdict(), 1)
        self.write_shards(omitted=("private-window-2",))
        self.assertEqual(self.verdict(), 1)
        self.assertEqual(ci_engine.private_window_results(self.evidence, 1)["private-window-2"], "missing")

    def test_boolean_or_fractional_exit_codes_are_invalid(self):
        self.write_shards()
        report = next(self.evidence.glob("*/commands.json"))
        commands = json.loads(report.read_text())
        for invalid in (False, 0.0, "0", None):
            commands[0]["status"] = invalid
            report.write_text(json.dumps(commands))
            self.assertEqual(self.verdict(), 1)

    def test_duplicate_private_receipt_blocks(self):
        self.write_shards()
        report = next(self.evidence.glob("*/commands.json"))
        report.write_text(json.dumps(json.loads(report.read_text()) * 2))
        self.assertEqual(self.verdict(), 1)

    def test_unreadable_shard_results_block(self):
        self.write_shards()
        for content in ("{", '{"name": "private-window-1"}'):
            with self.subTest(content=content):
                for directory in self.evidence.iterdir():
                    (directory / "commands.json").write_text(content)
                self.assertEqual(self.verdict(), 1)

    def test_every_requested_repetition_is_required(self):
        self.assertEqual(ci_engine.private_window_checks(1),
                         ["private-window-1", "private-window-2", "private-window-3"])
        self.assertEqual(len(ci_engine.private_window_checks(10)), 10)
        self.write_shards(iterations=10, failed=("private-window-10",))
        self.assertEqual(self.verdict(10), 1)

    def test_a_rerun_shard_replaces_its_own_earlier_result_only(self):
        owner = next(shard for shard in ci_engine.private_shards(1)
                     if any(1 in indices for _, indices in ci_engine.shard_modes(shard, 1)))
        self.write_shards(failed=("private-window-1",))
        self.write_shards(attempt=2, shards=[owner])
        self.assertEqual(self.verdict(), 0)
        self.write_shards(attempt=10, shards=[owner], failed=("private-window-1",))
        self.assertEqual(self.verdict(), 1)

    def test_the_job_runs_after_a_failed_shard_and_reads_the_uploaded_results(self):
        job = workflow_job("private-window")
        self.assertIn("needs: [plan, private-probes]", job)
        self.assertIn('test "$PROBE_RESULT" = success', job)
        private = workflow_job("private-probes")
        self.assertIn("needs: [plan, engine-bundle]", private)
        self.assertIn("uses: ./.github/workflows/ci-engine.yml", private)
        self.assertIn("shards: ${{ needs.engine-bundle.outputs.private_shards }}", private)
        self.assertNotIn("runners:", private)
        self.assertIn("if: ${{ !cancelled() && needs.plan.outputs.full == 'true' }}", job)
        self.assertIn("pattern: ci-engine-shard-private-*", job)
        self.assertIn("ci_engine.py private-window-verdict build/ci/engine-shards", job)
        shard_job = (ROOT / ".github/workflows/ci-engine.yml").read_text()
        action = (ROOT / ".github/actions/ci-evidence/action.yml").read_text()
        self.assertIn("stage: engine-shard-${{ matrix.shard }}", shard_job)
        self.assertIn("format('ci-{0}-{1}-{2}', inputs.stage, github.run_id, github.run_attempt)", action)
        self.assertIsNotNone(ci_engine.SHARD_EVIDENCE.fullmatch("ci-engine-shard-private-1-50370280566-1"))


    def test_three_private_only_rounds_run_sequentially_on_one_mac_and_nightly_keeps_combined(self):
        self.assertEqual(ci_engine.private_shards(1), ["private-1"])
        self.assertEqual(ci_engine.private_shards(3), ["private-1"])
        self.assertEqual(ci_engine.private_shards(10), ["private-1", "private-2", "private-3", "private-4"])
        self.assertEqual(ci_engine.shard_modes("private-1", 1), [("private-window", range(1, 4, 1))])
        combined = [
            (mode, list(indexes))
            for shard in ci_engine.engine_shards(3)
            for mode, indexes in ci_engine.shard_modes(shard, 3, include_combined_private=True)
            if mode == "private-window-combined"
        ]
        self.assertEqual(combined, [("private-window-combined", [1])])
        regular = [
            mode
            for shard in ci_engine.engine_shards(1)
            for mode, _ in ci_engine.shard_modes(shard, 1, include_combined_private=False)
            if mode == "private-window-combined"
        ]
        self.assertEqual(regular, [])

    def test_single_artifact_flat_download_is_accepted_and_enforced(self):
        """actions/download-artifact extracts a single pattern match directly into path/commands.json."""
        commands = [
            {"name": f"private-window-{index}", "status": 0, "seconds": 1.0}
            for index in (1, 2, 3)
        ]
        report = self.evidence / "commands.json"
        report.write_text(json.dumps(commands))
        self.assertEqual(self.verdict(1), 0)
        self.assertEqual(
            ci_engine.private_window_results(self.evidence, 1),
            {"private-window-1": "passed", "private-window-2": "passed", "private-window-3": "passed"},
        )
        commands[1]["status"] = 1
        report.write_text(json.dumps(commands))
        self.assertEqual(self.verdict(1), 1)
        self.assertEqual(ci_engine.private_window_results(self.evidence, 1)["private-window-2"], "failed")
        report.write_text("{")
        self.assertEqual(self.verdict(1), 1)

    def test_every_engine_shard_report_filename_matches_upload_and_verdict_reader(self):
        """Exact report filenames written by private-1 and engine-1..4 match ci-engine.yml and private-window-verdict."""
        shard_workflow = (ROOT / ".github/workflows/ci-engine.yml").read_text()
        self.assertIn("path: build/ci/engine-shard-${{ matrix.shard }}/commands.json", shard_workflow)
        self.assertIn(
            "name: ci-engine-shard-${{ matrix.shard }}-${{ github.run_id }}-${{ github.run_attempt }}",
            shard_workflow,
        )
        all_shards = [*ci_engine.private_shards(1), *ci_engine.engine_shards(1)]
        self.assertEqual(all_shards, ["private-1", "engine-1", "engine-2", "engine-3", "engine-4"])
        fake_root = self.root / "repo"
        fake_root.mkdir()
        written_reports: dict[str, Path] = {}
        with patch.object(ci_support, "ROOT", fake_root):
            for shard in all_shards:
                checks = ci_support.Commands(f"engine-shard-{shard}")
                checks.results = [
                    {"name": f"{mode}-{index}", "command": ["probe"], "status": 0, "seconds": 1.0}
                    for mode, indexes in ci_engine.shard_modes(shard, 1)
                    for index in indexes
                ]
                checks.write_reports()
                expected = fake_root / "build/ci" / f"engine-shard-{shard}" / "commands.json"
                self.assertTrue(expected.is_file(), f"Missing commands.json for shard {shard}")
                written_reports[shard] = expected
        # Single-shard flat download layout (what actions/download-artifact creates for private-1 alone).
        flat_dir = self.root / "flat"
        flat_dir.mkdir()
        (flat_dir / "commands.json").write_text(written_reports["private-1"].read_text())
        self.assertEqual(
            ci_engine.private_window_results(flat_dir, 1),
            {"private-window-1": "passed", "private-window-2": "passed", "private-window-3": "passed"},
        )
        # Multi-artifact subdirectory layout: private-1 is read, engine-1..4 are ignored by private-window-verdict.
        multi_dir = self.root / "multi"
        multi_dir.mkdir()
        for shard, report in written_reports.items():
            artifact_dir = multi_dir / f"ci-engine-shard-{shard}-52691594685-1"
            artifact_dir.mkdir()
            (artifact_dir / "commands.json").write_text(report.read_text())
        self.assertEqual(
            ci_engine.private_window_results(multi_dir, 1),
            {"private-window-1": "passed", "private-window-2": "passed", "private-window-3": "passed"},
        )
        # General engine shards alone never satisfy private-window-verdict.
        engine_only_dir = self.root / "engine-only"
        engine_only_dir.mkdir()
        for shard in ci_engine.engine_shards(1):
            artifact_dir = engine_only_dir / f"ci-engine-shard-{shard}-52691594685-1"
            artifact_dir.mkdir()
            (artifact_dir / "commands.json").write_text(written_reports[shard].read_text())
        self.assertEqual(
            ci_engine.private_window_results(engine_only_dir, 1),
            {"private-window-1": "missing", "private-window-2": "missing", "private-window-3": "missing"},
        )


if __name__ == "__main__":
    unittest.main()
