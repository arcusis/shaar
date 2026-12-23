#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Take the coverage of the base commit from the merge queue run that tested exactly this commit.

That run can still be at work, so this waits for it. Without a report that fits, the workflow builds
and tests the base commit itself. Nothing that goes wrong here fails the run.
"""

import json
import os
import re
import shutil
import subprocess
import tempfile
import time
from pathlib import Path

from ci_support import ROOT, github_api, output_file


# How coverage is measured. After a change of these files the base has to be measured again.
# check-coverage.py only compares: it gets the whole report and leaves out the files that the change deleted.
MEASURING_FILES = ("scripts/ci-stage.py", "scripts/ci_support.py")
REPORT_FILES = ("coverage.json", "metadata.json")
WAIT_SECONDS = 25 * 60  # Less than the time limit of the job, so that a build of the base can follow.
POLL_SECONDS = 90


class NotReusable(Exception):
    """Why the base commit has to be built after all."""


def measured_differently(base: str) -> bool:
    return subprocess.run(["git", "diff", "--quiet", base, "HEAD", "--", *MEASURING_FILES], cwd=ROOT).returncode != 0


def queue_runs(repository: str, base: str) -> list[dict]:
    """Runs of the merge queue for exactly this commit, the newest one first."""
    runs = github_api(f"repos/{repository}/actions/workflows/source-checks.yml/runs"
                      f"?event=merge_group&head_sha={base}&per_page=20")["workflow_runs"]
    return [run for run in runs if run["event"] == "merge_group" and run["head_sha"] == base]


def has_artifact(repository: str, run_id: int | str, name: str) -> bool:
    found = github_api(f"repos/{repository}/actions/runs/{run_id}/artifacts?name={name}")["artifacts"]
    return any(artifact["name"] == name and not artifact["expired"] for artifact in found)


def wait_until(ready, deadline: float, what: str):
    """The first true answer of ready()."""
    while not (answer := ready()):
        if time.monotonic() + POLL_SECONDS > deadline:
            raise NotReusable(f"{what} did not come in time")
        time.sleep(POLL_SECONDS)
    return answer


def finished_report(repository: str, base: str) -> int | None:
    """The run with the coverage of the base commit, or None while a run can still deliver it."""
    runs = queue_runs(repository, base)
    for run in runs:
        if has_artifact(repository, run["id"], f"coverage-candidate-{run['id']}"):
            return run["id"]
    if all(run["status"] == "completed" for run in runs):
        raise NotReusable("no merge queue run has measured the base commit")
    return None


def download(repository: str, run_id: int | str, name: str, directory: Path) -> None:
    subprocess.run(["gh", "run", "download", str(run_id), "--repo", repository, "--name", name,
                    "--dir", str(directory)], check=True, timeout=300)


def reuse(repository: str, run_id: str, base: str, destination: Path) -> int:
    """Put the report of the base commit into destination. Returns the run that it comes from."""
    if not re.fullmatch(r"[0-9a-f]{40}", base):
        raise ValueError("The base must be an immutable 40-character commit")
    if measured_differently(base):
        raise NotReusable("this change measures coverage in another way than the base commit")
    deadline = time.monotonic() + WAIT_SECONDS
    source = wait_until(lambda: finished_report(repository, base), deadline, "the coverage of the base commit")
    own = f"coverage-toolchain-{run_id}"
    wait_until(lambda: has_artifact(repository, run_id, own), deadline, "the toolchain of this run")
    with tempfile.TemporaryDirectory() as directory:
        report, toolchain = Path(directory) / "report", Path(directory) / "toolchain"
        download(repository, source, f"coverage-candidate-{source}", report)
        download(repository, run_id, own, toolchain)
        metadata = json.loads((report / "metadata.json").read_text(encoding="utf-8"))
        own_toolchain = json.loads((toolchain / "toolchain.json").read_text(encoding="utf-8"))["toolchain"]
        if (metadata["revision"], metadata["toolchain"]) != (base, own_toolchain):
            raise NotReusable("the report has another commit or toolchain")
        destination.mkdir(parents=True)
        for name in REPORT_FILES:
            shutil.copyfile(report / name, destination / name)
    return source


def main() -> int:
    repository = os.environ["GITHUB_REPOSITORY"]
    try:
        source = reuse(repository, os.environ["GITHUB_RUN_ID"], os.environ["CI_BASE_SHA"],
                       ROOT / "build/ci/coverage-base")
    except NotReusable as reason:
        message, found = f"The base commit is built here: {reason}.", False
    except Exception as error:  # Whatever goes wrong here, the base can still be built.
        message, found = f"The base commit is built here: {type(error).__name__}: {error}", False
    else:
        message, found = f"Coverage of the base commit: https://github.com/{repository}/actions/runs/{source}", True
    print(message)
    with output_file(Path(os.environ["GITHUB_STEP_SUMMARY"])).open("a") as output:
        output.write(message + "\n")
    with output_file(Path(os.environ["GITHUB_OUTPUT"])).open("a") as output:
        output.write(f"found={str(found).lower()}\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
