#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Choose the app that the nightly window tests take, or skip the night.

The app is the ci-shipping bundle of the newest green "Source checks" run of production. A night whose
window tests all passed leaves a marker artifact named after the commit of that app. While the marker
is there, the same app is not tested again. A red night leaves none, so it is repeated.
"""

from __future__ import annotations

import os
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent / "real_window"))

from ci_support import github_api, output_file  # noqa: E402
from install_build import candidate_metadata, newest_production_run  # noqa: E402


MARKER = "nightly-window-passed-"


def passed_before(repository: str, commit: str) -> bool:
    """Whether a run of this repository's production left the marker. A fork cannot."""
    found = github_api(f"repos/{repository}/actions/artifacts?name={MARKER}{commit}&per_page=100")
    for artifact in found["artifacts"]:
        run = artifact.get("workflow_run") or {}
        if (not artifact.get("expired") and run.get("head_branch") == "production"
                and run.get("head_repository_id") == run.get("repository_id")):
            return True
    return False


def plan(repository: str, head: str) -> dict[str, str]:
    run = newest_production_run(repository)
    commit = candidate_metadata(repository, run)["headSha"]
    if commit != head:
        print(f"::notice::Production is at {head}. Its app is not ready, so the app of {commit} is taken.")
    needed = not passed_before(repository, commit)
    if not needed:
        print(f"::notice::Skipped: the window tests already passed with the app of {commit}.")
    return {"needed": "true" if needed else "false", "candidate_run": str(run), "commit": commit}


def main() -> None:
    outputs = plan(os.environ["GITHUB_REPOSITORY"], os.environ["GITHUB_SHA"])
    with output_file(Path(os.environ["GITHUB_OUTPUT"])).open("a") as output:
        output.writelines(f"{name}={value}\n" for name, value in outputs.items())


if __name__ == "__main__":
    main()
