# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The full native pipeline runs once per merge, in the merge queue."""

import importlib.util
import io
import json
import os
from contextlib import redirect_stdout
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))


def load_script(name):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), ROOT / "scripts" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


PLAN = load_script("ci-plan")
GATE = load_script("ci-gate")
RELEASE_CI = load_script("check-release-ci")

REVISION = "a" * 40
QUEUE_BRANCH = "gh-readonly-queue/production/pr-3838-" + "b" * 40
SUCCESS = {"status": "completed", "conclusion": "success"}


def queue_run(**changes):
    # Field names and values match a real merge_group run of source-checks.yml from the API.
    run = {"id": 7, "head_sha": REVISION, "head_branch": QUEUE_BRANCH, "event": "merge_group",
           "status": "completed", "conclusion": "success"}
    return dict(run, **changes)


def push_run(**changes):
    run = {"id": 8, "head_sha": REVISION, "head_branch": "production", "event": "push",
           "status": "completed", "conclusion": "success"}
    return dict(run, **changes)


def jobs(*names):
    return {"jobs": [dict(SUCCESS, name=name) for name in names]}


class QueueRunReleaseGateTests(unittest.TestCase):
    def test_queue_runs_accept_completed_or_in_progress_exact_head_commits_on_a_queue_branch(self):
        self.assertEqual(RELEASE_CI.queue_runs({"workflow_runs": [queue_run()]}, REVISION), [queue_run()])
        in_progress = queue_run(status="in_progress")
        self.assertEqual(RELEASE_CI.queue_runs({"workflow_runs": [in_progress]}, REVISION), [])
        self.assertEqual(
            RELEASE_CI.queue_runs({"workflow_runs": [in_progress]}, REVISION, allow_in_progress=True),
            [in_progress],
        )
        for change in ({"head_sha": "c" * 40}, {"event": "push"}, {"event": "pull_request"},
                       {"status": "queued"}, {"head_branch": "production"},
                       {"head_branch": "gh-readonly-queue/other/pr-1-" + "b" * 40},
                       {"head_branch": QUEUE_BRANCH + "-extra"}, {"head_branch": None},
                       {"id": 0}, {"id": "7"}):
            with self.subTest(change=change):
                self.assertEqual(
                    RELEASE_CI.queue_runs({"workflow_runs": [queue_run(**change)]}, REVISION, allow_in_progress=True),
                    [],
                )

    def test_in_progress_queue_run_acceptance_depends_on_ci_required_job(self):
        running = queue_run(status="in_progress")
        with patch.object(RELEASE_CI, "api", side_effect=[{"workflow_runs": [running]}, jobs("CI required")]) as api:
            self.assertEqual(RELEASE_CI.require_queue_run("arcusis/shaar", REVISION), 7)
        self.assertNotIn("status=completed", api.call_args_list[0].args[0])
        for label, job_response in (
            ("gate-pending", {"jobs": [dict(name="CI required", status="in_progress", conclusion=None)]}),
            ("gate-failed", {"jobs": [dict(name="CI required", status="completed", conclusion="failure")]}),
        ):
            with self.subTest(case=label), patch.object(
                RELEASE_CI, "api", side_effect=[{"workflow_runs": [running]}, job_response]
            ), self.assertRaises(ValueError):
                RELEASE_CI.require_queue_run("arcusis/shaar", REVISION)
        wrong_commit = queue_run(status="in_progress", head_sha="c" * 40)
        with patch.object(RELEASE_CI, "api", side_effect=[{"workflow_runs": [wrong_commit]}]), self.assertRaises(ValueError):
            RELEASE_CI.require_queue_run("arcusis/shaar", REVISION)

    def test_queue_run_with_a_successful_gate_job_satisfies_source_checks(self):
        responses = [{"workflow_runs": [queue_run()]}, jobs("CI required", "Optional checks")]
        with patch.object(RELEASE_CI, "api", side_effect=responses) as api:
            self.assertEqual(RELEASE_CI.require_source_checks("arcusis/shaar", REVISION), 7)
        first = api.call_args_list[0].args[0]
        self.assertIn(f"head_sha={REVISION}&event=merge_group&status=completed", first)
        self.assertNotIn("branch=production", first)

    def test_release_requires_optional_checks_finished_and_green(self):
        # Still running: an in-progress queue run is rejected even when CI required already passed.
        running = queue_run(status="in_progress")
        with patch.object(RELEASE_CI, "api", side_effect=[{"workflow_runs": [running]}, {"workflow_runs": []}]):
            with self.assertRaisesRegex(ValueError, "No successful merge-queue or full production"):
                RELEASE_CI.require_source_checks("arcusis/shaar", REVISION)
        # Still running, red, or missing Optional checks on a completed queue run are all rejected.
        cases = (
            ("still-running-in-progress", {"jobs": [
                dict(SUCCESS, name="CI required"),
                {"name": "Optional checks", "status": "in_progress", "conclusion": None},
            ]}),
            ("still-running-queued", {"jobs": [
                dict(SUCCESS, name="CI required"),
                {"name": "Optional checks", "status": "queued", "conclusion": None},
            ]}),
            ("red-failure", {"jobs": [
                dict(SUCCESS, name="CI required"),
                {"name": "Optional checks", "status": "completed", "conclusion": "failure"},
            ]}),
            ("red-timed-out", {"jobs": [
                dict(SUCCESS, name="CI required"),
                {"name": "Optional checks", "status": "completed", "conclusion": "timed_out"},
            ]}),
            ("red-cancelled", {"jobs": [
                dict(SUCCESS, name="CI required"),
                {"name": "Optional checks", "status": "completed", "conclusion": "cancelled"},
            ]}),
            ("missing", jobs("CI required")),
        )
        for label, job_response in cases:
            with self.subTest(case=label):
                responses = [{"workflow_runs": [queue_run()]}, job_response, {"workflow_runs": []}]
                with patch.object(RELEASE_CI, "api", side_effect=responses):
                    with self.assertRaisesRegex(ValueError, "No successful merge-queue or full production"):
                        RELEASE_CI.require_source_checks("arcusis/shaar", REVISION)
        # Missing Optional checks on a full production push fallback is also rejected.
        fallback_missing = [{"workflow_runs": []}, {"workflow_runs": [push_run()]},
                            jobs("CI required", RELEASE_CI.FULL_PIPELINE_JOB)]
        with patch.object(RELEASE_CI, "api", side_effect=fallback_missing):
            with self.assertRaisesRegex(ValueError, "No successful merge-queue or full production"):
                RELEASE_CI.require_source_checks("arcusis/shaar", REVISION)

    def test_failed_queue_gate_falls_back_to_a_production_push_that_ran_everything(self):
        failed_gate = {"jobs": [dict(name="CI required", status="completed", conclusion="failure")]}
        responses = [{"workflow_runs": [queue_run()]}, failed_gate,
                     {"workflow_runs": [push_run()]},
                     jobs("CI required", "Optional checks", RELEASE_CI.FULL_PIPELINE_JOB)]
        with patch.object(RELEASE_CI, "api", side_effect=responses):
            self.assertEqual(RELEASE_CI.require_source_checks("arcusis/shaar", REVISION), 8)

    def test_pr_results_never_replace_the_full_production_job(self):
        responses = [{"workflow_runs": []}, {"workflow_runs": [push_run()]},
                     jobs("CI required", "Compile Swift tests", "Swift unit tests (early warning)")]
        with patch.object(RELEASE_CI, "api", side_effect=responses), self.assertRaises(ValueError):
            RELEASE_CI.require_source_checks("arcusis/shaar", REVISION)
        build = (ROOT / ".github/workflows/ci-build.yml").read_text()
        self.assertIn("name: " + RELEASE_CI.FULL_PIPELINE_JOB.split(" / ")[1] + "${{ matrix.shard != 'all' && format(' ({0}/3)', matrix.shard)", build)
        self.assertIn('inputs.split_unit_tests && \'["1","2","3"]\'', build)
        self.assertIn("unit-profiles-${{ github.run_id }}-3", build)

    def test_reduced_production_push_alone_does_not_satisfy_source_checks(self):
        responses = [{"workflow_runs": []}, {"workflow_runs": [push_run()]}, jobs("CI required", "Shipping bundle")]
        with patch.object(RELEASE_CI, "api", side_effect=responses):
            with self.assertRaisesRegex(ValueError, "No successful merge-queue or full production"):
                RELEASE_CI.require_source_checks("arcusis/shaar", REVISION)

    def test_queue_run_for_another_commit_is_ignored(self):
        responses = [{"workflow_runs": [queue_run(head_sha="c" * 40)]}, {"workflow_runs": []}]
        with patch.object(RELEASE_CI, "api", side_effect=responses):
            with self.assertRaises(ValueError):
                RELEASE_CI.require_source_checks("arcusis/shaar", REVISION)

    def test_malformed_queue_responses_are_rejected(self):
        for response in (None, [], {"workflow_runs": None}, {"workflow_runs": [None]}):
            with patch.object(RELEASE_CI, "api", return_value=response):
                with self.assertRaisesRegex(ValueError, "Invalid GitHub API response"):
                    RELEASE_CI.require_source_checks("arcusis/shaar", REVISION)

    def test_queue_only_mode_reports_the_run_and_never_accepts_a_push_run(self):
        arguments = ["--repository", "arcusis/shaar", "--revision", REVISION, "--queue-only"]
        with patch.object(RELEASE_CI, "api", side_effect=[{"workflow_runs": [queue_run()]}, jobs("CI required")]):
            with patch.object(sys, "argv", ["check-release-ci.py", *arguments]):
                output = io.StringIO()
                with redirect_stdout(output):
                    self.assertEqual(RELEASE_CI.main(), 0)
        self.assertIn("actions/runs/7", output.getvalue())
        with patch.object(RELEASE_CI, "api", return_value={"workflow_runs": [push_run()]}) as api:
            with patch.object(sys, "argv", ["check-release-ci.py", *arguments]):
                with redirect_stdout(io.StringIO()):
                    self.assertEqual(RELEASE_CI.main(), 1)
        self.assertEqual(api.call_count, 1)

    def test_only_a_verified_queue_run_can_supply_the_production_summary(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "output"
            args = ["check-release-ci.py", "--repository", "arcusis/shaar", "--revision", REVISION,
                    "--queue-only", "--queue-output", str(path)]
            with patch.object(sys, "argv", args), redirect_stdout(io.StringIO()):
                for names in ([], ["CI required"]):
                    responses = [{"workflow_runs": [queue_run()]}, jobs(*names)]
                    with patch.object(RELEASE_CI, "api", side_effect=responses):
                        self.assertEqual(RELEASE_CI.main(), int(not names))
                    self.assertEqual(path.exists(), bool(names))
            self.assertEqual(path.read_text(), "run_id=7\n")

    def test_queue_only_mode_requires_an_exact_revision(self):
        with patch.object(sys, "argv", ["check-release-ci.py", "--repository", "arcusis/shaar",
                                        "--revision", "main", "--queue-only"]):
            with redirect_stdout(io.StringIO()):
                self.assertEqual(RELEASE_CI.main(), 1)

    def test_release_still_requires_swift_security_and_zero_alerts(self):
        responses = [{"workflow_runs": [queue_run()]}, jobs("CI required", "Optional checks"),
                     {"workflow_runs": [push_run(id=9, event="schedule")]}, jobs("Swift security required"),
                     [{"number": 1}]]
        with patch.object(RELEASE_CI, "api", side_effect=responses):
            with self.assertRaisesRegex(ValueError, "open code-scanning"):
                RELEASE_CI.require_release_ci("arcusis/shaar", REVISION)
        responses = [{"workflow_runs": [queue_run()]}, jobs("CI required", "Optional checks"), {"workflow_runs": []}]
        with patch.object(RELEASE_CI, "api", side_effect=responses):
            with self.assertRaisesRegex(ValueError, "No successful production swift-security.yml"):
                RELEASE_CI.require_release_ci("arcusis/shaar", REVISION)


class ProductionPushPlanTests(unittest.TestCase):
    def run_plan(self, queue_verified, ref="refs/heads/production", event_name="push"):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "event.json").write_text(json.dumps({"before": "b" * 40}))
            env = {"GITHUB_EVENT_PATH": str(root / "event.json"), "GITHUB_EVENT_NAME": event_name,
                   "GITHUB_REF": ref, "GITHUB_SHA": "c" * 40, "GITHUB_OUTPUT": str(root / "output"),
                   "GITHUB_STEP_SUMMARY": str(root / "summary"), "CI_QUEUE_VERIFIED": queue_verified}
            with patch.dict(os.environ, env), patch.object(PLAN.subprocess, "run") as command:
                command.return_value.returncode = 128
                self.assertEqual(PLAN.main(), 0)
            return dict(line.split("=", 1) for line in (root / "output").read_text().splitlines())

    def test_verified_production_push_selects_only_what_it_uniquely_needs(self):
        output = self.run_plan("true")
        self.assertEqual(output["queue_verified"], "true")
        for name in ("full", "website", "abi_contract", "shipping_guard"):
            self.assertEqual(output[name], "false", name)
        self.assertEqual(output["swift"], "true")

    def test_unverified_production_push_selects_the_full_pipeline(self):
        for value in ("false", ""):
            output = self.run_plan(value)
            self.assertEqual(output["queue_verified"], "false")
            self.assertEqual((output["full"], output["website"]), ("true", "true"))

    def test_a_run_by_hand_also_builds_for_codeql_and_tries_normal_browsing(self):
        with patch.object(PLAN.subprocess, "check_output", return_value="b" * 40 + "\n"):
            by_hand = self.run_plan("", ref="refs/heads/topic", event_name="workflow_dispatch")
        self.assertEqual((by_hand["full"], by_hand["shipping_guard"]), ("true", "true"))
        self.assertEqual(self.run_plan("", event_name="merge_group")["shipping_guard"], "true")
        workflow = (ROOT / ".github/workflows/source-checks.yml").read_text()
        events = """contains(fromJSON('["pull_request", "merge_group", "workflow_dispatch"]'), github.event_name)"""
        browsing = workflow.split("\n  localization:\n", 1)[1].split("\n  engine-bundle:", 1)[0]
        self.assertIn("browsing: ${{ steps.browsing.outcome }}", browsing)
        self.assertIn("ci-stage.py basic-browsing --reuse-local-bundle", browsing)
        self.assertIn(events, browsing)
        self.assertIn("CI_BROWSING: ${{ needs.plan.outputs.full == 'true' && " + events, workflow)

    def test_only_production_pushes_reuse_a_queue_run(self):
        self.assertTrue(PLAN.reuses_queue_run("push", "refs/heads/production", True))
        self.assertFalse(PLAN.reuses_queue_run("push", "refs/heads/production", False))
        self.assertFalse(PLAN.reuses_queue_run("push", "refs/heads/feat/native-x", True))
        for event in ("schedule", "workflow_dispatch", "merge_group", "pull_request"):
            self.assertFalse(PLAN.reuses_queue_run(event, "refs/heads/production", True))
        self.assertEqual(self.run_plan("true", ref="refs/heads/feat/native-x")["full"], "true")
        self.assertEqual(self.run_plan("true", event_name="schedule")["queue_verified"], "false")

    def test_queue_verified_flag_rejects_unknown_values(self):
        self.assertEqual([PLAN.queue_verified_flag(value) for value in (None, "", "false", "true")],
                         [False, False, False, True])
        with self.assertRaises(ValueError):
            PLAN.queue_verified_flag("yes")


class RepositoryMetadataSelectionTests(unittest.TestCase):
    def test_github_templates_and_settings_do_not_select_native_stages(self):
        for path in (".github/ISSUE_TEMPLATE/bug_report.yml", ".github/pull_request_template.md",
                     ".github/dependabot.yml", ".github/production-ruleset.json"):
            with self.subTest(path=path):
                self.assertEqual(PLAN.select_stages([path], "merge_group"), (False, False))
        self.assertEqual(PLAN.select_stages([".github/dependabot.yml", "Sources/App.swift"], "merge_group"),
                         (True, False))
        for path in (".github/workflows/source-checks.yml", ".github/actions/ci-setup/action.yml"):
            self.assertTrue(PLAN.select_stages([path], "merge_group")[0], path)


class GateForReusedQueueRunTests(unittest.TestCase):
    def reused_results(self):
        return {"plan": {"result": "success"}, "codeql": {"result": "success"},
                "shipping": {"result": "success"}, "fast": {"result": "skipped"},
                "dependency-review": {"result": "skipped"}}

    def test_reused_run_expects_code_scanning_and_shipping_only(self):
        needs = self.reused_results()
        self.assertEqual(GATE.gate_errors(needs, False, False, queue_verified=True), [])
        for stage in ("plan", "codeql", "shipping"):
            for result in ("failure", "cancelled", "skipped"):
                broken = {name: dict(item) for name, item in needs.items()}
                broken[stage]["result"] = result
                with self.subTest(stage=stage, result=result):
                    self.assertTrue(GATE.gate_errors(broken, False, False, queue_verified=True))
        needs["fast"]["result"] = "failure"
        self.assertTrue(GATE.gate_errors(needs, False, False, queue_verified=True))

    def test_skipped_fast_gates_still_fail_an_ordinary_run(self):
        needs = self.reused_results()
        self.assertIn("fast: skipped", GATE.gate_errors(needs, False, False))
        self.assertIn("dependency-review: skipped", GATE.gate_errors(needs, False, False))


class WorkflowWiringTests(unittest.TestCase):
    def source_checks(self):
        return (ROOT / ".github/workflows/source-checks.yml").read_text()

    def test_quick_checks_and_ews_start_together_but_only_quick_checks_gate_the_pr(self):
        workflow = self.source_checks()

        def job(name):
            return workflow.split(f"\n  {name}:\n", 1)[1].split("\n\n  ", 1)[0]

        required = job("required")
        for name in ("fast", "python-tests", "swift-compile", "swift-ews"):
            self.assertIn("    needs: plan\n", job(name))
            self.assertEqual(name in required, name != "swift-ews")
        self.assertIn("CI_QUICK: ${{ needs.plan.outputs.quick }}", required)
        self.assertIn("if: needs.plan.outputs.quick == 'true'", job("swift-ews"))
        self.assertIn("scripts/ci-stage.py unit", job("swift-ews"))
        self.assertIn("scripts/ci-stage.py swift-compile", job("swift-compile"))
        self.assertNotIn("scripts/ci-stage.py unit", job("swift-compile"))
        for name in ("fast", "python-tests", "swift-compile"):
            self.assertIn("needs.plan.outputs.quick == 'true'", job(name))
        self.assertIn("needs.plan.outputs.quick != 'true'", job("fast"))
        self.assertIn("scripts/ci-checks.py --skip-python", job("fast"))
        self.assertIn("if: needs.plan.outputs.full == 'true'", job("build"))

    def test_quick_lane_plan_for_five_pr_types(self):
        cases = (
            ("text-only", b"Notebook/Release_And_CI/CI_Speed_Plan.md\0", False, False, "false", "false", PLAN.load_pin().runner),
            ("website-only", b"website/src/Page.svelte\0", False, False, "false", "true", PLAN.load_pin().runner),
            ("draft", b"Sources/App.swift\0", True, False, "false", "false", PLAN.load_pin().runner),
            ("native", b"Sources/App.swift\0", False, False, "true", "false", PLAN.load_pin().runner),
            ("native-fork", b"Sources/App.swift\0", False, True, "true", "false", "macos-26"),
        )
        for label, diff_bytes, draft, fork, expected_quick, expected_website, expected_runner in cases:
            with self.subTest(pr_type=label), tempfile.TemporaryDirectory() as directory:
                root_dir = Path(directory)
                event = {"pull_request": {"draft": draft, "base": {"sha": "b" * 40}, "head": {"repo": {"fork": fork}}}}
                (root_dir / "event.json").write_text(json.dumps(event))
                env = {
                    "GITHUB_EVENT_PATH": str(root_dir / "event.json"),
                    "GITHUB_EVENT_NAME": "pull_request",
                    "GITHUB_SHA": "c" * 40,
                    "GITHUB_OUTPUT": str(root_dir / "output"),
                    "GITHUB_STEP_SUMMARY": str(root_dir / "summary"),
                }
                with patch.dict(os.environ, env, clear=True), patch.object(PLAN.subprocess, "run") as command:
                    command.return_value.returncode = 0
                    command.return_value.stdout = diff_bytes
                    self.assertEqual(PLAN.main(), 0)
                output = (root_dir / "output").read_text()
                self.assertIn(f"quick={expected_quick}\n", output)
                self.assertIn("full=false\n", output)
                self.assertIn(f"website={expected_website}\n", output)
                self.assertIn(f"xcode_runner={expected_runner}\n", output)

    def test_native_pr_fails_without_swift_compile_and_text_only_pr_passes_without_it(self):
        base_needs = {name: {"result": "success"} for name in ("plan", "fast", "dependency-review", "codeql")}
        native_needs = {**base_needs, "python-tests": {"result": "success"}, "swift-compile": {"result": "skipped"}}
        self.assertEqual(GATE.gate_errors(native_needs, False, False, quick=True), ["swift-compile: skipped"])
        del native_needs["swift-compile"]
        self.assertEqual(GATE.gate_errors(native_needs, False, False, quick=True), ["swift-compile: missing"])
        text_needs = {**base_needs, "python-tests": {"result": "skipped"}, "swift-compile": {"result": "skipped"}}
        self.assertEqual(GATE.gate_errors(text_needs, False, False, quick=False), [])
        del text_needs["swift-compile"]
        self.assertEqual(GATE.gate_errors(text_needs, False, False, quick=False), [])

    def test_quick_checks_block_even_if_a_repository_variable_names_them(self):
        jobs = {"plan", "fast", "dependency-review", "codeql", "python-tests", "swift-compile"}
        needs = {name: {"result": "success"} for name in jobs}
        needs["build"] = {"result": "skipped"}
        advisory = {"fast", "swift-compile", "python-tests"}
        for stage in advisory:
            for result in ("success", "failure", "cancelled", "skipped", "missing"):
                with self.subTest(stage=stage, result=result):
                    candidate = dict(needs)
                    if result == "missing":
                        del candidate[stage]
                    else:
                        candidate[stage] = {"result": result}
                    errors = GATE.gate_errors(candidate, False, False, quick=True, advisory=advisory)
                    self.assertEqual(errors, [] if result == "success" else [f"{stage}: {result}"])

    def test_optional_jobs_do_not_delay_ci_required_and_report_in_optional_checks(self):
        workflow = self.source_checks()

        def job(name):
            return workflow.split(f"\n  {name}:\n", 1)[1].split("\n\n  ", 1)[0]

        required = job("required")
        optional = job("optional-checks")
        for stage in ("visuals", "localization-captures", "engine"):
            self.assertNotIn(f", {stage},", required)
            self.assertIn(stage, optional)
        self.assertIn("private-window", required)
        self.assertIn("name: Optional checks", optional)

    def test_relaunch_probe_runs_only_for_updater_changes_or_nightly_manual_production_push(self):
        updater_files = (
            "Sources/ArcusisBrowser/AppUpdater.swift",
            "Sources/BrowserCore/UpdateFeed.swift",
            "scripts/build-relaunch-test-app.sh",
            "scripts/ci-sparkle.py",
            "scripts/probe-sparkle-relaunch.py",
            "scripts/sparkle_fixture.py",
            "scripts/sparkle_relaunch_driver.m",
            "scripts/sparkle-fixture.json",
            "scripts/bundle-app.sh",
            "Package.swift",
            "Package.resolved",
        )
        for path in updater_files:
            with self.subTest(updater_path=path):
                self.assertTrue(PLAN.needs_relaunch_probe([path], "merge_group", "refs/heads/gh-readonly-queue/production/pr-1"))
                self.assertTrue(PLAN.needs_relaunch_probe([path], "pull_request", "refs/pull/1/merge"))
        unrelated = ["Sources/ArcusisBrowser/BrowserWindow.swift"]
        self.assertFalse(PLAN.needs_relaunch_probe(unrelated, "merge_group", "refs/heads/gh-readonly-queue/production/pr-1"))
        self.assertFalse(PLAN.needs_relaunch_probe(unrelated, "pull_request", "refs/pull/1/merge"))
        self.assertFalse(PLAN.needs_relaunch_probe(unrelated, "push", "refs/heads/feat/other"))
        self.assertTrue(PLAN.needs_relaunch_probe(None, "merge_group", "refs/heads/gh-readonly-queue/production/pr-1"))
        self.assertTrue(PLAN.needs_relaunch_probe(unrelated, "schedule", "refs/heads/production"))
        self.assertTrue(PLAN.needs_relaunch_probe(unrelated, "workflow_dispatch", "refs/heads/feat/other"))
        self.assertTrue(PLAN.needs_relaunch_probe(unrelated, "push", "refs/heads/production"))
        shipping = (ROOT / ".github/workflows/ci-shipping.yml").read_text()
        self.assertIn("--skip-relaunch-probe", shipping)
        self.assertIn("relaunch_probe: ${{ needs.plan.outputs.relaunch_probe == 'true' }}", self.source_checks())

    def test_plan_job_looks_up_the_queue_run_with_read_access_and_fails_open(self):
        plan = self.source_checks().split("  inspector-contracts:", 1)[0]
        self.assertIn("actions: read", plan)
        self.assertIn("scripts/check-release-ci.py", plan)
        self.assertIn("--queue-only", plan)
        self.assertIn("github.ref == 'refs/heads/production'", plan)
        self.assertIn("CI_QUEUE_VERIFIED: ${{ steps.queue.outputs.verified }}", plan)
        self.assertIn("else\n            echo \"verified=false\"", plan)

    def test_reused_run_skips_fast_and_dependency_review_but_keeps_shipping(self):
        workflow = self.source_checks()
        for job in ("fast", "dependency-review"):
            section = workflow.split(f"\n  {job}:\n", 1)[1].split("\n\n  ", 1)[0]
            self.assertIn("if: needs.plan.outputs.queue_verified != 'true'", section, job)
        shipping = workflow.split("\n  shipping:\n", 1)[1].split("\n\n  ", 1)[0]
        self.assertIn("needs: [plan, fast, dependency-review]", shipping)
        self.assertIn("needs.plan.outputs.queue_verified == 'true'", shipping)
        self.assertIn("!contains(needs.*.result, 'failure')", shipping)
        self.assertIn("!contains(needs.*.result, 'cancelled')", shipping)
        self.assertIn("CI_QUEUE_VERIFIED: ${{ needs.plan.outputs.queue_verified }}", workflow)

    def test_replaced_queue_run_stops_each_of_its_macos_jobs(self):
        workflow = self.source_checks()
        for job in ("python-tests", "build", "shipping-probe-guard", "debug-tests", "visuals", "text", "localization-captures", "localization",
                    "engine-bundle", "engine", "private-probes", "shaar-engine-simulation", "shipping", "appstore"):
            section = workflow.split(f"\n  {job}:\n", 1)[1].split("\n\n  ", 1)[0]
            with self.subTest(job=job):
                self.assertIn("group: source-checks-${{ github.event_name }}-"
                              f"${{{{ needs.plan.outputs.queue_pr || github.ref }}}}-{job}", section)
                self.assertIn("cancel-in-progress: ${{ github.event_name == 'merge_group' }}", section)

    def test_codeql_and_attestation_still_run_on_production_pushes(self):
        workflow = self.source_checks()
        codeql = workflow.split("\n  codeql:\n", 1)[1].split("\n\n  ", 1)[0]
        self.assertNotIn("if:", codeql)
        shipping = (ROOT / ".github/workflows/ci-shipping.yml").read_text()
        self.assertIn("github.event_name == 'push' && github.ref == 'refs/heads/production'", shipping)

    def test_bundle_inputs_hash_list_is_not_copied_into_workflows(self):
        for path in sorted((ROOT / ".github").rglob("*.yml")):
            with self.subTest(path=path.name):
                text = path.read_text()
                self.assertNotIn("CI_BUNDLE_INPUTS", text)
                self.assertNotIn("'scripts/stage-browser-resources.py'", text)


class StoppedQueueRunTests(unittest.TestCase):
    """A merge queue run stops at its first blocking failure, and that can never merge it."""

    STOPS = (("source-checks.yml", "python-tests"), ("source-checks.yml", "build"), ("source-checks.yml", "text"),
             ("source-checks.yml", "shipping"), ("ci-build.yml", "unit"))

    def section(self, job, file="source-checks.yml"):
        workflow = (ROOT / ".github/workflows" / file).read_text()
        return workflow.split(f"\n  {job}:\n", 1)[1].split("\n\n  ", 1)[0]

    def test_only_a_failed_blocking_stage_of_a_queue_run_stops_it(self):
        for file, stage in self.STOPS:
            with self.subTest(stage=stage):
                section = self.section(f"stop-after-{stage}", file)
                # One job each: with two, the first failure waits for the end of the other job.
                self.assertIn(f"    needs: {stage}\n", section)
                self.assertIn("if: ${{ failure() && github.event_name == 'merge_group' && "
                              f"needs.{stage}.result == 'failure'", section)
                self.assertIn('gh run cancel "$GITHUB_RUN_ID"', section)
                # A forced cancel would also skip CI required.
                self.assertNotIn("force", section)
        for stage in ("python-tests", "shipping"):
            self.assertIn(f"!contains(vars.CI_ADVISORY_STAGES, '{stage}')", self.section(f"stop-after-{stage}"))
        self.assertLessEqual({"build", "text"}, GATE.ALWAYS_BLOCKING)

    def test_only_the_stopping_jobs_may_change_runs(self):
        writers = {path.name: path.read_text().count("actions: write")
                   for path in (ROOT / ".github").rglob("*.yml") if "actions: write" in path.read_text()}
        # The fifth in source-checks.yml allows the called build workflow to have its stopping job.
        self.assertEqual(writers, {"source-checks.yml": 5, "ci-build.yml": 1})
        for file, stage in self.STOPS:
            self.assertIn("    permissions:\n      actions: write\n    steps:",
                          self.section(f"stop-after-{stage}", file))
        self.assertIn("    uses: ./.github/workflows/ci-build.yml\n", self.section("build"))
        self.assertIn("\npermissions:\n  contents: read\njobs:\n",
                      (ROOT / ".github/workflows/ci-build.yml").read_text())

    def test_required_check_runs_in_a_stopped_run_and_fails(self):
        required = self.section("required")
        self.assertIn("    if: always()\n", required)
        stages = required.split("needs: [", 1)[1].split("]", 1)[0].split(", ")
        for failed in ("python-tests", "build", "text", "shipping"):
            for others in ("cancelled", "skipped"):
                needs = {stage: {"result": others} for stage in stages}
                needs["plan"] = {"result": "success"}
                needs[failed] = {"result": "failure"}
                with self.subTest(failed=failed, others=others), tempfile.TemporaryDirectory() as directory:
                    environment = {"CI_NEEDS": json.dumps(needs), "CI_FULL": "true", "CI_NIGHTLY": "false",
                                   "CI_ADVISORY_STAGES": "engine,visuals,localization-captures",
                                   "GITHUB_STEP_SUMMARY": str(Path(directory) / "summary")}
                    with patch.dict(os.environ, environment, clear=True), redirect_stdout(io.StringIO()) as log:
                        self.assertEqual(GATE.main(), 1)
                    self.assertIn(f"{failed}: failure\n", log.getvalue())


class BundleBindingTests(unittest.TestCase):
    def test_bundle_is_bound_by_the_git_tree_not_a_second_hash_of_its_files(self):
        engine = load_script("ci_engine")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "ThirdParty/ChromiumEngine").mkdir(parents=True)
            (root / "ThirdParty/ChromiumEngine/pin.json").write_text(json.dumps({"sha256": "e" * 64}))
            env = {"CI_SOURCE_TREE": "a" * 40, "CI_TOOLCHAIN_ID": "toolchain"}
            with patch.dict(os.environ, env):
                self.assertEqual(engine.context(root),
                                 {"sourceTree": "a" * 40, "toolchain": "toolchain", "engine": "e" * 64})


if __name__ == "__main__":
    unittest.main()
