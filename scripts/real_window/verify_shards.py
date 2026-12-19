#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Verify merged results across all real-window shards for each build.

Each shard enforces per-shard failures and unexpected passes. On a full run, this script merges
all shard results.json files per build and verifies that every expected shard reported and every
known_failures key in Tests/RealWindowTests/builds.json was checked and failed.
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from evidence import Check, markdown, problems


ROOT = Path(__file__).resolve().parents[2]
BUILDS = ROOT / "Tests/RealWindowTests/builds.json"


def load_checks(path: Path) -> list[Check]:
    data = json.loads(path.read_text(encoding="utf-8"))
    return [Check(item["case"], item["name"], item["status"], item.get("detail", ""))
            for item in data.get("checks", [])]


def find_shard_result(artifacts: Path, build: str, shard: str) -> Path | None:
    if not artifacts.is_dir():
        return None
    prefix = f"real-window-{build}-{shard}-"
    matches = sorted(
        (entry / "results.json" for entry in artifacts.iterdir()
         if entry.is_dir() and entry.name.startswith(prefix) and (entry / "results.json").is_file()),
        key=lambda path: int(path.parent.name.rsplit("-", 1)[-1])
        if path.parent.name.rsplit("-", 1)[-1].isdigit() else -1,
    )
    return matches[-1] if matches else None


def verify_build(artifacts: Path, build: str, shard_names: list[str], record: dict, full_run: bool) -> tuple[list[Check], list[str]]:
    merged: list[Check] = []
    missing: list[str] = []
    for shard in shard_names:
        result = find_shard_result(artifacts, build, shard)
        if not result:
            missing.append(f"shard {shard}: missing results.json")
            continue
        merged.extend(load_checks(result))
    known = record.get("known_failures", {}) if full_run else {}
    issues = [*missing, *problems(merged, known)]
    return merged, issues


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--artifacts", type=Path, required=True)
    parser.add_argument("--builds", required=True, help="JSON list of build names")
    parser.add_argument("--shards", required=True, help="JSON list of shard objects")
    parser.add_argument("--full-run", default="false")
    options = parser.parse_args()

    builds: list[str] = json.loads(options.builds)
    shard_names = [item["name"] for item in json.loads(options.shards)]
    full_run = options.full_run.lower() == "true"
    records = json.loads(BUILDS.read_text(encoding="utf-8"))

    any_problem = False
    summary_parts: list[str] = []
    for build in builds:
        merged, issues = verify_build(options.artifacts, build, shard_names, records[build], full_run)
        if issues:
            any_problem = True
            print(f"[{build}] Problems:")
            for line in issues:
                print(f"  - {line}")
        else:
            print(f"[{build}] All {len(merged)} merged checks across {len(shard_names)} shards gave the expected result.")
        summary_parts.append(markdown(f"Real window merged ({build})", merged))

    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as output:
            output.write("\n".join(summary_parts))
    return 1 if any_problem else 0


if __name__ == "__main__":
    raise SystemExit(main())
