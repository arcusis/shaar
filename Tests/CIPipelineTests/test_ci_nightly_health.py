# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit tests for the 'a red night stops merging' merge-queue gate."""

from datetime import datetime, timedelta, timezone
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
import urllib.error
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import ci_nightly_health as HEALTH  # noqa: E402


def load_script(name: str):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), ROOT / "scripts" / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


GATE = load_script("ci-gate")

NOW = datetime(2026, 12, 30, 6, 0, 0, tzinfo=timezone.utc)
REPO = "arcusis/shaar"
BASE_SHA = "a" * 40
HEAD_SHA = "b" * 40


def iso(delta_hours: float) -> str:
    return (NOW - timedelta(hours=delta_hours)).strftime("%Y-%m-%dT%H:%M:%SZ")


def make_run(
    run_id: int,
    *,
    event: str = "schedule",
    conclusion: str = "success",
    age_hours: float = 4.0,
    branch: str = "production",
    status: str = "completed",
) -> dict:
    return {
        "id": run_id,
        "event": event,
        "status": status,
        "conclusion": conclusion,
        "head_branch": branch,
        "created_at": iso(age_hours),
        "html_url": f"https://github.com/{REPO}/actions/runs/{run_id}",
    }


def merge_group_event(tip_pr: int = 101, *, base_sha: str = BASE_SHA, head_sha: str = HEAD_SHA) -> dict:
    return {
        "merge_group": {
            "head_ref": f"refs/heads/gh-readonly-queue/production/pr-{tip_pr}-{base_sha}",
            "base_sha": base_sha,
            "head_sha": head_sha,
            "base_ref": "refs/heads/production",
        }
    }


class FakeGitHubAPI:
    def __init__(
        self,
        *,
        workflow_runs: dict[tuple[str, str], list[dict]] | None = None,
        commits: list[dict] | None = None,
        commit_pulls: dict[str, list[dict]] | None = None,
        pulls: dict[int, list[str]] | None = None,
    ):
        self.workflow_runs = workflow_runs or {}
        self.commits = commits if commits is not None else []
        self.commit_pulls = commit_pulls or {}
        self.pulls = pulls or {}
        self.calls: list[str] = []

    def __call__(self, path: str) -> dict | list:
        self.calls.append(path)
        for workflow_file in ("nightly.yml", "swift-security.yml", "source-checks.yml"):
            prefix = f"repos/{REPO}/actions/workflows/{workflow_file}/runs?"
            if path.startswith(prefix):
                query = dict(item.split("=", 1) for item in path[len(prefix):].split("&"))
                return {"workflow_runs": list(self.workflow_runs.get((workflow_file, query["event"]), []))}
        if path == f"repos/{REPO}/compare/{BASE_SHA}...{HEAD_SHA}":
            return {"commits": list(self.commits)}
        if path.startswith(f"repos/{REPO}/commits/") and path.endswith("/pulls"):
            sha = path.split("/")[-2]
            return list(self.commit_pulls.get(sha, []))
        if path.startswith(f"repos/{REPO}/pulls/"):
            pr_number = int(path.rsplit("/", 1)[-1])
            labels = [{"name": name} for name in self.pulls.get(pr_number, [])]
            return {"number": pr_number, "labels": labels}
        raise AssertionError(f"Unexpected GitHub API path: {path}")


def green_runs() -> dict[tuple[str, str], list[dict]]:
    return {
        ("nightly.yml", "schedule"): [make_run(1001, event="schedule", conclusion="success", age_hours=8.0)],
        ("nightly.yml", "workflow_dispatch"): [],
        ("swift-security.yml", "schedule"): [make_run(2001, event="schedule", conclusion="success", age_hours=5.0)],
        ("swift-security.yml", "workflow_dispatch"): [],
        ("swift-security.yml", "push"): [],
        ("source-checks.yml", "schedule"): [make_run(3001, event="schedule", conclusion="success", age_hours=5.0)],
        ("source-checks.yml", "workflow_dispatch"): [],
    }


class NightlyHealthTests(unittest.TestCase):
    def test_all_three_green_and_nightly_fresh_passes(self):
        api = FakeGitHubAPI(workflow_runs=green_runs())
        outcome = HEALTH.evaluate_merge_group(api, REPO, merge_group_event(101), now=NOW)
        self.assertTrue(outcome.passed)
        self.assertFalse(outcome.bypassed)
        self.assertEqual(outcome.failures, [])

    def test_red_nightly_blocks_with_url_and_both_ways_out(self):
        runs = green_runs()
        runs[("nightly.yml", "schedule")] = [make_run(1002, event="schedule", conclusion="failure", age_hours=6.0)]
        api = FakeGitHubAPI(
            workflow_runs=runs,
            commits=[{"sha": "1" * 40, "commit": {"message": "Regular change (#101)"}}],
            pulls={101: ["bug"]},
        )
        outcome = HEALTH.evaluate_merge_group(api, REPO, merge_group_event(101), now=NOW)
        self.assertFalse(outcome.passed)
        self.assertFalse(outcome.bypassed)
        self.assertIn("Nightly", outcome.message)
        self.assertIn("https://github.com/arcusis/shaar/actions/runs/1002", outcome.message)
        self.assertIn("failure", outcome.message)
        self.assertIn("fixes-nightly", outcome.message)
        self.assertIn("workflow_dispatch", outcome.message)

    def test_red_swift_security_blocks_and_accepts_push_events(self):
        runs = green_runs()
        runs[("swift-security.yml", "push")] = [make_run(2002, event="push", conclusion="failure", age_hours=1.0)]
        api = FakeGitHubAPI(
            workflow_runs=runs,
            commits=[{"sha": "1" * 40, "commit": {"message": "Regular change (#101)"}}],
            pulls={101: []},
        )
        outcome = HEALTH.evaluate_merge_group(api, REPO, merge_group_event(101), now=NOW)
        self.assertFalse(outcome.passed)
        self.assertIn("Swift security", outcome.message)
        self.assertIn("https://github.com/arcusis/shaar/actions/runs/2002", outcome.message)

    def test_red_scheduled_source_checks_blocks_and_ignores_green_push_or_merge_group(self):
        spec = next(item for item in HEALTH.WORKFLOW_SPECS if item.workflow_file == "source-checks.yml")
        runs = [
            make_run(3002, event="schedule", conclusion="failure", age_hours=5.0),
            make_run(3003, event="push", conclusion="success", age_hours=1.0),
            make_run(3004, event="merge_group", conclusion="success", age_hours=0.5),
        ]
        result = HEALTH.evaluate_workflow(spec, runs, now=NOW)
        self.assertFalse(result.ok)
        self.assertEqual(result.run_id, 3002)
        self.assertEqual(result.conclusion, "failure")

        # A manual workflow_dispatch green run reopens the queue.
        runs.append(make_run(3005, event="workflow_dispatch", conclusion="success", age_hours=0.2))
        reopened = HEALTH.evaluate_workflow(spec, runs, now=NOW)
        self.assertTrue(reopened.ok)
        self.assertEqual(reopened.run_id, 3005)

    def test_cancelled_runs_ignored_and_stale_nightly_over_3_days_blocks(self):
        runs = green_runs()
        runs[("nightly.yml", "schedule")] = [
            make_run(1010, event="schedule", conclusion="cancelled", age_hours=2.0),
            make_run(1009, event="schedule", conclusion="success", age_hours=73.0),
        ]
        api = FakeGitHubAPI(
            workflow_runs=runs,
            commits=[{"sha": "1" * 40, "commit": {"message": "Regular change (#101)"}}],
            pulls={101: []},
        )
        outcome = HEALTH.evaluate_merge_group(api, REPO, merge_group_event(101), now=NOW)
        self.assertFalse(outcome.passed)
        self.assertIn("Nightly", outcome.message)
        self.assertIn("stale", outcome.message)
        self.assertIn("73.0 hours", outcome.message)
        self.assertIn("https://github.com/arcusis/shaar/actions/runs/1009", outcome.message)

        # Exactly 72 hours (3 days) is still within limit; cancelled newer run is skipped.
        runs[("nightly.yml", "schedule")] = [
            make_run(1012, event="schedule", conclusion="cancelled", age_hours=1.0),
            make_run(1011, event="schedule", conclusion="success", age_hours=72.0),
        ]
        fresh_outcome = HEALTH.evaluate_merge_group(api, REPO, merge_group_event(101), now=NOW)
        self.assertTrue(fresh_outcome.passed)

    def test_no_non_cancelled_completed_run_fails_closed(self):
        runs = green_runs()
        runs[("nightly.yml", "schedule")] = [make_run(1020, event="schedule", conclusion="cancelled", age_hours=2.0)]
        api = FakeGitHubAPI(
            workflow_runs=runs,
            commits=[{"sha": "1" * 40, "commit": {"message": "Regular change (#101)"}}],
            pulls={101: []},
        )
        outcome = HEALTH.evaluate_merge_group(api, REPO, merge_group_event(101), now=NOW)
        self.assertFalse(outcome.passed)
        self.assertIn("no non-cancelled completed run found", outcome.message)

    def test_single_pr_merge_group_with_fixes_nightly_passes(self):
        runs = green_runs()
        runs[("nightly.yml", "schedule")] = [make_run(1030, event="schedule", conclusion="failure", age_hours=4.0)]
        api = FakeGitHubAPI(
            workflow_runs=runs,
            commits=[{"sha": "1" * 40, "commit": {"message": "Repair nightly flake (#101)"}}],
            pulls={101: ["fixes-nightly"]},
        )
        outcome = HEALTH.evaluate_merge_group(api, REPO, merge_group_event(101), now=NOW)
        self.assertTrue(outcome.passed)
        self.assertTrue(outcome.bypassed)
        self.assertEqual(outcome.pr_numbers, [101])

    def test_two_pr_merge_group_only_one_with_fixes_nightly_blocks(self):
        runs = green_runs()
        runs[("source-checks.yml", "schedule")] = [make_run(3030, event="schedule", conclusion="failure", age_hours=4.0)]
        api = FakeGitHubAPI(
            workflow_runs=runs,
            commits=[
                {"sha": "1" * 40, "commit": {"message": "Repair sanitizer failure (#101)"}},
                {"sha": "2" * 40, "commit": {"message": "Unrelated UI tweak (#102)"}},
            ],
            pulls={101: ["fixes-nightly"], 102: ["ui"]},
        )
        outcome = HEALTH.evaluate_merge_group(api, REPO, merge_group_event(102), now=NOW)
        self.assertFalse(outcome.passed)
        self.assertFalse(outcome.bypassed)
        self.assertEqual(outcome.pr_numbers, [101, 102])
        self.assertEqual(outcome.missing_label_prs, [102])
        self.assertIn("#102", outcome.message)

    def test_two_pr_merge_group_both_with_fixes_nightly_passes(self):
        runs = green_runs()
        runs[("source-checks.yml", "schedule")] = [make_run(3031, event="schedule", conclusion="failure", age_hours=4.0)]
        api = FakeGitHubAPI(
            workflow_runs=runs,
            commits=[
                {"sha": "1" * 40, "commit": {"message": "Commit A"}},
                {"sha": "2" * 40, "commit": {"message": "Commit B"}},
            ],
            commit_pulls={
                "1" * 40: [{"number": 101, "state": "open", "base": {"ref": "production"}}],
                "2" * 40: [{"number": 102, "state": "open", "base": {"ref": "production"}}],
            },
            pulls={101: ["fixes-nightly"], 102: ["fixes-nightly"]},
        )
        outcome = HEALTH.evaluate_merge_group(api, REPO, merge_group_event(102), now=NOW)
        self.assertTrue(outcome.passed)
        self.assertTrue(outcome.bypassed)
        self.assertEqual(outcome.pr_numbers, [101, 102])

    def test_transient_5xx_retried_once_and_persistent_error_fails_closed(self):
        class FakeResponse:
            def __init__(self, payload: dict):
                self._body = json.dumps(payload).encode("utf-8")

            def read(self) -> bytes:
                return self._body

            def __enter__(self):
                return self

            def __exit__(self, *_):
                return False

        calls = []
        sleeps = []

        def flaky_opener(request, timeout):
            calls.append((request.full_url, timeout))
            if len(calls) == 1:
                raise urllib.error.HTTPError(request.full_url, 502, "Bad Gateway", {}, None)
            return FakeResponse({"workflow_runs": []})

        data = HEALTH.github_api_json(
            "repos/arcusis/shaar/actions/workflows/nightly.yml/runs",
            token="tok",
            retry_delay=0.5,
            opener=flaky_opener,
            sleeper=sleeps.append,
        )
        self.assertEqual(data, {"workflow_runs": []})
        self.assertEqual(len(calls), 2)
        self.assertEqual(sleeps, [0.5])

        # Persistent 5xx fails closed after 1 retry (2 total attempts).
        persistent_calls = []

        def always_503(request, timeout):
            persistent_calls.append(request.full_url)
            raise urllib.error.HTTPError(request.full_url, 503, "Service Unavailable", {}, None)

        with self.assertRaisesRegex(HEALTH.GitHubAPIError, "HTTP 503"):
            HEALTH.github_api_json(
                "repos/arcusis/shaar/actions/workflows/nightly.yml/runs",
                token="tok",
                retry_delay=0.0,
                opener=always_503,
                sleeper=lambda _: None,
            )
        self.assertEqual(len(persistent_calls), 2)

    def test_main_fails_closed_on_api_error(self):
        with tempfile.TemporaryDirectory() as directory:
            event_path = Path(directory) / "event.json"
            summary_path = Path(directory) / "summary.md"
            event_path.write_text(json.dumps(merge_group_event(101)))
            env = {
                "GITHUB_REPOSITORY": REPO,
                "GITHUB_EVENT_PATH": str(event_path),
                "GITHUB_STEP_SUMMARY": str(summary_path),
                "GH_TOKEN": "tok",
            }
            with (
                patch.dict(os.environ, env, clear=True),
                patch.object(HEALTH, "github_api_json", side_effect=HEALTH.GitHubAPIError("HTTP 503")),
                patch("sys.stdout", io.StringIO()) as stdout,
                patch("sys.stderr", io.StringIO()) as stderr,
            ):
                status = HEALTH.main()
            self.assertEqual(status, 1)
            self.assertIn("::error", stdout.getvalue())
            self.assertIn("failed closed", stderr.getvalue())
            self.assertIn("HTTP 503", summary_path.read_text())

    def test_workflow_wiring_and_ci_required_gate(self):
        workflow = (ROOT / ".github/workflows/source-checks.yml").read_text()
        self.assertIn("  nightly-health:\n", workflow)
        job_block = workflow.split("  nightly-health:\n", 1)[1].split("\n  required:\n", 1)[0]
        self.assertIn("if: github.event_name == 'merge_group'\n", job_block)
        self.assertIn("runs-on: ubuntu-24.04\n", job_block)
        self.assertIn("actions: read\n", job_block)
        self.assertIn("pull-requests: read\n", job_block)
        self.assertIn("run: python3 scripts/ci_nightly_health.py\n", job_block)

        required_block = workflow.split("  required:\n", 1)[1].split("\n  coverage-cache:\n", 1)[0]
        self.assertIn("nightly-health", required_block.split("\n")[2])
        self.assertIn("CI_MERGE_GROUP: ${{ github.event_name == 'merge_group' }}\n", required_block)

        self.assertIn("nightly-health", GATE.ALWAYS_BLOCKING)
        needs = {
            name: {"result": "success"}
            for name in ("plan", "fast", "dependency-review", "codeql", "nightly-health")
        }
        self.assertEqual(GATE.gate_errors(needs, False, False, merge_group=True), [])
        needs["nightly-health"]["result"] = "failure"
        self.assertIn(
            "nightly-health: failure",
            GATE.gate_errors(needs, False, False, merge_group=True, advisory={"nightly-health"}),
        )
        needs["nightly-health"]["result"] = "skipped"
        self.assertEqual(GATE.gate_errors(needs, False, False, merge_group=False), [])


if __name__ == "__main__":
    unittest.main()
