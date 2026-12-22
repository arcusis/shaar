#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Warn in a merge queue run when the last nightly run did not pass. This never blocks a merge.

The sanitizers and the dead-code check run only at night, where nobody waits for them.
"""

import os
from pathlib import Path

from ci_support import github_api, output_file


LOOKUP_SECONDS = 20  # For each of the two questions, so that a slow GitHub does not hold up the queue.
FINE = ("success", "skipped", "neutral")


def warning(repository: str) -> tuple[str, str] | None:
    """A title and the failed jobs of the last finished nightly run, or None when it passed."""
    runs = github_api(f"repos/{repository}/actions/workflows/source-checks.yml/runs"
                      "?event=schedule&status=completed&per_page=1", LOOKUP_SECONDS)["workflow_runs"]
    if not runs:
        raise ValueError("GitHub lists no finished nightly run")
    run = runs[0]
    if run["conclusion"] == "success":
        return None
    jobs = github_api(f"repos/{repository}/actions/runs/{run['id']}/jobs?per_page=100", LOOKUP_SECONDS)["jobs"]
    failed = [f"{job['name']}: {job['conclusion']}" for job in jobs if job["conclusion"] not in FINE]
    return (f"The nightly run of {run['created_at'][:10]} did not pass",
            f"{', '.join(failed) or run['conclusion']}. {run['html_url']}")


def main() -> int:
    try:
        found = warning(os.environ["GITHUB_REPOSITORY"])
    except Exception as error:  # Whatever goes wrong here, the merge goes on.
        found = "The last nightly run could not be checked", f"{type(error).__name__}: {error}"
    if not found:
        print("The last nightly run passed.")
        return 0
    title, text = found
    text = " ".join(text.split())  # A line break would end the warning.
    print(f"::warning title={title}::{text}")
    with output_file(Path(os.environ["GITHUB_STEP_SUMMARY"])).open("a") as output:
        output.write(f"> [!WARNING]\n> {title}. This does not block the merge.\n> {text}\n\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
