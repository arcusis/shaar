# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The nightly window tests, the skip of an unchanged night and the issue for a red one."""

import importlib.util
from contextlib import redirect_stdout
import io
from pathlib import Path
import re
import sys
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
WORKFLOWS = ROOT / ".github/workflows"
sys.path.insert(0, str(ROOT / "scripts"))


def load_script(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


PLAN = load_script("nightly_plan")
REPORT = load_script("nightly_report")
HEAD = "a" * 40
OLDER = "b" * 40


def marker(**run):
    return {"expired": False, "workflow_run": dict({"head_branch": "production", "repository_id": 1,
                                                    "head_repository_id": 1}, **run)}


class NightlyPlanTests(unittest.TestCase):
    def plan(self, artifacts, commit=HEAD):
        with patch.object(PLAN, "newest_production_run", return_value=7), \
                patch.object(PLAN, "candidate_metadata", return_value={"headSha": commit}), \
                patch.object(PLAN, "github_api", return_value={"artifacts": artifacts}), \
                redirect_stdout(io.StringIO()):
            return PLAN.plan("o/r", HEAD)

    def test_an_app_without_a_green_night_is_tested(self):
        self.assertEqual(self.plan([]), {"needed": "true", "candidate_run": "7", "commit": HEAD})

    def test_the_same_app_is_not_tested_again(self):
        self.assertEqual(self.plan([marker()])["needed"], "false")
        self.assertEqual(self.plan([marker()], commit=OLDER)["needed"], "false")

    def test_a_marker_of_a_fork_another_branch_or_an_expired_one_does_not_count(self):
        for artifact in (marker(head_repository_id=2), marker(head_branch="topic"), dict(marker(), expired=True)):
            self.assertEqual(self.plan([artifact])["needed"], "true", artifact)


class NightlyReportTests(unittest.TestCase):
    def sync(self, conclusions, issue):
        sent = []

        def last_run(repository, workflow):
            return {"conclusion": conclusions.get(workflow, "success"), "created_at": "2030-01-02T22:17:00Z",
                    "head_sha": HEAD, "html_url": f"https://example.invalid/{workflow}"}

        with patch.object(REPORT, "last_scheduled_run", last_run), \
                patch.object(REPORT, "open_issue", return_value=issue), \
                patch.object(REPORT, "send", lambda method, path, payload: sent.append((method, path, payload))):
            REPORT.sync("o/r", ["somebody"])
        return sent

    def test_a_red_night_opens_the_issue_once(self):
        ((method, path, payload),) = self.sync({"nightly.yml": "failure"}, None)
        self.assertEqual((method, path), ("POST", "repos/o/r/issues"))
        self.assertIn("Window tests on macOS 26 and 27: failure", payload["body"])
        self.assertEqual(payload["assignees"], ["somebody"])
        self.assertEqual(self.sync({"nightly.yml": "failure"}, {"number": 3, "body": payload["body"]}), [])

    def test_a_cancelled_night_is_red_and_updates_the_issue_with_a_comment(self):
        sent = self.sync({"swift-security.yml": "cancelled"}, {"number": 3, "body": "older"})
        self.assertEqual([(method, path) for method, path, _ in sent],
                         [("POST", "repos/o/r/issues/3/comments"), ("PATCH", "repos/o/r/issues/3")])

    def test_green_nights_close_the_issue(self):
        sent = self.sync({}, {"number": 3, "body": "older"})
        self.assertEqual(sent[-1], ("PATCH", "repos/o/r/issues/3", {"state": "closed"}))
        self.assertEqual(self.sync({}, None), [])


class NightlyWorkflowTests(unittest.TestCase):
    def test_every_scheduled_workflow_that_is_reported_has_a_schedule_and_starts_the_report(self):
        report = (WORKFLOWS / "nightly-report.yml").read_text()
        watched = re.search(r"workflows: \[(.+)\]", report).group(1).split(", ")
        names = []
        for workflow in REPORT.WORKFLOWS:
            text = (WORKFLOWS / workflow).read_text()
            self.assertIn("\n  schedule:\n", text, workflow)
            names.append(re.search(r"^name: (.+)$", text, re.MULTILINE).group(1))
        self.assertEqual(sorted(watched), sorted(names))

    def test_the_night_takes_macos_26_and_27_with_coverage_and_leaves_macs_for_the_queue(self):
        nightly = (WORKFLOWS / "nightly.yml").read_text()
        window_26 = nightly.split("\n  window_26:\n", 1)[1].split("\n  window:\n", 1)[0]
        window_27 = nightly.split("\n  window:\n", 1)[1].split("\n  passed:\n", 1)[0]
        for job, runner in ((window_26, "macos-26"), (window_27, "xcode-27")):
            for line in ("uses: ./.github/workflows/real-window.yml", f"runner: {runner}", "build: candidate",
                         "check_coverage: true", "max_parallel: 6"):
                self.assertIn(line, job)

    def test_real_window_runs_release_gate_coverage_and_isolates_runner_artifacts(self):
        workflow = (WORKFLOWS / "real-window.yml").read_text()
        test_job = workflow.split("\n  test:\n", 1)[1].split("\n  verify:\n", 1)[0]
        verify_job = workflow.split("\n  verify:\n", 1)[1].split("\n  signed:\n", 1)[0]
        self.assertIn("check_coverage:\n        type: boolean", workflow)
        self.assertIn("real-window-${{ matrix.build }}-${{ matrix.shard.name }}-${{ needs.select.outputs.runner }}-",
                      test_job)
        self.assertIn("pattern: real-window-*-${{ needs.select.outputs.runner }}-${{ github.run_id }}-*",
                      verify_job)
        self.assertIn(
            "if: ${{ !cancelled() && inputs.check_coverage && needs.select.outputs.full_run == 'true' }}",
            verify_job,
        )
        self.assertIn('--runner "$RUNNER"', verify_job)
        self.assertIn(
            'python3 scripts/real_window/release_gate.py coverage --result build/real-window-result.json --runner "$RUNNER"',
            verify_job,
        )
        self.assertIn(
            "name: ${{ inputs.check_coverage && format('verified-real-window-{0}-{1}-{2}', "
            "needs.select.outputs.runner, github.run_id, github.run_attempt) || "
            "format('verified-real-window-{0}-{1}', github.run_id, github.run_attempt) }}",
            verify_job,
        )

    def test_no_workflow_checks_event_name_against_workflow_call(self):
        # In a called workflow, github.event_name is the caller's event (e.g. schedule or
        # workflow_dispatch), never 'workflow_call'.
        bad = re.compile(
            r"event_name\s*[!=]=\s*['\"]workflow_call['\"]"
            r"|['\"]workflow_call['\"]\s*[!=]=\s*(?:github\.)?event_name"
        )
        workflows = sorted(WORKFLOWS.glob("*.yml")) + sorted(WORKFLOWS.glob("*.yaml"))
        self.assertTrue(workflows)
        for path in workflows:
            text = path.read_text(encoding="utf-8")
            self.assertIsNone(
                bad.search(text),
                f"{path.name} compares event_name with 'workflow_call'; in a called workflow "
                "github.event_name is the caller's event, never 'workflow_call'",
            )

    def test_a_green_night_is_remembered_although_the_signed_job_was_skipped(self):
        passed = (WORKFLOWS / "nightly.yml").read_text().split("\n  passed:\n", 1)[1]
        self.assertIn("needs: [plan, window_26, window]", passed)
        self.assertIn(
            "if: ${{ !cancelled() && needs.window_26.result == 'success' && needs.window.result == 'success' }}",
            passed,
        )

    def test_only_the_skipped_signed_job_of_the_window_tests_may_write(self):
        jobs = (WORKFLOWS / "real-window.yml").read_text().split("\njobs:\n", 1)[1]
        before, signed = jobs.split("\n  signed:\n", 1)
        self.assertNotIn(": write", before)
        self.assertIn("if: ${{ github.event_name == 'workflow_dispatch' && inputs.draft_tag }}", signed)

    def test_a_push_cannot_cancel_the_waiting_swift_night(self):
        security = (WORKFLOWS / "swift-security.yml").read_text()
        self.assertIn("group: swift-security-${{ github.ref }}-${{ github.event_name }}", security)
        self.assertIn("cancel-in-progress: ${{ github.event_name == 'push' }}", security)


if __name__ == "__main__":
    unittest.main()
