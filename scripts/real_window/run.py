#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Test the installed shipping app in a visible window. See Notebook/Real_Window_Tests.md.

It takes over the screen, mouse and keyboard and deletes the app's profile, so it refuses to run
anywhere but on a GitHub Actions runner.
"""

from __future__ import annotations

import argparse
import importlib
import json
import os
from pathlib import Path
import sys
import traceback

sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import Browser, BrowserError
from desktop import Desktop, DesktopError
from evidence import Evidence, apply_known_failures, markdown, problems, write_report
from site_server import Site


ROOT = Path(__file__).resolve().parents[2]
BUILDS = ROOT / "Tests/RealWindowTests/builds.json"
SCENARIOS = ("launch", "fullscreen", "windows", "public_sites")


def require_screen(desktop: Desktop) -> dict:
    """Input that macOS drops silently would look like an app that ignores it."""
    session = desktop.session()
    missing = [key for key in ("accessibility", "screenCapture", "postEvents", "onConsole") if not session[key]]
    if missing or session["locked"] or not session["screens"]:
        raise DesktopError(f"No usable screen: missing {missing}, locked {session['locked']}")
    return session


def run_scenario(name: str, browser: Browser, evidence: Evidence) -> None:
    """Each scenario starts with a new profile and the first-run window."""
    try:
        browser.reset_profile()
        browser.launch()
        browser.desktop.screenshot(evidence.path(name, "0-first-run.png"))
        browser.skip_first_run()
        importlib.import_module(f"scenarios.{name}").run(browser, evidence)
    except Exception as error:  # One broken scenario must not hide the others.
        traceback.print_exc()
        browser.desktop.screenshot(evidence.path(name, "9-stopped.png"))
        evidence.save(name, "9-stopped-tree.json", browser.desktop.tree(browser.pid) if browser.running() else {})
        evidence.check(name, "the scenario runs to its end", False, f"{type(error).__name__}: {error}")
    finally:
        if browser.running() and not browser.quit():
            evidence.check(name, "the app quits afterwards", False, browser.pid)
            raise BrowserError("The app did not quit, so the next scenario cannot start clean")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", required=True, help="a name in Tests/RealWindowTests/builds.json")
    parser.add_argument("--app", type=Path, default=Path("/Applications/Shaar.app"))
    parser.add_argument("--output", type=Path, default=ROOT / "build/real-window")
    parser.add_argument("--scenarios", default="", help="comma separated; empty runs all")
    options = parser.parse_args()
    if os.environ.get("GITHUB_ACTIONS") != "true":
        parser.error("this drives the real screen and deletes the profile; it runs on GitHub Actions only")
    chosen = [name for name in options.scenarios.split(",") if name] or list(SCENARIOS)
    if unknown := set(chosen) - set(SCENARIOS):
        parser.error(f"unknown scenarios: {', '.join(sorted(unknown))}")
    known = json.loads(BUILDS.read_text())[options.build]["known_failures"]

    desktop = Desktop(ROOT / "build/real-window-tools")
    evidence = Evidence(options.output)
    evidence.save("session", "session.json", require_screen(desktop))
    browser = Browser(options.app, desktop, Site())
    build = {"name": options.build, "version": browser.info["CFBundleShortVersionString"],
             "number": browser.info["CFBundleVersion"]}
    try:
        for name in chosen:
            run_scenario(name, browser, evidence)
    finally:
        checks = apply_known_failures(evidence.checks, known)
        write_report(options.output, build, checks)
        if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(summary, "a", encoding="utf-8") as output:
                output.write(markdown(f"Real window: {options.build}", checks))
    complete = known if len(chosen) == len(SCENARIOS) else {}
    failures = problems(checks, complete)
    print("\n".join(["Problems:", *failures] if failures else ["All checks gave the expected result."]))
    return bool(failures)


if __name__ == "__main__":
    raise SystemExit(main())
