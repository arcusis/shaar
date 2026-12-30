#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Require exact production CI, Swift security and zero open code-scanning alerts.

A release workflow run counts when its required gate jobs succeeded, even if an unrelated job
failed. A release requires both "CI required" and "Optional checks" to be finished and green on a
completed run for that exact commit. By contrast, `--queue-only` (used by the production push plan
to skip duplicate native work right after a merge) accepts an in-progress merge-queue run once
"CI required" has succeeded while optional stages finish.

The full native pipeline runs once per merge, in the merge queue. The queue fast-forwards
production to the merge group's head commit, so a completed merge_group run of "Source checks"
whose head_sha is the tag commit proves that exact commit. A production push run counts only when
it also ran the full native pipeline (a direct push, or a queue run that could not be verified),
shown by the unit-test job that only the full pipeline runs.
"""

import argparse
from pathlib import Path
import re
import subprocess

from ci_support import github_api as api, output_file


SWIFT_SECURITY_EVENTS = ("schedule", "workflow_dispatch", "push")
SOURCE_CHECKS = "source-checks.yml"
SOURCE_CHECKS_GATE = "CI required"
OPTIONAL_CHECKS_GATE = "Optional checks"
RELEASE_SOURCE_CHECKS_GATES = {SOURCE_CHECKS_GATE, OPTIONAL_CHECKS_GATE}
# The production fallback uses the unsharded name. Neither the PR compile check
# nor its independent early warning is proof of a full production run.
FULL_PIPELINE_JOB = "Build and unit tests / Swift build and unit tests"
QUEUE_BRANCH = re.compile(r"gh-readonly-queue/production/pr-[0-9]+-[0-9a-f]{40}")


def production_runs(document: dict, revision: str, events: tuple[str, ...] = ("push",)) -> list[dict]:
    return [run for run in document["workflow_runs"]
            if run.get("head_sha") == revision and run.get("head_branch") == "production"
            and run.get("event") in events and run.get("status") == "completed"
            and type(run.get("id")) is int
            and run["id"] > 0]


def queue_runs(document: dict, revision: str, *, allow_in_progress: bool = False) -> list[dict]:
    """Merge-queue runs for this exact revision (completed only for releases; in-progress allowed for merge handoff)."""
    allowed_statuses = ("completed", "in_progress") if allow_in_progress else ("completed",)
    return [run for run in document["workflow_runs"]
            if run.get("head_sha") == revision and run.get("event") == "merge_group"
            and QUEUE_BRANCH.fullmatch(run.get("head_branch") or "")
            and run.get("status") in allowed_statuses
            and type(run.get("id")) is int
            and run["id"] > 0]


def list_runs(repository: str, workflow: str, query: str, *, completed_only: bool = True) -> dict:
    status_filter = "&status=completed" if completed_only else ""
    runs = api(f"repos/{repository}/actions/workflows/{workflow}/runs?{query}{status_filter}&per_page=100")
    if (not isinstance(runs, dict) or not isinstance(runs.get("workflow_runs"), list)
            or any(not isinstance(run, dict) for run in runs["workflow_runs"])):
        raise ValueError(f"Invalid GitHub API response for {workflow} workflow runs")
    return runs


def successful_jobs(repository: str, workflow: str, run_id: int) -> set[str]:
    jobs = []
    page = 1
    while True:
        response = api(f"repos/{repository}/actions/runs/{run_id}/jobs?per_page=100&page={page}")
        if (not isinstance(response, dict) or not isinstance(response.get("jobs"), list)
                or any(not isinstance(job, dict) for job in response["jobs"])):
            raise ValueError(f"Invalid GitHub API response for {workflow} run {run_id} jobs")
        batch = response["jobs"]
        jobs.extend(batch)
        if len(batch) < 100:
            break
        page += 1
    return {job["name"] for job in jobs
            if job.get("status") == "completed" and job.get("conclusion") == "success"}


def first_run_with_jobs(repository: str, workflow: str, runs: list[dict], required: set[str]) -> int | None:
    for run in runs:
        if required <= successful_jobs(repository, workflow, run["id"]):
            return run["id"]
    return None


def find_production_run(repository: str, revision: str, workflow: str, required: set[str],
                        events: tuple[str, ...] = ("push",)) -> int | None:
    event_filter = f"&event={events[0]}" if len(events) == 1 else ""
    document = list_runs(repository, workflow, f"head_sha={revision}{event_filter}&branch=production")
    return first_run_with_jobs(repository, workflow, production_runs(document, revision, events), required)


def find_queue_run(repository: str, revision: str, workflow: str, required: set[str], *,
                   allow_in_progress: bool = False) -> int | None:
    document = list_runs(repository, workflow, f"head_sha={revision}&event=merge_group",
                         completed_only=not allow_in_progress)
    return first_run_with_jobs(repository, workflow,
                               queue_runs(document, revision, allow_in_progress=allow_in_progress), required)


def require_workflow(repository: str, revision: str, workflow: str, required: set[str],
                     events: tuple[str, ...] = ("push",)) -> int:
    run_id = find_production_run(repository, revision, workflow, required, events)
    if run_id is None:
        raise ValueError(f"No successful production {workflow} on this exact commit")
    return run_id


def require_source_checks(repository: str, revision: str) -> int:
    """Accept a completed merge-queue run with Optional checks green, else a full production push run."""
    run_id = find_queue_run(repository, revision, SOURCE_CHECKS, RELEASE_SOURCE_CHECKS_GATES,
                            allow_in_progress=False)
    if run_id is None:
        run_id = find_production_run(repository, revision, SOURCE_CHECKS,
                                     RELEASE_SOURCE_CHECKS_GATES | {FULL_PIPELINE_JOB})
    if run_id is None:
        raise ValueError(f"No successful merge-queue or full production {SOURCE_CHECKS} on this exact commit")
    return run_id


def require_no_open_alerts(repository: str) -> None:
    alerts = api(f"repos/{repository}/code-scanning/alerts?state=open&per_page=1")
    if not isinstance(alerts, list) or alerts:
        raise ValueError("Release blocked: open code-scanning alerts or invalid alert response")


def validate_target(repository: str, revision: str) -> None:
    if not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repository):
        raise ValueError("Expected an owner/repository name")
    if not re.fullmatch(r"[0-9a-f]{40}", revision):
        raise ValueError("Release CI requires an immutable 40-character commit")


def require_queue_run(repository: str, revision: str) -> int:
    """The merge-queue run of this exact commit, used by the production push plan to skip a repeat."""
    validate_target(repository, revision)
    run_id = find_queue_run(repository, revision, SOURCE_CHECKS, {SOURCE_CHECKS_GATE},
                            allow_in_progress=True)
    if run_id is None:
        raise ValueError(f"No successful merge-queue {SOURCE_CHECKS} on this exact commit")
    return run_id


def require_swift_security(repository: str, revision: str) -> int:
    return require_workflow(repository, revision, "swift-security.yml", {"Swift security required"},
                            SWIFT_SECURITY_EVENTS)


def require_release_ci(repository: str, revision: str) -> dict[str, int]:
    validate_target(repository, revision)
    runs = {
        "Source checks": require_source_checks(repository, revision),
        # Swift CodeQL runs nightly and on demand; dispatch it on the release commit before releasing.
        "Swift security": require_swift_security(repository, revision),
    }
    require_no_open_alerts(repository)
    return runs


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--revision")
    parser.add_argument("--queue-output", type=Path)
    parser.add_argument("--alerts-only", action="store_true")
    parser.add_argument("--queue-only", action="store_true",
                        help="Only require the successful merge-queue Source checks run of --revision")
    parser.add_argument("--swift-only", action="store_true",
                        help="Only require the successful Swift security run of --revision")
    options = parser.parse_args()
    try:
        if options.alerts_only:
            require_no_open_alerts(options.repository)
            print("No open code-scanning alerts")
            return 0
        if not options.revision:
            raise ValueError("Exact-commit release gate requires --revision")
        if options.queue_only:
            run_id = require_queue_run(options.repository, options.revision)
            if options.queue_output:
                with output_file(options.queue_output).open("a") as output:
                    print(f"run_id={run_id}", file=output)
            print(f"Merge-queue Source checks verified: https://github.com/{options.repository}/actions/runs/{run_id}")
            return 0
        if options.swift_only:
            validate_target(options.repository, options.revision)
            run_id = require_swift_security(options.repository, options.revision)
            print(f"Swift security verified: https://github.com/{options.repository}/actions/runs/{run_id}")
            return 0
        runs = require_release_ci(options.repository, options.revision)
    except (ValueError, KeyError, subprocess.CalledProcessError) as error:
        print(f"Release CI gate failed: {error}")
        return 1
    for name, run_id in runs.items():
        print(f"{name} verified: https://github.com/{options.repository}/actions/runs/{run_id}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
