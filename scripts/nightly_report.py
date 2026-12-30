#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep one issue that says which nightly check is red.

It is opened on the first red night, gets a comment when another run fails, and is closed when the last
scheduled run of every nightly workflow passed. The state is read from GitHub each time, so the order
in which the runs end does not matter.
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess

from ci_support import github_api


# Workflows with a schedule. nightly-report.yml starts after each of them.
WORKFLOWS = {"nightly.yml": "Window tests on macOS 26 and 27", "swift-security.yml": "Swift security",
             "source-checks.yml": "Sanitizers, dead code and repeated probes"}
TITLE = "Nightly checks are failing"
FINE = ("success", "skipped", "neutral")


def last_scheduled_run(repository: str, workflow: str) -> dict | None:
    runs = github_api(f"repos/{repository}/actions/workflows/{workflow}/runs"
                      "?event=schedule&branch=production&status=completed&per_page=1")["workflow_runs"]
    return runs[0] if runs else None


def red_lines(repository: str) -> list[str]:
    lines = []
    for workflow, name in WORKFLOWS.items():
        run = last_scheduled_run(repository, workflow)
        if run and run["conclusion"] not in FINE:
            lines.append(f"- {name}: {run['conclusion']} on {run['created_at'][:10]} "
                         f"at {run['head_sha'][:9]}, {run['html_url']}")
    return lines


def issue_text(lines: list[str]) -> str:
    return "\n".join(["The last scheduled run of these checks did not pass:", "", *lines, "",
                      "This issue is written by the nightly report. It closes when all of them pass again."])


def open_issue(repository: str) -> dict | None:
    issues = github_api(f"repos/{repository}/issues?state=open&labels=tests&creator=app/github-actions&per_page=100")
    return next((issue for issue in issues if issue["title"] == TITLE and "pull_request" not in issue), None)


def send(method: str, path: str, payload: dict) -> None:
    subprocess.run(["gh", "api", path, "-X", method, "--input", "-"], check=True, text=True,
                   input=json.dumps(payload), stdout=subprocess.DEVNULL, timeout=60)


def sync(repository: str, assignees: list[str]) -> str:
    lines = red_lines(repository)
    issue = open_issue(repository)
    issues = f"repos/{repository}/issues"
    if not lines:
        if not issue:
            return "All nightly checks pass."
        send("POST", f"{issues}/{issue['number']}/comments", {"body": "All nightly checks pass again."})
        send("PATCH", f"{issues}/{issue['number']}", {"state": "closed"})
        return f"Closed #{issue['number']}."
    body = issue_text(lines)
    if not issue:
        send("POST", issues, {"title": TITLE, "body": body, "labels": ["tests"], "assignees": assignees})
        return "Opened the issue."
    if issue["body"] == body:
        return f"#{issue['number']} already says this."
    # An edit notifies nobody, a comment does.
    send("POST", f"{issues}/{issue['number']}/comments", {"body": body})
    send("PATCH", f"{issues}/{issue['number']}", {"body": body})
    return f"Updated #{issue['number']}."


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repository", required=True)
    options = parser.parse_args()
    assignees = [name.strip() for name in os.environ.get("NIGHTLY_ASSIGNEES", "").split(",") if name.strip()]
    print(sync(options.repository, assignees))


if __name__ == "__main__":
    main()
