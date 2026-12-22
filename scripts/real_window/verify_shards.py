#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Verify merged results across all real-window shards for each build.

Each shard enforces per-shard failures and unexpected passes. On a full run, this script merges
all shard results.json files per build and verifies that every expected shard reported and every
failure that Tests/RealWindowTests/builds.json lists for the build and its engine was checked and failed.
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from evidence import Check, expected_failures, markdown, problems
from toolchain import UNKNOWN, format_toolchain_lines, tested_engine


ROOT = Path(__file__).resolve().parents[2]
BUILDS = ROOT / "Tests/RealWindowTests/builds.json"


def load_checks(path: Path) -> list[Check]:
    data = json.loads(path.read_text(encoding="utf-8"))
    return [Check(item["case"], item["name"], item["status"], item.get("detail", ""))
            for item in data.get("checks", [])]


def load_build(path: Path) -> dict | None:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    build = data.get("build")
    return build if isinstance(build, dict) else None


def find_build_info(artifacts: Path, build: str, shard_names: list[str],
                    single_artifact: bool = False) -> dict | None:
    for shard in shard_names:
        result = find_shard_result(artifacts, build, shard, single_artifact=single_artifact)
        if result and (info := load_build(result)) is not None:
            return info
    return None


def toolchain_comparison(builds_info: dict[str, dict | None]) -> str:
    """Render a side-by-side Markdown table comparing build and toolchain metadata."""
    if not builds_info:
        return ""
    names = list(builds_info.keys())
    per_build: dict[str, dict[str, str]] = {}
    fields: list[str] = []
    for name in names:
        rows = format_toolchain_lines(builds_info[name]) if builds_info[name] is not None else []
        per_build[name] = dict(rows)
        for field_name, _ in rows:
            if field_name not in fields:
                fields.append(field_name)
    if not fields:
        fields = ["Source", "Version", "Runner macOS", "Build target", "Linked frameworks",
                  "Helper Xcode / SDK", "Signing"]
    header = "| Field | " + " | ".join(names) + " |"
    divider = "| --- | " + " | ".join("---" for _ in names) + " |"
    lines = ["## Builds and toolchains", "", header, divider]
    for field_name in fields:
        values = [per_build[name].get(field_name, UNKNOWN).replace("|", "/") for name in names]
        lines.append(f"| {field_name} | " + " | ".join(values) + " |")
    lines.append("")
    return "\n".join(lines)


def find_shard_result(artifacts: Path, build: str, shard: str, single_artifact: bool = False) -> Path | None:
    if not artifacts.is_dir():
        return None
    prefix = f"real-window-{build}-{shard}-"
    matches = sorted(
        (entry / "results.json" for entry in artifacts.iterdir()
         if entry.is_dir() and entry.name.startswith(prefix) and (entry / "results.json").is_file()),
        key=lambda path: int(path.parent.name.rsplit("-", 1)[-1])
        if path.parent.name.rsplit("-", 1)[-1].isdigit() else -1,
    )
    if matches:
        return matches[-1]
    if single_artifact and (flat := artifacts / "results.json").is_file():
        info = load_build(flat)
        if not info or info.get("name") in (None, build):
            return flat
    return None


def verify_build(artifacts: Path, build: str, shard_names: list[str], record: dict,
                 full_run: bool, single_artifact: bool = False,
                 engine: int | None = None) -> tuple[list[Check], list[str]]:
    merged: list[Check] = []
    missing: list[str] = []
    for shard in shard_names:
        result = find_shard_result(artifacts, build, shard, single_artifact=single_artifact)
        if not result:
            missing.append(f"shard {shard}: missing results.json")
            continue
        merged.extend(load_checks(result))
    known = expected_failures(record, engine)[0] if full_run else {}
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
    single_artifact = len(builds) == 1 and len(shard_names) == 1
    builds_info: dict[str, dict | None] = {}
    check_sections: list[str] = []
    for build in builds:
        builds_info[build] = find_build_info(options.artifacts, build, shard_names, single_artifact=single_artifact)
        merged, issues = verify_build(options.artifacts, build, shard_names, records[build], full_run,
                                      single_artifact=single_artifact, engine=tested_engine(builds_info[build]))
        if issues:
            any_problem = True
            print(f"[{build}] Problems:")
            for line in issues:
                print(f"  - {line}")
        else:
            print(f"[{build}] All {len(merged)} merged checks across {len(shard_names)} shards gave the expected result.")
        check_sections.append(markdown(f"Real window merged ({build})", merged))

    summary_parts = [toolchain_comparison(builds_info), *check_sections]
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as output:
            output.write("\n".join(summary_parts))
    return 1 if any_problem else 0


if __name__ == "__main__":
    raise SystemExit(main())
