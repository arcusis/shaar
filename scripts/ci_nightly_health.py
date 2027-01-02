#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Merge-queue gate: a red night or red Optional checks stops merging.

Blocks merge_group runs on production when any of the three required night workflows
(Nightly, Swift security, Source checks) is not green, when Nightly is older than 3 days,
or when 'Optional checks' failed on the newest finished queue run for production.

Two ways out when blocked:
  1. Add the `fixes-nightly` label to every PR in the merge group if it repairs the failure, OR
  2. Run the failing workflow manually (`workflow_dispatch`) on `production` until green.
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import sys
import time
import urllib.error
import urllib.request

from ci_support import output_file


TARGET_BRANCH = "production"
BYPASS_LABEL = "fixes-nightly"
NIGHTLY_MAX_AGE = timedelta(days=3)
OPTIONAL_CHECKS_JOB_NAME = "Optional checks"
CI_REQUIRED_JOB_NAME = "CI required"
API_TIMEOUT_SECONDS = 20
RETRY_DELAY_SECONDS = 2.0


class GitHubAPIError(RuntimeError):
    """Raised when a GitHub API request fails persistently or returns malformed data."""


@dataclass(frozen=True)
class WorkflowSpec:
    name: str
    workflow_file: str
    events: tuple[str, ...]
    max_age: timedelta | None = None


@dataclass(frozen=True)
class WorkflowCheckResult:
    spec: WorkflowSpec
    ok: bool
    reason: str
    run_id: int | None
    html_url: str | None
    conclusion: str | None
    age_hours: float | None


@dataclass(frozen=True)
class GateOutcome:
    passed: bool
    bypassed: bool
    failures: list[WorkflowCheckResult]
    pr_numbers: list[int]
    missing_label_prs: list[int]
    message: str


WORKFLOW_SPECS: tuple[WorkflowSpec, ...] = (
    WorkflowSpec(
        name="Nightly",
        workflow_file="nightly.yml",
        events=("schedule", "workflow_dispatch"),
        max_age=NIGHTLY_MAX_AGE,
    ),
    WorkflowSpec(
        name="Swift security",
        workflow_file="swift-security.yml",
        events=("schedule", "workflow_dispatch", "push"),
        max_age=None,
    ),
    WorkflowSpec(
        name="Source checks",
        workflow_file="source-checks.yml",
        events=("schedule", "workflow_dispatch"),
        max_age=None,
    ),
)

OPTIONAL_CHECKS_SPEC = WorkflowSpec(
    name="Optional checks",
    workflow_file="source-checks.yml",
    events=("merge_group", "workflow_dispatch"),
    max_age=None,
)


def parse_iso8601(raw: str) -> datetime:
    """Parse a GitHub ISO-8601 timestamp into a timezone-aware UTC datetime."""
    if not isinstance(raw, str) or not raw:
        raise ValueError(f"invalid timestamp: {raw!r}")
    normalized = raw[:-1] + "+00:00" if raw.endswith("Z") else raw
    parsed = datetime.fromisoformat(normalized)
    if parsed.tzinfo is None:
        return parsed.replace(tzinfo=timezone.utc)
    return parsed.astimezone(timezone.utc)


def github_api_json(
    path: str,
    *,
    token: str,
    api_base: str = "https://api.github.com",
    timeout: int = API_TIMEOUT_SECONDS,
    retry_delay: float = RETRY_DELAY_SECONDS,
    opener=urllib.request.urlopen,
    sleeper=time.sleep,
) -> dict | list:
    """GET a GitHub REST API JSON endpoint, retrying once on transient HTTP 5xx."""
    url = f"{api_base.rstrip('/')}/{path.lstrip('/')}"
    headers = {
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28",
        "User-Agent": "shaar-ci-nightly-health",
    }
    if token:
        headers["Authorization"] = f"Bearer {token}"

    for attempt in range(2):
        request = urllib.request.Request(url, headers=headers, method="GET")
        try:
            with opener(request, timeout=timeout) as response:
                body = response.read().decode("utf-8")
            return json.loads(body)
        except urllib.error.HTTPError as error:
            code, reason = error.code, error.reason
            error.close()
            if 500 <= code < 600 and attempt == 0:
                sleeper(retry_delay)
                continue
            raise GitHubAPIError(f"GitHub API HTTP {code} for {path}: {reason}") from error
        except (urllib.error.URLError, TimeoutError, OSError) as error:
            raise GitHubAPIError(f"GitHub API request failed for {path}: {error}") from error
        except (UnicodeDecodeError, json.JSONDecodeError) as error:
            raise GitHubAPIError(f"GitHub API returned invalid JSON for {path}: {error}") from error

    raise GitHubAPIError(f"GitHub API request failed for {path}")


def select_newest_run(
    runs: list[dict],
    *,
    branch: str = TARGET_BRANCH,
    allowed_events: tuple[str, ...],
) -> dict | None:
    """Return the newest non-cancelled completed run on branch matching allowed_events."""
    candidates = []
    for run in runs:
        if not isinstance(run, dict):
            continue
        if run.get("head_branch") != branch:
            continue
        if run.get("status") != "completed":
            continue
        if run.get("event") not in allowed_events:
            continue
        if run.get("conclusion") == "cancelled":
            continue
        created_raw = run.get("created_at")
        if not isinstance(created_raw, str):
            continue
        created = parse_iso8601(created_raw)
        run_id = int(run.get("id", 0))
        candidates.append((created, run_id, run))
    if not candidates:
        return None
    candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
    return candidates[0][2]


def evaluate_workflow(
    spec: WorkflowSpec,
    runs: list[dict],
    *,
    branch: str = TARGET_BRANCH,
    now: datetime | None = None,
) -> WorkflowCheckResult:
    """Evaluate health of a single required night workflow from its completed runs."""
    current_time = now if now is not None else datetime.now(timezone.utc)
    newest = select_newest_run(runs, branch=branch, allowed_events=spec.events)
    if newest is None:
        events_text = ", ".join(spec.events)
        return WorkflowCheckResult(
            spec=spec,
            ok=False,
            reason=f"no non-cancelled completed run found on {branch} (events: {events_text})",
            run_id=None,
            html_url=None,
            conclusion=None,
            age_hours=None,
        )

    created = parse_iso8601(newest["created_at"])
    age = current_time - created
    age_hours = age.total_seconds() / 3600.0
    conclusion = newest.get("conclusion")
    run_id = newest.get("id")
    html_url = newest.get("html_url")
    stale = spec.max_age is not None and age > spec.max_age

    reasons = []
    if conclusion != "success":
        reasons.append(f"conclusion is '{conclusion}'")
    if stale and spec.max_age is not None:
        max_days = int(spec.max_age.total_seconds() // 86400)
        reasons.append(
            f"run is stale ({age_hours / 24.0:.1f} days / {age_hours:.1f} hours old; "
            f"exceeds {max_days}-day limit)"
        )
    if reasons:
        return WorkflowCheckResult(
            spec=spec,
            ok=False,
            reason="; ".join(reasons),
            run_id=run_id,
            html_url=html_url,
            conclusion=conclusion,
            age_hours=age_hours,
        )
    return WorkflowCheckResult(
        spec=spec,
        ok=True,
        reason="passed",
        run_id=run_id,
        html_url=html_url,
        conclusion=conclusion,
        age_hours=age_hours,
    )


def fetch_workflow_runs(
    api_get,
    repository: str,
    spec: WorkflowSpec,
    *,
    branch: str = TARGET_BRANCH,
) -> list[dict]:
    """Fetch recent completed runs for each allowed event of a workflow."""
    by_id: dict[int, dict] = {}
    extra: list[dict] = []
    for event in spec.events:
        path = (
            f"repos/{repository}/actions/workflows/{spec.workflow_file}/runs"
            f"?branch={branch}&event={event}&status=completed&per_page=20"
        )
        payload = api_get(path)
        if not isinstance(payload, dict) or not isinstance(payload.get("workflow_runs"), list):
            raise GitHubAPIError(f"unexpected workflow_runs payload for {spec.workflow_file} ({event})")
        for run in payload["workflow_runs"]:
            if isinstance(run, dict) and isinstance(run.get("id"), int):
                by_id[run["id"]] = run
            elif isinstance(run, dict):
                extra.append(run)
    return list(by_id.values()) + extra


def is_queue_run_for_branch(run: dict, *, branch: str = TARGET_BRANCH) -> bool:
    """Return True if run is a merge_group or workflow_dispatch run targeting branch."""
    event = run.get("event")
    head_branch = run.get("head_branch")
    if not isinstance(head_branch, str) or not head_branch:
        return False
    if event == "merge_group":
        return head_branch == branch or head_branch.startswith(f"gh-readonly-queue/{branch}/")
    if event == "workflow_dispatch":
        return head_branch == branch
    return False


def sorted_completed_queue_runs(
    runs: list[dict],
    *,
    branch: str = TARGET_BRANCH,
) -> list[dict]:
    """Return non-cancelled completed queue/manual runs on branch, newest first."""
    candidates = []
    for run in runs:
        if not isinstance(run, dict):
            continue
        if not is_queue_run_for_branch(run, branch=branch):
            continue
        if run.get("status") != "completed":
            continue
        if run.get("conclusion") == "cancelled":
            continue
        created_raw = run.get("created_at")
        if not isinstance(created_raw, str):
            continue
        created = parse_iso8601(created_raw)
        run_id = int(run.get("id", 0))
        candidates.append((created, run_id, run))
    candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
    return [item[2] for item in candidates]


def fetch_optional_checks_runs(
    api_get,
    repository: str,
    *,
    branch: str = TARGET_BRANCH,
) -> list[dict]:
    """Fetch recent completed merge_group and manual Source checks runs for branch."""
    by_id: dict[int, dict] = {}
    extra: list[dict] = []
    paths = (
        f"repos/{repository}/actions/workflows/{OPTIONAL_CHECKS_SPEC.workflow_file}/runs"
        f"?event=merge_group&status=completed&per_page=20",
        f"repos/{repository}/actions/workflows/{OPTIONAL_CHECKS_SPEC.workflow_file}/runs"
        f"?branch={branch}&event=workflow_dispatch&status=completed&per_page=20",
    )
    for path in paths:
        payload = api_get(path)
        if not isinstance(payload, dict) or not isinstance(payload.get("workflow_runs"), list):
            raise GitHubAPIError(f"unexpected workflow_runs payload for {path}")
        for run in payload["workflow_runs"]:
            if isinstance(run, dict) and isinstance(run.get("id"), int):
                by_id[run["id"]] = run
            elif isinstance(run, dict):
                extra.append(run)
    return list(by_id.values()) + extra


def fetch_run_jobs(api_get, repository: str, run_id: int) -> list[dict]:
    """Fetch all jobs for a workflow run."""
    jobs: list[dict] = []
    page = 1
    while True:
        suffix = f"&page={page}" if page > 1 else ""
        path = f"repos/{repository}/actions/runs/{run_id}/jobs?per_page=100{suffix}"
        payload = api_get(path)
        if not isinstance(payload, dict) or not isinstance(payload.get("jobs"), list):
            raise GitHubAPIError(f"unexpected jobs payload for run #{run_id}")
        page_jobs = [job for job in payload["jobs"] if isinstance(job, dict)]
        jobs.extend(page_jobs)
        total_count = payload.get("total_count")
        if not isinstance(total_count, int) or len(jobs) >= total_count or not page_jobs:
            break
        page += 1
    return jobs


def find_job(jobs: list[dict], name: str) -> dict | None:
    """Return the newest job matching name in a run's job list."""
    matches = [job for job in jobs if job.get("name") == name]
    if not matches:
        return None
    matches.sort(key=lambda job: int(job.get("id", 0)), reverse=True)
    return matches[0]


def evaluate_optional_checks(
    api_get,
    repository: str,
    runs: list[dict],
    *,
    branch: str = TARGET_BRANCH,
    now: datetime | None = None,
    spec: WorkflowSpec = OPTIONAL_CHECKS_SPEC,
) -> WorkflowCheckResult:
    """Evaluate 'Optional checks' on the newest finished queue/manual run for branch."""
    current_time = now if now is not None else datetime.now(timezone.utc)
    ordered = sorted_completed_queue_runs(runs, branch=branch)
    if not ordered:
        return WorkflowCheckResult(
            spec=spec,
            ok=True,
            reason=f"no finished queue run found on {branch}",
            run_id=None,
            html_url=None,
            conclusion=None,
            age_hours=None,
        )

    for run in ordered:
        run_id = run.get("id")
        if not isinstance(run_id, int):
            continue
        jobs = fetch_run_jobs(api_get, repository, run_id)

        if run.get("event") == "merge_group":
            required_job = find_job(jobs, CI_REQUIRED_JOB_NAME)
            if required_job is not None and required_job.get("conclusion") != "success":
                continue

        created = parse_iso8601(run["created_at"])
        age_hours = (current_time - created).total_seconds() / 3600.0
        html_url = run.get("html_url")

        optional_job = find_job(jobs, OPTIONAL_CHECKS_JOB_NAME)
        if optional_job is None:
            return WorkflowCheckResult(
                spec=spec,
                ok=True,
                reason=f"no '{OPTIONAL_CHECKS_JOB_NAME}' job in newest finished queue run",
                run_id=run_id,
                html_url=html_url,
                conclusion=None,
                age_hours=age_hours,
            )

        if optional_job.get("status") != "completed":
            continue

        conclusion = optional_job.get("conclusion")
        if conclusion in ("cancelled", "skipped"):
            continue

        if conclusion == "success":
            return WorkflowCheckResult(
                spec=spec,
                ok=True,
                reason="passed",
                run_id=run_id,
                html_url=html_url,
                conclusion=conclusion,
                age_hours=age_hours,
            )

        return WorkflowCheckResult(
            spec=spec,
            ok=False,
            reason=f"'{OPTIONAL_CHECKS_JOB_NAME}' conclusion is '{conclusion}'",
            run_id=run_id,
            html_url=html_url,
            conclusion=conclusion,
            age_hours=age_hours,
        )

    return WorkflowCheckResult(
        spec=spec,
        ok=True,
        reason=f"no non-cancelled completed '{OPTIONAL_CHECKS_JOB_NAME}' job found on {branch}",
        run_id=None,
        html_url=None,
        conclusion=None,
        age_hours=None,
    )


def parse_head_ref_pr(head_ref: str) -> int | None:
    """Extract the tip PR number from a GitHub merge-group head_ref."""
    if not isinstance(head_ref, str) or not head_ref:
        return None
    normalized = head_ref.removeprefix("refs/heads/")
    match = re.fullmatch(r"gh-readonly-queue/[^/]+/pr-([0-9]+)-[0-9a-f]{40}", normalized)
    if not match:
        return None
    return int(match.group(1))


def extract_subject_pr_number(message: str) -> int | None:
    """Extract a PR number from a merge-queue squash or merge commit subject line."""
    if not isinstance(message, str) or not message:
        return None
    subject = message.splitlines()[0].strip()
    merge_match = re.match(r"^Merge pull request #([0-9]+)\b", subject)
    if merge_match:
        return int(merge_match.group(1))
    squash_match = re.search(r"\(#([0-9]+)\)\s*$", subject)
    if squash_match:
        return int(squash_match.group(1))
    return None


def merge_group_pr_numbers(
    api_get,
    repository: str,
    event: dict,
    *,
    branch: str = TARGET_BRANCH,
) -> list[int]:
    """Return every PR number included in the merge group."""
    merge_group = event.get("merge_group") or {}
    pr_numbers: set[int] = set()

    tip_pr = parse_head_ref_pr(merge_group.get("head_ref", ""))
    if tip_pr is not None:
        pr_numbers.add(tip_pr)

    base_sha = merge_group.get("base_sha", "")
    head_sha = merge_group.get("head_sha", "")
    if base_sha and head_sha and base_sha != head_sha:
        compare = api_get(f"repos/{repository}/compare/{base_sha}...{head_sha}")
        if not isinstance(compare, dict) or not isinstance(compare.get("commits"), list):
            raise GitHubAPIError(f"unexpected compare payload for {base_sha}...{head_sha}")
        for commit in compare["commits"]:
            if not isinstance(commit, dict):
                continue
            sha = commit.get("sha", "")
            found_from_api = False
            if sha:
                pulls = api_get(f"repos/{repository}/commits/{sha}/pulls")
                if not isinstance(pulls, list):
                    raise GitHubAPIError(f"unexpected pulls payload for commit {sha}")
                for pull in pulls:
                    if not isinstance(pull, dict):
                        continue
                    base_ref = (pull.get("base") or {}).get("ref")
                    if pull.get("state") == "open" and base_ref == branch and isinstance(pull.get("number"), int):
                        pr_numbers.add(pull["number"])
                        found_from_api = True
            if not found_from_api:
                message = (commit.get("commit") or {}).get("message", "")
                subject_pr = extract_subject_pr_number(message)
                if subject_pr is not None:
                    pr_numbers.add(subject_pr)

    return sorted(pr_numbers)


def prs_missing_bypass_label(
    api_get,
    repository: str,
    pr_numbers: list[int],
    *,
    label: str = BYPASS_LABEL,
) -> list[int]:
    """Return the subset of PR numbers that do NOT carry the bypass label."""
    missing = []
    for number in pr_numbers:
        pull = api_get(f"repos/{repository}/pulls/{number}")
        if not isinstance(pull, dict) or not isinstance(pull.get("labels"), list):
            raise GitHubAPIError(f"unexpected pull request payload for PR #{number}")
        names = {item.get("name") for item in pull["labels"] if isinstance(item, dict)}
        if label not in names:
            missing.append(number)
    return missing


def format_failure_line(result: WorkflowCheckResult) -> str:
    """Format one blocking workflow failure with name, run ID/URL, and reason."""
    details = [result.reason]
    if result.run_id is not None:
        details.append(f"run #{result.run_id}")
    if result.html_url:
        details.append(result.html_url)
    return f"- {result.spec.name} ({result.spec.workflow_file}): " + " | ".join(details)


def format_failure_message(
    failures: list[WorkflowCheckResult],
    pr_numbers: list[int],
    missing_label_prs: list[int],
) -> str:
    """Build the clear, actionable error message shown when the merge queue is blocked."""
    lines = ["Merge queue blocked: a red or stale night stops merging on production.", ""]
    lines.append("Blocking workflow(s):")
    for failure in failures:
        lines.append(format_failure_line(failure))
    lines.append("")
    if pr_numbers:
        all_prs = ", ".join(f"#{number}" for number in pr_numbers)
        missing_prs = ", ".join(f"#{number}" for number in missing_label_prs)
        lines.append(
            f"Merge group PRs: {all_prs} (missing '{BYPASS_LABEL}' label: {missing_prs})."
        )
    else:
        lines.append(f"Merge group PRs could not be identified; '{BYPASS_LABEL}' bypass cannot apply.")
    lines.extend([
        "",
        "Ways out:",
        f"  1. Add the '{BYPASS_LABEL}' label to every PR in the merge group if it repairs the failure, OR",
        f"  2. Run the failing workflow manually (workflow_dispatch) on '{TARGET_BRANCH}' until green.",
    ])
    return "\n".join(lines)


def evaluate_merge_group(
    api_get,
    repository: str,
    event: dict,
    *,
    branch: str = TARGET_BRANCH,
    now: datetime | None = None,
    specs: tuple[WorkflowSpec, ...] = WORKFLOW_SPECS,
    check_optional: bool = True,
) -> GateOutcome:
    """Check required night workflows and Optional checks; allow bypass only if EVERY PR has fixes-nightly."""
    failures: list[WorkflowCheckResult] = []
    for spec in specs:
        runs = fetch_workflow_runs(api_get, repository, spec, branch=branch)
        result = evaluate_workflow(spec, runs, branch=branch, now=now)
        if not result.ok:
            failures.append(result)

    if check_optional:
        queue_runs = fetch_optional_checks_runs(api_get, repository, branch=branch)
        optional_result = evaluate_optional_checks(api_get, repository, queue_runs, branch=branch, now=now)
        if not optional_result.ok:
            failures.append(optional_result)

    if not failures:
        return GateOutcome(
            passed=True,
            bypassed=False,
            failures=[],
            pr_numbers=[],
            missing_label_prs=[],
            message=f"All required night workflows and Optional checks passed on {branch}.",
        )

    pr_numbers = merge_group_pr_numbers(api_get, repository, event, branch=branch)
    if pr_numbers:
        missing = prs_missing_bypass_label(api_get, repository, pr_numbers)
        if not missing:
            pr_list = ", ".join(f"#{number}" for number in pr_numbers)
            failure_lines = "\n".join(format_failure_line(failure) for failure in failures)
            message = (
                f"Bypassing red/stale night gate because every PR in the merge group ({pr_list}) "
                f"has the '{BYPASS_LABEL}' label.\n{failure_lines}"
            )
            return GateOutcome(
                passed=True,
                bypassed=True,
                failures=failures,
                pr_numbers=pr_numbers,
                missing_label_prs=[],
                message=message,
            )
    else:
        missing = []

    return GateOutcome(
        passed=False,
        bypassed=False,
        failures=failures,
        pr_numbers=pr_numbers,
        missing_label_prs=missing,
        message=format_failure_message(failures, pr_numbers, missing),
    )


def load_event(path: Path) -> dict:
    try:
        payload = json.loads(path.read_text())
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise ValueError(f"cannot read workflow event JSON from {path}: {error}") from error
    if not isinstance(payload, dict):
        raise ValueError(f"workflow event JSON must be an object: {path}")
    return payload


def write_step_summary(text: str) -> None:
    raw_summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if not raw_summary:
        return
    with output_file(Path(raw_summary)).open("a") as output:
        output.write(f"### Nightly health gate\n\n{text}\n\n")


def main() -> int:
    try:
        repository = os.environ["GITHUB_REPOSITORY"]
        event = load_event(Path(os.environ["GITHUB_EVENT_PATH"]))
        token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN") or ""
        api_base = os.environ.get("GITHUB_API_URL") or "https://api.github.com"

        def api_get(path: str) -> dict | list:
            return github_api_json(path, token=token, api_base=api_base)

        outcome = evaluate_merge_group(api_get, repository, event)
    except (KeyError, ValueError, GitHubAPIError) as error:
        message = (
            f"Nightly health gate failed closed: {error}\n"
            f"Ways out:\n"
            f"  1. Add the '{BYPASS_LABEL}' label to every PR in the merge group if it repairs the failure, OR\n"
            f"  2. Run the failing workflow manually (workflow_dispatch) on '{TARGET_BRANCH}' until green."
        )
        print(f"::error title=Nightly health gate error::{error}")
        print(message, file=sys.stderr)
        write_step_summary(f"> [!CAUTION]\n> Nightly health gate failed closed: {error}")
        return 1

    if outcome.passed:
        if outcome.bypassed:
            first_line = outcome.message.splitlines()[0]
            print(f"::notice title=Nightly health gate bypassed::{first_line}")
        print(outcome.message)
        write_step_summary(outcome.message)
        return 0

    summary_names = ", ".join(failure.spec.name for failure in outcome.failures)
    print(f"::error title=Red night stops merging::Blocked by: {summary_names}")
    print(outcome.message, file=sys.stderr)
    write_step_summary(f"> [!CAUTION]\n> ```\n> {outcome.message.replace(chr(10), chr(10) + '> ')}\n> ```")
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
