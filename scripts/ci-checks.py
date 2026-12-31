#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Shared fast gates. Missing tools or checks fail rather than silently skipping."""

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

from ci_support import Commands, LOCAL_PYTHON_TEST_JOBS, ROOT, swift_package_pins
from git_content import snapshot, working_tree_id


def action_pin_errors(root: Path) -> list[str]:
    errors = []
    for path in sorted((root / ".github").rglob("*.y*ml")):
        for number, line in enumerate(path.read_text().splitlines(), 1):
            match = re.match(r"\s*(?:-\s*)?uses:\s*(.*?)\s*$", line)
            if not match:
                continue
            action = match[1].split(" #", 1)[0].strip("\"'")
            if not (action.startswith("./") or re.fullmatch(r"[\w./-]+@[0-9a-f]{40}", action)):
                errors.append(f"{path.relative_to(root)}:{number}: action must use a full SHA")
    return errors


def swift_pin_errors(root: Path) -> list[str]:
    try:
        pins = swift_package_pins(root)
    except ValueError as error:
        return [str(error)]
    return [f"Unpinned Swift dependency: {pin.get('identity')}" for pin in pins if not is_exact_pin(pin)]


def is_exact_pin(pin: dict) -> bool:
    state = pin.get("state", {})
    return bool(re.fullmatch(r"[0-9a-f]{40}", state.get("revision", "")) and state.get("version"))


def pin_errors(root: Path) -> list[str]:
    return action_pin_errors(root) + swift_pin_errors(root)


def tracked_shell_files() -> list[str]:
    files = [os.fsdecode(path) for path in subprocess.check_output(
        ["git", "ls-files", "-z"], cwd=ROOT).split(b"\0") if path]
    return [name for name in files if name.endswith(".sh") and not name.startswith("ThirdParty/")]


def gitleaks_command(report: str) -> list[str]:
    return ["gitleaks", "dir", "--no-banner", "--redact", "--ignore-gitleaks-allow", "--log-level", "warn",
            "--report-format", "json", "--report-path", report, "."]


def run_gitleaks(checks: Commands) -> int:
    """CI checks out tracked files only. Locally, scan a snapshot so ignored outputs and build/ are skipped."""
    if os.environ.get("GITHUB_ACTIONS"):
        return checks.run("gitleaks", gitleaks_command("build/ci/fast/gitleaks.json"))
    report = str(checks.directory / "gitleaks.json")
    with snapshot(ROOT, working_tree_id(ROOT)) as (source, environment):
        return checks.run("gitleaks", gitleaks_command(report), cwd=source, env=environment)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pins-only", action="store_true")
    parser.add_argument("--snapshot-only", action="store_true", help="Check a staged tree before it has a commit")
    parser.add_argument("--docs-only", action="store_true", help="Run checks needed for a docs-only diff")
    parser.add_argument("--skip-python", action="store_true", help="Run platform-independent gates without Python tests")
    options = parser.parse_args()
    incompatible = [name for name, selected in (
        ("--snapshot-only", options.snapshot_only),
        ("--docs-only", options.docs_only),
        ("--skip-python", options.skip_python),
    ) if selected]
    if options.pins_only and incompatible:
        parser.error("--pins-only cannot be combined with " + ", ".join(incompatible))
    if options.pins_only:
        errors = pin_errors(ROOT)
        for error in errors:
            print(error, file=sys.stderr)
        return int(bool(errors))
    checks = Commands("fast")
    commands = [
        ("sensitive-files", [sys.executable, "scripts/check-sensitive-files.py"]),
        ("format", ["swift", "format", "lint", "--strict", "--recursive", "Package.swift", "Sources", "Tests"]),
        ("scroll-indicators", [sys.executable, "scripts/check-scroll-indicators.py"]),
        ("license", [sys.executable, "scripts/check-license-headers.py"]),
        ("packaged-resources", [sys.executable, "scripts/check-packaged-resources.py"]),
        ("notebook", [sys.executable, "scripts/check-notebook-links.py"]),
        ("localization", [sys.executable, "scripts/check-localization.py", "--write-inventory"]),
        ("actionlint", ["actionlint", "-color"]),
        ("shellcheck", ["shellcheck", "-x", *tracked_shell_files()]),
        ("pins", [sys.executable, __file__, "--pins-only"]),
        ("gitleaks", None),
        ("secret-history", [sys.executable, "scripts/check-secret-history.py",
                            *(["--tree-only"] if options.snapshot_only else [])]),
        ("content-leaks", [sys.executable, "scripts/check-content-leaks.py",
                           *(["--tree-only"] if options.snapshot_only else [])]),
        ("python", [sys.executable, "scripts/test-python.py", *LOCAL_PYTHON_TEST_JOBS,
                    "--junit", "build/ci/fast/python.xml"]),
    ]
    if options.docs_only:
        commands = [command for command in commands if command[0] in {
            "sensitive-files", "notebook", "gitleaks", "secret-history", "content-leaks"
        }]
    elif options.skip_python:
        commands = [command for command in commands if command[0] != "python"]
    for name, arguments in commands:
        if name == "gitleaks":
            run_gitleaks(checks)
        else:
            checks.run(name, arguments)
    return checks.finish()


if __name__ == "__main__":
    raise SystemExit(main())
