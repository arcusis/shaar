#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Verify merged results across all real-window shards for each build.

Each shard enforces per-shard failures and unexpected passes. On a full run, this script merges
all shard results.json files per build and verifies that every expected shard reported and every
failure that Tests/RealWindowTests/builds.json lists for the build and its engine was checked and failed. A failure
that is listed for a scenario counts only if the run had that scenario.

A candidate with another engine than the branch pins says nothing about that engine. The run says so at the top,
and it fails unless somebody chose the candidate.

It also writes the one result file that release_gate.py reads before a release.
"""

from __future__ import annotations

import argparse
from collections import Counter
from collections.abc import Collection
import json
import os
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from baseline_cache import BaselineCacheError, build_snapshot, load_snapshot, save_snapshot, suite_version
from evidence import (FAILED_FULLSCREEN, FIRST_CLICK, KNOWN_FAILURE, NOT_TESTED, PASS, Check, expected_failures,
                      issue_for, problems, round_n, short_report)
from scenarios.public_sites import ENTERS, HOLDS, SITES
from select_runs import DEFAULT_RUNNER, ENGINE_PIN
from toolchain import UNKNOWN, engine_tag, format_toolchain_lines, tested_engine


ROOT = Path(__file__).resolve().parents[2]
BUILDS = ROOT / "Tests/RealWindowTests/builds.json"
PACKAGE = ("source", "release", "run", "headSha", "headBranch", "sha256")
# Only a case that went wrong has these, and it says so in another check as well.
AFTER_A_FAILURE = (" runs to its end", FAILED_FULLSCREEN)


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


def build_infos(artifacts: Path, build: str, shard_names: list[str], single_artifact: bool = False) -> list[dict]:
    results = (find_shard_result(artifacts, build, shard, single_artifact=single_artifact) for shard in shard_names)
    return [info for result in results if result and (info := load_build(result)) is not None]


def package_of(info: dict) -> dict:
    """Which package a shard installed."""
    install = info.get("install") or {}
    return {key: install[key] for key in PACKAGE if key in install}


def package_problems(infos: list[dict]) -> list[str]:
    """Every shard installs the build by itself, so each says which one it got."""
    packages = {json.dumps(package_of(info), sort_keys=True) for info in infos}
    return ["the shards did not test the same package"] if len(packages) > 1 else []


def engine_difference(candidate: dict | None, pinned: str) -> str:
    """Why the run is no test of the engine that this branch pins. Empty when the candidate has that engine."""
    if candidate is None:
        return ""
    tested = (candidate.get("toolchain") or {}).get("engine") or UNKNOWN
    if tested == pinned:
        return ""
    return (f"This run does not test the engine of this branch. The branch pins {pinned}, the candidate has {tested}. "
            "Start the workflow by hand on this branch, with the Source checks run of this branch as candidate_run.")


def announce(difference: str, chosen: bool) -> str:
    """Puts the difference at the top of the run, and returns it for the top of the summary."""
    if not difference:
        return ""
    print(f"::{'warning' if chosen else 'error'} title=Another engine was tested::{difference}")
    return f"> [!CAUTION]\n> {difference}\n"


def proven_sites(checks: list[Check]) -> list[str]:
    """The different sites where a real click entered fullscreen and it held."""
    passed = {item.key for item in checks if item.status == PASS}
    return sorted({site.provider or site.name for site in SITES
                   if {f"site {site.name} / {ENTERS}", f"site {site.name} / {HOLDS}"} <= passed})


def excused_failures(checks: list[Check], record: dict, engine: int | None, release: bool) -> dict[str, str | None]:
    """The failures that a shard did not count, with their issues. None: nothing excuses it in this run."""
    known, intermittent = expected_failures(record, engine, release)
    return {round_n(item.key): issue_for(item, known) or issue_for(item, intermittent)
            for item in checks if item.status == KNOWN_FAILURE}


def build_result(infos: list[dict], checks: list[Check], excused: dict[str, str | None], issues: list[str]) -> dict:
    info = infos[0] if infos else {}
    return {"package": package_of(info), "toolchain": info.get("toolchain", {}),
            "counts": dict(Counter(item.status for item in checks)),
            "not_tested": {item.key: item.detail for item in checks if item.status == NOT_TESTED},
            "known_failures": excused, "proven_sites": proven_sites(checks), "problems": issues}


def compared_name(item: Check) -> str:
    """Every scenario checks the first click, but the Mac loses some. One scenario of the candidate is enough."""
    return FIRST_CLICK if item.name == FIRST_CLICK else round_n(item.key)


def tested_check_names(checks: list[Check]) -> list[str]:
    return sorted({compared_name(item) for item in checks
                   if item.status != NOT_TESTED and not any(text in item.name for text in AFTER_A_FAILURE)})


def missing_checks(released: list[Check], candidate: list[Check]) -> list[str]:
    """What gave a result for the last release and is not even mentioned for the candidate."""
    present = {compared_name(item) for item in candidate}
    return sorted(set(tested_check_names(released)) - present)


def missing_from_cached(checked_names: Collection[str], candidate: list[Check]) -> list[str]:
    present = {compared_name(item) for item in candidate}
    return sorted(set(checked_names) - present)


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
                 engine: int | None = None, release: bool = False,
                 scenarios: Collection[str] | None = None) -> tuple[dict[str, list[Check]], list[str]]:
    """The checks of each shard, and why they do not count as a success."""
    jobs: dict[str, list[Check]] = {}
    missing: list[str] = []
    for shard in shard_names:
        result = find_shard_result(artifacts, build, shard, single_artifact=single_artifact)
        jobs[shard] = load_checks(result) if result else []
        if not result:
            missing.append(f"shard {shard}: missing results.json")
    known = expected_failures(record, engine, release, scenarios)[0] if full_run else {}
    return jobs, [*missing, *problems(all_checks(jobs), known)]


def all_checks(jobs: dict[str, list[Check]]) -> list[Check]:
    return [item for checks in jobs.values() for item in checks]


def write_result(path: Path, result: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(result, indent=1) + "\n", encoding="utf-8")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--artifacts", type=Path, required=True)
    parser.add_argument("--builds", required=True, help="JSON list of build names")
    parser.add_argument("--shards", required=True, help="JSON list of shard objects")
    parser.add_argument("--full-run", default="false")
    parser.add_argument("--release", default="", help="true excuses nothing that waits for a newer engine")
    parser.add_argument("--test-jobs", default="", help="how the test jobs ended together, as GitHub names it")
    parser.add_argument("--candidate-run", default="",
                        help="the Source checks run that somebody chose as the candidate")
    parser.add_argument("--output", type=Path, help="write the result file for the release here")
    parser.add_argument("--runner", default=DEFAULT_RUNNER, help="runner label used for baseline cache keying")
    parser.add_argument("--baseline-cache", type=Path, help="reuse a verified baseline snapshot from this file")
    parser.add_argument("--save-baseline", type=Path, help="write a verified baseline snapshot to this file")
    options = parser.parse_args()

    builds: list[str] = json.loads(options.builds)
    shards = json.loads(options.shards)
    shard_names = [item["name"] for item in shards]
    scenarios = {name for item in shards for name in item["scenarios"].split(",")}
    full_run = options.full_run.lower() == "true"
    release = options.release == "true"
    records = json.loads(BUILDS.read_text(encoding="utf-8"))

    any_problem = False
    difference = ""
    single_artifact = len(builds) == 1 and len(shard_names) == 1
    builds_info: dict[str, dict | None] = {}
    checks: dict[str, list[Check]] = {}
    results: dict[str, dict] = {}
    check_sections: list[str] = []
    for build in builds:
        infos = build_infos(options.artifacts, build, shard_names, single_artifact=single_artifact)
        builds_info[build] = next(iter(infos), None)
        engine = tested_engine(builds_info[build])
        jobs, issues = verify_build(options.artifacts, build, shard_names, records[build], full_run,
                                    single_artifact=single_artifact, engine=engine, release=release,
                                    scenarios=scenarios)
        merged = all_checks(jobs)
        excused = excused_failures(merged, records[build], engine, release)
        issues += package_problems(infos)
        if build == "candidate":
            difference = engine_difference(builds_info[build], engine_tag(ENGINE_PIN))
            issues += [difference] if difference and not options.candidate_run else []
        issues += [f"{key}: excused without an entry for this run" for key, issue in excused.items() if not issue]
        checks[build], results[build] = merged, build_result(infos, merged, excused, issues)
        if issues:
            any_problem = True
            print(f"[{build}] Problems:")
            for line in issues:
                print(f"  - {line}")
        else:
            print(f"[{build}] All {len(merged)} merged checks across {len(shard_names)} shards gave the expected result.")
        check_sections.append(short_report(f"Real window merged ({build})", jobs))

    baseline_record = records.get("baseline", {})
    baseline_release = baseline_record.get("release", "unknown")
    cached_checked_names: list[str] | None = None

    if "baseline" not in builds and options.baseline_cache:
        version = suite_version(ROOT, options.runner, baseline_record)
        try:
            snapshot = load_snapshot(options.baseline_cache, expected_version=version,
                                     expected_release=baseline_release, expected_runner=options.runner,
                                     expected_shards=shard_names)
            results["baseline"] = {
                **snapshot["build"],
                "reused_from": {
                    "run": snapshot["source_run"],
                    "attempt": snapshot["source_attempt"],
                    "commit": snapshot["source_commit"],
                    "suite_version": snapshot["suite_version"],
                },
            }
            cached_checked_names = snapshot["checked_names"]
            print(f"[baseline] Reused verified snapshot from run {snapshot['source_run']} "
                  f"({len(cached_checked_names)} checks).")
        except BaselineCacheError as error:
            any_problem = True
            results["baseline"] = {"package": {}, "toolchain": {}, "counts": {}, "not_tested": {},
                                   "known_failures": {}, "proven_sites": [],
                                   "problems": [f"baseline cache invalid: {error}"]}
            print(f"[baseline] Problems:\n  - baseline cache invalid: {error}")

    if "baseline" in builds and options.save_baseline and full_run and not results["baseline"]["problems"]:
        version = suite_version(ROOT, options.runner, baseline_record)
        snapshot = build_snapshot(
            version=version,
            baseline_release=baseline_release,
            runner=options.runner,
            source_run=int(os.environ.get("GITHUB_RUN_ID", "0")),
            source_attempt=int(os.environ.get("GITHUB_RUN_ATTEMPT", "1")),
            source_commit=os.environ.get("GITHUB_SHA", ""),
            shards=shard_names,
            build_result=results["baseline"],
            checked_names=tested_check_names(checks.get("baseline", [])),
        )
        save_snapshot(options.save_baseline, snapshot)

    missing = (missing_from_cached(cached_checked_names, checks.get("candidate", []))
               if cached_checked_names is not None
               else missing_checks(checks.get("baseline", []), checks.get("candidate", [])))

    if options.output:
        write_result(options.output, {
            "commit": os.environ["GITHUB_SHA"], "run": int(os.environ["GITHUB_RUN_ID"]),
            "attempt": int(os.environ["GITHUB_RUN_ATTEMPT"]), "full_run": full_run, "release": release,
            "test_jobs": options.test_jobs, "builds": results,
            "missing_from_candidate": missing})
    summary_parts = [announce(difference, bool(options.candidate_run)), toolchain_comparison(builds_info),
                     *check_sections]
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as output:
            output.write("\n".join(summary_parts))
    return 1 if any_problem else 0


if __name__ == "__main__":
    raise SystemExit(main())
