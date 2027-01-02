#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Fail the stable required check on failed, cancelled or unexpectedly skipped stages."""

from functools import partial
import json
import os
import sys
from pathlib import Path

from ci_support import output_file


# These block whatever CI_ADVISORY_STAGES says. The private-window check reads its result out of the
# engine shards, so it blocks while the rest of the engine stage stays advisory (#3956).
ALWAYS_BLOCKING = frozenset({"plan", "nightly-health", "fast", "dependency-review", "codeql", "build", "text",
                             "private-window", "scale-benchmark"})


def advisory_stages(raw: str | None) -> set[str]:
    """Stages named in the CI_ADVISORY_STAGES repository variable report but do not block."""
    return {name.strip() for name in (raw or "").split(",") if name.strip()}


def parse_needs(raw: str) -> dict:
    """Parse the GitHub needs context and reject malformed stage results clearly."""
    try:
        needs = json.loads(raw)
    except json.JSONDecodeError as error:
        raise ValueError(f"CI_NEEDS is not valid JSON: {error.msg}") from error
    if not isinstance(needs, dict):
        raise ValueError("CI_NEEDS must be a JSON object mapping stages to results")
    for name, item in needs.items():
        if not isinstance(item, dict) or not isinstance(item.get("result"), str):
            raise ValueError(f"CI_NEEDS entry {name!r} must contain a string result")
    return needs


def gate_errors(needs: dict, full: bool, nightly: bool, website: bool = False,
                browsing: bool = False, shipping_guard: bool = False,
                advisory: set[str] | None = None, queue_verified: bool = False,
                quick: bool = False, merge_group: bool = False) -> list[str]:
    """A production push that reuses a successful merge-queue run expects only what it ran:
    code scanning and the shipping bundle. Fast gates and dependency review are skipped then."""
    expected = {"plan", "codeql"} if queue_verified else {"plan", "fast", "dependency-review", "codeql"}
    if merge_group:
        expected.add("nightly-health")
    native = {
        "python-tests", "build", "text", "coverage", "localization",
        "private-window", "shaar-engine-simulation", "shipping", "appstore", "inspector-contracts",
    }
    if quick:
        expected.update({"python-tests", "swift-compile"})
    if full:
        expected |= native
    if queue_verified:
        expected.add("shipping")
    if browsing:
        expected.add("basic-browsing")
    if website:
        expected.add("website")
    if shipping_guard:
        expected.add("shipping-probe-guard")
    deep_checks = {"sanitizers", "dead-code", "scale-benchmark"}
    if nightly:
        expected |= deep_checks
    optional = (native | deep_checks | {"swift-compile", "fast", "dependency-review", "basic-browsing",
                                        "website", "shipping-probe-guard", "nightly-health"}) - expected
    advisory = (advisory or set()) - ALWAYS_BLOCKING
    if quick:
        advisory -= {"python-tests", "swift-compile"}
    errors = [f"{name}: {needs.get(name, {}).get('result', 'missing')}"
              for name in sorted(expected - advisory) if needs.get(name, {}).get("result") != "success"]
    errors += [f"{name}: {item.get('result', 'missing')}"
               for name, item in needs.items()
               if name in optional - advisory and item.get("result") not in ("success", "skipped")]
    known = expected | optional
    errors += [f"{name}: not classified by CI required gate"
               for name in sorted(needs) if name not in known]
    return errors


def main() -> int:
    raw_needs = os.environ.get("CI_NEEDS")
    if not raw_needs:
        print("CI required gate: missing or empty environment variable CI_NEEDS", file=sys.stderr)
        return 2
    try:
        needs = parse_needs(raw_needs)
    except ValueError as error:
        print(f"CI gate error: {error}", file=sys.stderr)
        return 1

    required = ("CI_FULL", "CI_NIGHTLY", "GITHUB_STEP_SUMMARY")
    missing = next((name for name in required if not os.environ.get(name)), None)
    if missing:
        print(f"CI required gate: missing or empty environment variable {missing}", file=sys.stderr)
        return 2
    for name in ("CI_FULL", "CI_NIGHTLY", "CI_WEBSITE", "CI_BROWSING", "CI_SHIPPING_GUARD",
                 "CI_QUEUE_VERIFIED", "CI_QUICK", "CI_MERGE_GROUP"):
        value = os.environ.get(name)
        if value is not None and value not in ("true", "false"):
            print(f"CI required gate: {name} must be 'true' or 'false'", file=sys.stderr)
            return 2

    # Browsing shares the localization runner. Its step outcome precedes continue-on-error.
    if os.environ.get("CI_BROWSING") == "true":
        outputs = needs.get("localization", {}).get("outputs", {})
        needs["basic-browsing"] = {"result": outputs.get("browsing") or "missing"}
    advisory = advisory_stages(os.environ.get("CI_ADVISORY_STAGES"))
    problems = partial(gate_errors, needs, os.environ["CI_FULL"] == "true", os.environ["CI_NIGHTLY"] == "true",
                       os.environ.get("CI_WEBSITE") == "true",
                       os.environ.get("CI_BROWSING") == "true",
                       os.environ.get("CI_SHIPPING_GUARD") == "true",
                       quick=os.environ.get("CI_QUICK") == "true",
                       queue_verified=os.environ.get("CI_QUEUE_VERIFIED") == "true",
                       merge_group=os.environ.get("CI_MERGE_GROUP") == "true")
    errors = problems(advisory=advisory)
    warnings = [problem for problem in problems() if problem not in errors]
    with output_file(Path(os.environ["GITHUB_STEP_SUMMARY"])).open("a") as output:
        output.write("### CI required\n\n")
        if warnings:
            output.write("> [!WARNING]\n> Not passed, but not blocking: " + ", ".join(warnings) + "\n\n")
        output.write("| Stage | Result |\n| --- | --- |\n")
        for name, item in sorted(needs.items()):
            output.write(f"| {name} | {item['result']} |\n")
        if advisory:
            output.write("\nAdvisory (reported, not blocking): " + ", ".join(sorted(advisory)) + "\n")
        passed = "All blocking stages passed." if warnings else "All selected stages passed."
        output.write("\n" + ("\n".join(errors) or passed) + "\n")
    for warning in warnings:
        print(f"::warning title=Advisory stage did not pass::{warning}. It does not block, so read its log.")
    for error in errors:
        print(error)
    return int(bool(errors))


if __name__ == "__main__":
    raise SystemExit(main())
