#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""No release without a full real-window run of the same commit (#3974).

release.sh calls this three times. `check` runs before the build. It reads the result file that the run's
verify job wrote, not the green mark, because GitHub accepts a skipped job as well. `compare` runs
before anything is signed and compares the bundle that was just built with the one that was tested.
`coverage` checks a local result file against Tests/RealWindowTests/not_tested.json (used by the
nightly workflow on macOS 26 and macOS 27 so an unallowlisted `not tested` check fails the run).

A check that was not tested, or that the last release has and the candidate has not, stops the
release unless Tests/RealWindowTests/not_tested.json names it. So does an entry that is past its
date or no longer needed. An entry for a public video site may be there without being needed,
because the site decides whether it plays a video for a hosted runner. In return, fullscreen must
have held on at least PROVEN_SITES different sites. A failure on any site stops the release.
The entry for NEEDED_SOMETIMES may be there without being needed too, and no other.

A round of loop_restart that misses the new start of the clip says nothing about Shaar. Each case may have
MISSED_ROUNDS of them, and `summary` names them.

Only a run that was started with `release` counts. It runs every scenario, and nothing that waits for
a newer engine is excused. `summary` names the known failures that stay in the release.
"""

from __future__ import annotations

import argparse
from collections import Counter
import datetime
import json
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from alert_delivery import CLICK_CHECKS, DURATION, helper_rejected
from evidence import round_n
from install_build import download_candidate, gh, sha256
from scenarios.loop_restart import RESTARTS, ROUNDS
from select_runs import ALLOWED_RUNNERS
from toolchain import UNKNOWN, inspect_bundle, tested_engine


ROOT = Path(__file__).resolve().parents[2]
NOT_TESTED = ROOT / "Tests/RealWindowTests/not_tested.json"
REAL_WINDOW = ".github/workflows/real-window.yml"
SOURCE_CHECKS = ".github/workflows/source-checks.yml"
FIELDS = ("reason", "issue", "person", "until")
PROVEN_SITES = 3
MISSED_ROUNDS = 2
# Only these exact checks depend on whether the runner accepts a swipe or validates an ad hoc helper.
ALERT_APPEARANCE = {"persistent alert stays after 60s": "the persistent alert appears on screen",
                    "second persistent alert": "the banner is on screen"}
ALERT_CHECKS = frozenset({
    *(f"persistent alert stays after 60s / {name}" for name in (DURATION, *CLICK_CHECKS)),
    "second persistent alert / the second alert stays on screen until clicked",
})
NEEDED_SOMETIMES = ALERT_CHECKS | {"own window, two quick swipes / the page stays fullscreen"}
# What must be the same in the tested and in the released bundle. The signature and the Mac differ.
COMPARED = ("minos", "sdk", "linker", "libs", "dt_xcode_build", "dt_sdk_build", "engine", "engine_uuid")


def run_problems(name: str, run: dict, workflow: str, event: str, commit: str) -> list[str]:
    """Whether GitHub describes the run as a successful one of this workflow on production, for this commit."""
    expected = {"path": workflow, "event": event, "head_branch": "production", "head_sha": commit,
                "status": "completed", "conclusion": "success"}
    actual = {**run, "path": str(run.get("path", "")).split("@")[0]}
    return [f"{name}: {key} is {actual.get(key)}, expected {wanted}"
            for key, wanted in expected.items() if actual.get(key) != wanted]


def result_problems(result: dict, run: dict, commit: str) -> list[str]:
    """Whether the result file belongs to this run and commit, and every job and check was fine."""
    candidate = result["builds"].get("candidate", {})
    package = candidate.get("package", {})
    expected = {"commit": (result["commit"], commit), "run": (result["run"], run["id"]),
                "attempt": (result["attempt"], run["run_attempt"]), "all scenarios": (result["full_run"], True),
                "release run": (result["release"], True),
                "test jobs": (result["test_jobs"], "success"),
                "builds": (sorted(result["builds"]), ["baseline", "candidate"]),
                "commit of the tested package": (package.get("headSha"), commit)}
    found = [f"{name}: {actual}, expected {wanted}" for name, (actual, wanted) in expected.items() if actual != wanted]
    if not package.get("sha256"):
        found.append("the SHA-256 of the tested package is not recorded")
    if tested_engine(candidate) is None:
        found.append("nobody knows which engine the tested app has")
    return found + [f"{name}: {problem}" for name, build in result["builds"].items() for problem in build["problems"]]


def entry_problems(entry: dict, today: datetime.date) -> list[str]:
    checks = entry.get("checks") or []
    name = f"not_tested.json, {checks[0] if checks else 'an entry without checks'}"
    if not checks or not all(entry.get(field) for field in FIELDS) or not re.fullmatch(r"#\d+", entry["issue"]):
        return [f"{name}: needs checks, {', '.join(FIELDS)}"]
    if datetime.date.fromisoformat(entry["until"]) < today:
        return [f"{name}: allowed until {entry['until']} only; ask the {entry['person']} ({entry['issue']})"]
    return []


def site_problems(entry: dict) -> list[str]:
    """The mark for a public site covers the checks of exactly that site and nothing else."""
    if "public_site" not in entry:
        return []
    return [f"not_tested.json, {check}: not a check of the public site {entry['public_site']}"
            for check in entry.get("checks") or [] if not check.startswith(f"site {entry['public_site']} / ")]


def sometimes_problems(entry: dict) -> list[str]:
    """Every other entry has to go as soon as its check was tested."""
    if "needed" not in entry:
        return []
    return [f"not_tested.json, {check}: may not be marked as needed {entry['needed']}"
            for check in entry.get("checks") or [] if entry["needed"] != "sometimes" or check not in NEEDED_SOMETIMES]


def alert_proven(candidate: dict, key: str) -> bool:
    """Recheck the actual request evidence, even if a scenario marked the check untested."""
    case = key.split(" / ", 1)[0]
    if candidate.get("toolchain", {}).get("signing") != "adhoc":
        return False
    required = {f"{case} / {ALERT_APPEARANCE[case]}", f"{case} / the site is told that the notification is shown"}
    passed = set(candidate.get("tested", [])) - set(candidate.get("known_failures", {}))
    if not required <= passed or key in passed:
        return False
    try:
        proof = json.loads(candidate["not_tested"].get(key, ""))
    except (TypeError, ValueError):
        return False
    if not isinstance(proof, dict) or proof.get("case") != case or proof.get("signing") != "adhoc":
        return False
    if type(proof.get("shown")) is not int or proof["shown"] != 1:
        return False
    origin, lines = proof.get("origin"), proof.get("lines")
    if not isinstance(origin, str) or not re.fullmatch(r"http://127\.0\.0\.1:[0-9]{1,5}", origin):
        return False
    if not isinstance(lines, list) or not all(isinstance(line, str) for line in lines):
        return False
    try:
        start, end = (datetime.datetime.fromisoformat(proof[field]) for field in ("start", "end"))
        times = [datetime.datetime.fromisoformat(line[:23]) for line in lines]
        if not times or times != sorted(times) or not start <= times[0] <= times[-1] <= end:
            return False
        if not 0 < (end - start).total_seconds() <= 45:
            return False
    except (KeyError, TypeError, ValueError):
        return False
    return helper_rejected(lines, origin, proof["signing"])


def runner_problems(entry: dict) -> list[str]:
    """An entry scoped to specific runners must name a non-empty list of known runner labels."""
    if "runners" not in entry:
        return []
    runners = entry["runners"]
    if (isinstance(runners, list) and runners
            and all(isinstance(item, str) and item in ALLOWED_RUNNERS for item in runners)):
        return []
    checks = entry.get("checks") or []
    name = f"not_tested.json, {checks[0] if checks else 'an entry without checks'}"
    return [f"{name}: invalid runners {runners!r}; expected a non-empty list from {', '.join(ALLOWED_RUNNERS)}"]


def entry_applies(entry: dict, runner: str | None) -> bool:
    """Whether an allowlist entry applies to the current runner."""
    if "runners" not in entry:
        return True
    runners = entry["runners"]
    return isinstance(runners, list) and runner in runners


def proof_problems(sites: list[str]) -> list[str]:
    """Without this, a day without network would pass as "not tested" on every site."""
    if len(set(sites)) >= PROVEN_SITES:
        return []
    return [f"fullscreen held on {len(set(sites))} public sites ({', '.join(sites) or 'none'}), "
            f"expected at least {PROVEN_SITES}"]


def missed_rounds(result: dict) -> Counter[str]:
    """How many rounds of each case left at the wrong moment."""
    not_tested = result["builds"]["candidate"]["not_tested"]
    return Counter(round_n(key) for key in not_tested if f" / {RESTARTS} (round " in key)


def missed_rounds_problems(missed: Counter[str]) -> list[str]:
    return [f"{key}: {count} of {ROUNDS} rounds missed the moment, expected at most {MISSED_ROUNDS}"
            for key, count in missed.items() if count > MISSED_ROUNDS]


def coverage_problems(result: dict, allowed: list[dict], today: datetime.date,
                      runner: str | None = None) -> list[str]:
    """Compares what the candidate run left out with the list of what it may leave out."""
    active_runner = runner if runner is not None else result.get("runner")
    runner_errors = ([f"unknown runner {active_runner!r}; expected one of {', '.join(ALLOWED_RUNNERS)}"]
                     if active_runner is not None and active_runner not in ALLOWED_RUNNERS else [])
    left_out = {round_n(key): f"not tested ({reason[:200]})"
                for key, reason in result["builds"]["candidate"]["not_tested"].items()}
    left_out |= dict.fromkeys(result["missing_from_candidate"], "checked for the last release, not for the candidate")
    missed = missed_rounds(result)
    applicable = [entry for entry in allowed if entry_applies(entry, active_runner)]
    listed = {check for entry in applicable for check in entry.get("checks") or []}
    needed = {check for entry in applicable if not entry.keys() & {"public_site", "needed"}
              for check in entry.get("checks") or []}
    if "baseline" in result["builds"]:
        unneeded = sorted(needed - set(left_out))
    else:
        # A candidate-only run (such as nightly) has no baseline to populate missing_from_candidate,
        # so baseline-only allowlist entries (e.g. update checks) cannot be judged absent. Any check
        # listed for the current runner that actually ran (or any runner-scoped entry no longer left
        # out) is stale and must be removed.
        ran = {round_n(key) for key in result["builds"]["candidate"].get("tested") or []}
        scoped_needed = {check for entry in applicable
                         if "runners" in entry and not entry.keys() & {"public_site", "needed"}
                         for check in entry.get("checks") or []}
        unneeded = sorted(((needed & ran) | scoped_needed) - set(left_out))
    return [*runner_errors,
            *(problem for entry in allowed
              for problem in [*entry_problems(entry, today), *site_problems(entry),
                              *sometimes_problems(entry), *runner_problems(entry)]),
            *proof_problems(result["builds"]["candidate"]["proven_sites"]),
            *missed_rounds_problems(missed),
            *(f"{key}: missing alert proof" for key in sorted(ALERT_CHECKS.intersection(left_out))
              if key in result["missing_from_candidate"] or not alert_proven(result["builds"]["candidate"], key)),
            *(f"{key}: {why}" for key, why in left_out.items() if key not in listed and key not in missed),
            *(f"not_tested.json, {key}: no longer needed, remove it" for key in unneeded)]


def differences(tested: dict, built: dict) -> list[str]:
    """What differs between two bundles. A value that nobody knows is no proof, so it counts as well."""
    return [f"{key}: tested {tested.get(key)}, built {built.get(key)}" for key in COMPARED
            if tested.get(key) != built.get(key) or UNKNOWN in str(tested.get(key, UNKNOWN))]


def workflow_run(repository: str, run: int) -> dict:
    return json.loads(gh("api", f"repos/{repository}/actions/runs/{run}"))


def download_result(repository: str, run: dict) -> dict:
    name = f"verified-real-window-{run['id']}-{run['run_attempt']}"
    with tempfile.TemporaryDirectory() as directory:
        gh("run", "download", str(run["id"]), "-R", repository, "--name", name, "--dir", directory)
        return json.loads((Path(directory) / "real-window-result.json").read_text(encoding="utf-8"))


def package_problems(repository: str, package: dict, commit: str) -> list[str]:
    """Whether the tested package is the one that Source checks built from this commit on production."""
    source = package["run"]
    found = run_problems(f"Source checks {source}", workflow_run(repository, source), SOURCE_CHECKS, "push", commit)
    if found:
        return found
    with tempfile.TemporaryDirectory() as directory:
        actual = sha256(download_candidate(repository, source, Path(directory)))
    return [] if actual == package["sha256"] else [f"tested package {package['sha256']}, Source checks built {actual}"]


def check(repository: str, commit: str, number: int, today: datetime.date) -> tuple[dict, list[str]]:
    run = workflow_run(repository, number)
    found = run_problems(f"real-window run {number}", run, REAL_WINDOW, "workflow_dispatch", commit)
    if found:
        return {}, found
    result = download_result(repository, run)
    found = result_problems(result, run, commit)
    if found:
        return result, found
    allowed = json.loads(NOT_TESTED.read_text(encoding="utf-8"))
    return result, [*coverage_problems(result, allowed, today),
                    *package_problems(repository, result["builds"]["candidate"]["package"], commit)]


def summary(result: dict) -> str:
    candidate = result["builds"]["candidate"]
    counts = ", ".join(f"{count} {status}" for status, count in candidate["counts"].items())
    stay = [f"  - {check} ({issue})" for check, issue in sorted(candidate["known_failures"].items())]
    missed = [f"  - {check}: {count} of {ROUNDS}" for check, count in sorted(missed_rounds(result).items())]
    return "\n".join([f"Real-window run {result['run']} allows the release of {result['commit']}: {counts}.",
                      f"Tested package: SHA-256 {candidate['package']['sha256']}",
                      f"Known failures that stay in this release: {len(stay) or 'none'}", *stay,
                      f"Cases with rounds that missed the moment and say nothing: {len(missed) or 'none'}", *missed])


def report(problems: list[str], success: str,
           heading: str = "error: the real-window tests do not allow this release:") -> int:
    if not problems:
        print(success)
        return 0
    print(heading, file=sys.stderr)
    print(*(f"  - {problem}" for problem in problems), sep="\n", file=sys.stderr)
    return 1


def argument_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    before = commands.add_parser("check", help="whether a run allows the release of a commit")
    before.add_argument("--repository", required=True)
    before.add_argument("--commit", required=True)
    before.add_argument("--run", type=int, required=True)
    before.add_argument("--save", type=Path, help="keep the result file here for compare")
    cov = commands.add_parser("coverage", help="whether a result file left out any check that is not on the list")
    cov.add_argument("--result", type=Path, required=True)
    cov.add_argument("--runner", choices=ALLOWED_RUNNERS, default=None,
                     help="macOS runner label for runner-scoped entries (defaults to result metadata)")
    last = commands.add_parser("summary", help="what the saved result of check says, for the person who publishes")
    last.add_argument("--result", type=Path, required=True)
    after = commands.add_parser("compare", help="whether a bundle was built like the tested one")
    after.add_argument("--result", type=Path, required=True)
    after.add_argument("--app", type=Path, required=True)
    return parser


def run_command(options: argparse.Namespace) -> int:
    if options.command == "coverage":
        result = json.loads(options.result.read_text(encoding="utf-8"))
        allowed = json.loads(NOT_TESTED.read_text(encoding="utf-8"))
        today = datetime.datetime.now(datetime.timezone.utc).date()
        return report(coverage_problems(result, allowed, today, runner=options.runner),
                      "Every untested check is listed in Tests/RealWindowTests/not_tested.json.",
                      heading="error: the real-window coverage check failed:")
    if options.command == "summary":
        return report([], summary(json.loads(options.result.read_text(encoding="utf-8"))))
    if options.command == "compare":
        tested = json.loads(options.result.read_text(encoding="utf-8"))["builds"]["candidate"]["toolchain"]
        return report(differences(tested, inspect_bundle(options.app)),
                      "The bundle has the engine and the toolchain of the tested one.")
    result, problems = check(options.repository, options.commit, options.run,
                             datetime.datetime.now(datetime.timezone.utc).date())
    if problems:
        return report(problems, "")
    if options.save:
        options.save.parent.mkdir(parents=True, exist_ok=True)
        options.save.write_text(json.dumps(result, indent=1) + "\n", encoding="utf-8")
    return report([], summary(result))


def main(arguments: list[str] | None = None) -> int:
    options = argument_parser().parse_args(arguments)
    try:
        return run_command(options)
    except subprocess.CalledProcessError as error:
        return report([f"GitHub does not have it: {(error.stderr or str(error)).strip()}"], "")
    except (KeyError, TypeError, ValueError, AttributeError, OSError) as error:
        return report([f"the result cannot be read: {type(error).__name__}: {error}"], "")


if __name__ == "__main__":
    raise SystemExit(main())
