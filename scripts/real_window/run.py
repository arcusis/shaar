#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Test the installed shipping app in a visible window. See Notebook/Verification/Real_Window_Tests.md.

It takes over the screen, mouse and keyboard and deletes the app's profile, so it refuses to run
anywhere but on a GitHub Actions runner.
"""

from __future__ import annotations

import argparse
import contextlib
import importlib
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import traceback

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(1, str(Path(__file__).resolve().parents[1]))
from browser import Browser, WindowLaunchTimeout
from ci_retry import record_retry
from crash_reports import CHECK as CRASH_CHECK, CrashWatch
from desktop import ClickNotCounted, Desktop, DesktopError
from evidence import (FIRST_CLICK, MOST_LOST_CLICKS, Evidence, apply_known_failures, expected_failures,
                      lost_clicks_text, problems, short_report, write_report)
from scenarios.certificate_choice import own_keychain
from select_runs import clicks_desktop_first
from site_server import Site
import toolchain


ROOT = Path(__file__).resolve().parents[2]
BUILDS = ROOT / "Tests/RealWindowTests/builds.json"
SCENARIOS = ROOT / "scripts/real_window/scenarios"
# The order for a full run. A scenario file that is not named here runs after these.
FIRST = ("fullscreen", "fullscreen_trace", "launch", "windows", "public_sites")
# In all others an update window would take the keyboard from the page.
LOOK_FOR_UPDATES = ("update", "update_window", "public_update", "signed_update")
STOP_SIGNALS = (signal.SIGINT, signal.SIGTERM)
CUT_OFF_CHECK = "every scenario runs to its end"


def available_scenarios() -> list[str]:
    names = sorted(path.stem for path in SCENARIOS.glob("*.py"))
    return sorted(names, key=lambda name: FIRST.index(name) if name in FIRST else len(FIRST))


def selected_scenarios(requested: str, available: list[str]) -> list[str]:
    """All scenarios for an empty request. An unknown name is an error, never a silent skip."""
    names = [name.strip() for name in requested.split(",") if name.strip()]
    if unknown := set(names) - set(available):
        raise ValueError(f"unknown scenarios: {', '.join(sorted(unknown))}")
    return names or available


def require_screen(desktop: Desktop) -> dict:
    """Input that macOS drops silently would look like an app that ignores it."""
    session = desktop.session()
    missing = [key for key in ("accessibility", "screenCapture", "postEvents", "onConsole") if not session[key]]
    if missing or session["locked"] or not session["screens"]:
        raise DesktopError(f"No usable screen: missing {missing}, locked {session['locked']}")
    return session


def judge_setup_clicks(name: str, browser: Browser, evidence: Evidence) -> None:
    """A click that macOS never counted says nothing about the app. One that it counted has to work."""
    lost = [item for item in browser.setup_clicks if not item["received"]]
    ignored = [item for item in browser.setup_clicks if item["received"] and not item["worked"]]
    if len(lost) < len(browser.setup_clicks):
        evidence.check(name, FIRST_CLICK, not ignored,
                       {"ignored by the app": ignored, "never counted by macOS": len(lost)})


def report_stop(name: str, evidence: Evidence, error: Exception) -> None:
    what = "the scenario runs to its end"
    if isinstance(error, ClickNotCounted):
        evidence.not_tested(name, what, str(error))
    else:
        evidence.check(name, what, False, f"{type(error).__name__}: {error}")


def launch_for_scenario(name: str, browser: Browser, evidence: Evidence) -> None:
    """Only retry a launch timeout before the scenario starts. CrashWatch spans both launches."""
    try:
        browser.launch()
    except WindowLaunchTimeout:
        browser.stop()
        browser.reset_profile()
        try:
            browser.launch()
        except Exception:
            record_retry(evidence.directory, name, "window launch timeout", False)
            raise
        record_retry(evidence.directory, name, "window launch timeout", True)


def run_scenario(name: str, browser: Browser, evidence: Evidence) -> None:
    """Each scenario starts with a new profile and the first-run window."""
    browser.ignored_clicks, browser.setup_clicks, browser.hidden_settings = [], [], ()
    browser.stderr_log = None
    browser.looks_for_updates = name in LOOK_FOR_UPDATES
    browser.site.reset()
    try:
        browser.desktop.assert_no_modifiers(f"at the start of scenario {name}")
        browser.reset_profile()
        launch_for_scenario(name, browser, evidence)
        browser.desktop.screenshot(evidence.path(name, "0-first-run.png"))
        browser.skip_first_run()
        importlib.import_module(f"scenarios.{name}").run(browser, evidence)
    except Exception as error:  # One broken scenario must not hide the others.
        traceback.print_exc()
        try:
            browser.desktop.screenshot(evidence.path(name, "9-stopped.png"))
        except Exception:
            traceback.print_exc()
        try:
            tree = browser.desktop.tree(browser.pid) if browser.running() else {}
            evidence.save(name, "9-stopped-tree.json", tree)
        except Exception:
            traceback.print_exc()
        report_stop(name, evidence, error)
    finally:
        if name.startswith("late_results_"):
            save_key_trace(browser, evidence, name)
        modifiers_stuck = False
        try:
            browser.desktop.assert_no_modifiers(f"at the end of scenario {name}")
        except DesktopError as modifier_error:
            modifiers_stuck = True
            evidence.check(name, "no modifier keys are held afterwards", False, str(modifier_error))
        if browser.ignored_clicks:
            evidence.save(name, "ignored-clicks.json", browser.ignored_clicks)
        judge_setup_clicks(name, browser, evidence)
        try:
            if browser.running():
                browser.bring_to_front()
            if browser.running() and not browser.quit():
                try:
                    evidence.save(name, "9-did-not-quit.json", browser.desktop.stacks(browser.pid).splitlines())
                except Exception:
                    traceback.print_exc()
                evidence.check(name, "the app quits afterwards", False, browser.pid)
                browser.stop()
        except Exception as cleanup_error:
            traceback.print_exc()
            evidence.check(name, "the app quits afterwards", False, f"{type(cleanup_error).__name__}: {cleanup_error}")
            try:
                browser.stop()
            except Exception:
                traceback.print_exc()
        if not modifiers_stuck:
            try:
                browser.desktop.assert_no_modifiers(f"after quitting scenario {name}")
            except DesktopError as modifier_error:
                evidence.check(name, "no modifier keys are held afterwards", False, str(modifier_error))


def save_key_trace(browser: Browser, evidence: Evidence, name: str) -> None:
    """Read the instrumented app's event counts and branch names, restricted to this process."""
    pid = browser.pid
    if not isinstance(pid, int) or pid <= 0:
        return
    predicate = f'processIdentifier == {pid} AND subsystem == "com.arcusis.browser" AND category == "key-trace"'
    try:
        done = subprocess.run(["/usr/bin/log", "show", "--style", "compact", "--last", "90m",
                               "--predicate", predicate], capture_output=True, text=True, timeout=60)
        evidence.save(name, "key-trace.json", {"pid": pid, "status": done.returncode,
                                               "events": done.stdout.splitlines(), "error": done.stderr[:300]})
    except (OSError, subprocess.TimeoutExpired) as error:
        evidence.not_tested(name, "key trace", str(error))


def judge_crashes(evidence: Evidence, crashes: CrashWatch) -> None:
    try:
        crashes.judge(evidence)
    except Exception as error:  # Without this look a crash could pass unnoticed.
        traceback.print_exc()
        evidence.check("session", CRASH_CHECK, False, f"{type(error).__name__}: {error}")


def stop_once(*_: object) -> None:
    """GitHub asks a job to stop up to two times and ends it ten seconds later. The first request ends the
    scenarios, and the second must not disturb the report.
    """
    for number in STOP_SIGNALS:
        signal.signal(number, signal.SIG_IGN)
    raise KeyboardInterrupt


def run_all(names: list[str], browser: Browser, evidence: Evidence, crashes: CrashWatch) -> None:
    for name in names:
        try:
            with crashes.scenario(name), contextlib.ExitStack() as resources:
                if name == "permissions":
                    # A login keychain prompt for Chromium Safe Storage can take Command-T on a later launch.
                    folder = resources.enter_context(tempfile.TemporaryDirectory())
                    resources.enter_context(own_keychain(Path(folder) / "permissions.keychain-db", isolated=True))
                run_scenario(name, browser, evidence)
        except KeyboardInterrupt:  # There is no time left to wait for crash reports.
            evidence.check("session", CUT_OFF_CHECK, False, f"The run was stopped during {name}")
            raise
        except (DesktopError, OSError, subprocess.SubprocessError) as error:
            report_stop(name, evidence, error)
    judge_crashes(evidence, crashes)


def load_install_meta(output: Path) -> dict | None:
    candidates = [output / "install-meta.json"]
    if env_meta := os.environ.get("REAL_WINDOW_META"):
        candidates.append(Path(env_meta))
    for path in candidates:
        if path.is_file():
            try:
                data = json.loads(path.read_text(encoding="utf-8"))
                if isinstance(data, dict):
                    return data
            except (OSError, ValueError):
                continue
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build", required=True, help="a name in Tests/RealWindowTests/builds.json")
    parser.add_argument("--app", type=Path, default=Path("/Applications/Shaar.app"))
    parser.add_argument("--output", type=Path, default=ROOT / "build/real-window")
    parser.add_argument("--scenarios", default="", help="comma separated; empty runs all")
    parser.add_argument("--release", default="", help="true excuses nothing that waits for a newer engine")
    parser.add_argument("--runner", default=os.environ.get("RUNNER", ""),
                        help="macOS runner label for runner-scoped known failures")
    options = parser.parse_args()
    if os.environ.get("GITHUB_ACTIONS") != "true":
        parser.error("this drives the real screen and deletes the profile; it runs on GitHub Actions only")
    available = available_scenarios()
    try:
        chosen = selected_scenarios(options.scenarios, available)
    except ValueError as error:
        parser.error(str(error))
    record = json.loads(BUILDS.read_text())[options.build]

    desktop = Desktop(ROOT / "build/real-window-tools")
    evidence = Evidence(options.output)
    evidence.save("session", "session.json", require_screen(desktop))
    browser = Browser(options.app, desktop, Site())
    build = {
        "name": options.build,
        "version": browser.info["CFBundleShortVersionString"],
        "number": browser.info["CFBundleVersion"],
        "toolchain": toolchain.inspect_bundle(options.app),
    }
    if install_meta := load_install_meta(options.output):
        build["install"] = install_meta
    known, intermittent = expected_failures(
        record, toolchain.tested_engine(build), options.release == "true", runner=options.runner or None)
    crashes = CrashWatch(options.app, browser.info, compared_only="release" in record)
    desktop_first = clicks_desktop_first(options.build, chosen[0], int(os.environ.get("GITHUB_RUN_NUMBER", "0")))
    for number in STOP_SIGNALS:
        signal.signal(number, stop_once)
    try:
        if desktop_first:
            browser.click_empty_desktop()
            desktop.screenshot(evidence.path("session", "desktop-clicked.png"))
        run_all(chosen, browser, evidence, crashes)
    finally:
        evidence.save("session", "first-clicks.json",
                      {"desktop clicked first": desktop_first, "clicks": browser.counted_clicks})
        checks = apply_known_failures(evidence.checks, known, intermittent)
        write_report(options.output, build, checks, desktop.lost_clicks, desktop.typing)
        if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
            with open(summary, "a", encoding="utf-8") as output:
                output.write(short_report(f"Real window: {options.build}", {", ".join(chosen): checks}, build=build,
                                          lost_clicks=desktop.lost_clicks))
        if len(desktop.lost_clicks) > MOST_LOST_CLICKS:
            print(f"::warning::{lost_clicks_text(desktop.lost_clicks)}")
    complete = known if chosen == available else {}
    failures = problems(checks, complete)
    print("\n".join(["Problems:", *failures] if failures else ["All checks gave the expected result."]))
    return bool(failures)


if __name__ == "__main__":
    raise SystemExit(main())
