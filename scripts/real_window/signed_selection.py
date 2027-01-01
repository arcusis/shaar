# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Select a fresh signed-app runner for each requested scenario and system."""

import json
import os
from pathlib import Path


RUNNERS = ("macos-26", "xcode-27")
DEFAULT = "large_upgrade,upgrade_retention,signed_update,notifications,first_start"


def jobs(runner: str, scenarios: str) -> list[dict[str, str]]:
    systems = RUNNERS if runner == "both" else (runner,)
    if any(system not in RUNNERS for system in systems):
        raise ValueError(f"Unknown runner {runner}")
    names = list(dict.fromkeys(name.strip() for name in (scenarios or DEFAULT).split(",")))
    available = {path.stem for path in Path(__file__).with_name("scenarios").glob("*.py")}
    unknown = set(names) - available - {"first_start"}
    if unknown:
        raise ValueError(f"Unknown signed scenarios {sorted(unknown)}")
    if names == ["alert_registration"]:
        return [
            {"runner": system, "name": names[0], "arm": arm, "suffix": f"-{arm}-{trial}"}
            for arm in ("registered", "restart", "wait")
            for trial in range(1, 6)
            for system in systems
        ]
    return [{"runner": system, "name": name} for system in systems for name in names]


if __name__ == "__main__":
    selected = jobs(os.environ["RUNNER"], os.environ["SCENARIOS"])
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        print("matrix=" + json.dumps({"include": selected}), file=output)
