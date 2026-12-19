#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Choose the scenarios and builds of a real-window workflow run.

A manual run names them. A pull request that only adds or changes scenario files runs those
scenarios; any other change to the harness runs all of them.
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import subprocess


ROOT = Path(__file__).resolve().parents[2]
BUILDS = ROOT / "Tests/RealWindowTests/builds.json"
HARNESS = (".github/workflows/real-window.yml", "scripts/real_window/", "Tests/RealWindowTests/")
SCENARIO = re.compile(r"scripts/real_window/scenarios/(\w+)\.py")
PAGE = "Tests/RealWindowTests/pages/"


def scenarios_for(changed: list[str], existing: set[str]) -> list[str]:
    """Scenario names to run, or an empty list for all of them."""
    harness = [path for path in changed if path.startswith(HARNESS)]
    # A page is only reachable through a scenario, so it needs no run of its own.
    others = [path for path in harness if not SCENARIO.fullmatch(path) and not path.startswith(PAGE)]
    names = sorted({match[1] for path in harness if (match := SCENARIO.fullmatch(path))} & existing)
    return [] if others else names


def changed_paths(base: str) -> list[str]:
    output = subprocess.run(["git", "diff", "--name-only", "-z", f"{base}...HEAD"], cwd=ROOT,
                            check=True, capture_output=True, text=True).stdout
    return [path for path in output.split("\0") if path]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="")
    parser.add_argument("--scenarios", default="")
    parser.add_argument("--build", default="")
    options = parser.parse_args()
    existing = {path.stem for path in (ROOT / "scripts/real_window/scenarios").glob("*.py")}
    chosen = options.scenarios or (
        ",".join(scenarios_for(changed_paths(options.base), existing)) if options.base else "")
    builds = [options.build] if options.build not in ("", "both") else list(json.loads(BUILDS.read_text()))
    lines = [f"scenarios={chosen}", f"builds={json.dumps(builds)}"]
    print("\n".join(lines))
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        output.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
