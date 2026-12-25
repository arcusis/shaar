#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Compare source-module line coverage against an immutable base built with the same toolchain."""

import argparse
import json
from fractions import Fraction
from pathlib import Path
import sys


SOURCES = Path(__file__).resolve().parents[1] / "Sources"
MODULES = ("BrowserCore", "ArcusisBrowser", "ChromiumBridge", "Shaar", "ShaarVerification")
# This native-window driver is measured by engine simulation CI, not the Swift unit-test run used
# for this comparison. Keep it out of the unit-test coverage denominator so new smoke assertions
# are checked by their owning engine job rather than appearing as unexecuted unit-test code.
EXCLUDED_UNIT_TEST_SOURCES = {("ShaarVerification", "PrivateProductHostProbe.swift")}
# These engine-only flows are exercised by their hosted simulation jobs, not Swift unit tests.
UNIT_COVERAGE_EXCLUDES = {
    ("ShaarVerification", "BasicBrowsingProbe.swift"),
    ("ShaarVerification", "ShaarFirstTabProbe.swift"),
    # The import step into the bookmarks of the engine. Its unit tests use a library in memory.
    ("ShaarVerification", "LibraryImportProbe.swift"),
    # The permission prompt probe needs a bundled engine and a loopback fixture.
    ("ShaarVerification", "WebsitePermissionPromptProbe.swift"),
    # Hidden device-chooser proof needs the staged Chromium engine and a loopback page.
    ("ShaarVerification", "DeviceChooserProbe.swift"),
    # This route requires a staged native Shaar engine and hidden host; Swift unit tests cannot run it.
    ("ShaarVerification", "DevToolsRouteProbe.swift"),
    # Idle discard needs a hidden engine window. Its pass and fail paths run there.
    ("ShaarVerification", "SleepingTabsProbe.swift"),
    # Profile onboarding and sign-in typing verification requires a staged Chromium engine.
    ("ShaarVerification", "ProfileOnboardingProbe.swift"),
    # Global extension storage sharing needs an engine with ABI minor 20 and two hidden profiles.
    ("ShaarVerification", "ExtensionGlobalSharingProbe.swift"),
    # Camera and microphone choice needs an engine with ABI minor 21 and its fake devices.
    ("ShaarVerification", "MediaDeviceChoiceProbe.swift"),
    # Extension updates need a staged engine with ABI minor 21 and a loopback update server.
    ("ShaarVerification", "ExtensionUpdateProbe.swift"),
    # The address-strike save-offer rounds need an engine with ABI minor 22 and a loopback form.
    ("ShaarVerification", "ShaarSavePromptStrikeProbe.swift"),
    # Quitting with a beforeunload page needs an engine with ABI minor 23 and a loopback page.
    ("ShaarVerification", "BeforeUnloadQuitProbe.swift"),
    # Save Page, the Server log tap and global installs need an engine with ABI minor 24.
    ("ShaarVerification", "SavePageProbe.swift"),
    ("ShaarVerification", "ServerLogProbe.swift"),
    ("ShaarVerification", "GlobalExtensionInstallProbe.swift"),
    # Local file tab verification needs a staged engine with ABI minor 26 (shaar_tab_open_file).
    ("ShaarVerification", "LocalFileTabProbe.swift"),
    # Payment sheets need a staged engine, a loopback checkout page and an invisible surface.
    ("ShaarVerification", "PaymentProbe.swift"),
    # Watching for Chromium's download windows needs a staged engine and loopback downloads.
    ("ShaarVerification", "DownloadBubbleProbe.swift"),
    # Popup bounds and Document Picture-in-Picture need an engine with ABI minor 25.
    ("ShaarVerification", "PopupWindowProbe.swift"),
    # A tab without the local network needs a staged engine with ABI minor 31 and two local servers.
    ("ShaarVerification", "LocalNetworkMarkProbe.swift"),
    # The surface guard swizzles AppKit window ordering for a whole hidden engine run.
    ("ShaarVerification", "ProbeSurfaceGuard.swift"),
    # Fullscreen during a native transition needs a staged engine and a window whose AppKit state
    # the probe replaces.
    ("ShaarVerification", "FullscreenTransitionProbe.swift"),
    # The second file of FullscreenTransitionProbe.
    ("ShaarVerification", "FullscreenPrivateWindowCases.swift"),
    ("ShaarVerification", "SimulatedFullscreenWindow.swift"),
    # The screen-sharing picker and unrouted-cancel proof needs a staged engine (ABI minor 22).
    ("ShaarVerification", "PlatformPromptProbe.swift"),
    # The deleted private window and its native-session replacement are covered by the hosted
    # private-window and private-multitab engine shards. Shared BrowserWindow UI stays measured.
    ("ArcusisBrowser", "PrivateBrowserWindow.swift"),
    ("ArcusisBrowser", "PrivatePageSession.swift"),
}
# Engine-driven UI tests cover a few timing-dependent lines nondeterministically (merge group run
# 41492941258 dropped ArcusisBrowser by 3 of 36,330 lines with no source change). Tolerate drops
# up to 0.025 percentage points; anything larger is a real regression.
NOISE = Fraction(1, 4000)


def load_report(path: Path, label: str) -> dict:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, json.JSONDecodeError) as error:
        raise ValueError(f"Cannot read {label} coverage report {path}: {error}") from error


def file_coverage(report: dict) -> dict[tuple[str, str], tuple[int, int]]:
    """Covered and total lines of each measured source file, by module and path in the module."""
    if (not isinstance(report, dict) or report.get("type") != "llvm.coverage.json.export"
            or not isinstance(report.get("data"), list) or not report["data"]):
        raise ValueError("Missing LLVM coverage data")
    files = {}
    seen = set()
    for data in report["data"]:
        if not isinstance(data, dict) or not isinstance(data.get("files"), list):
            raise ValueError("Malformed LLVM coverage file list")
        for file in data["files"]:
            if not isinstance(file, dict) or not isinstance(file.get("filename"), str):
                raise ValueError("Malformed LLVM coverage file entry")
            filename = file["filename"]
            for module in MODULES:
                marker = f"/Sources/{module}/"
                if marker not in filename:
                    continue
                identity = (module, filename.split(marker, 1)[1])
                if identity in EXCLUDED_UNIT_TEST_SOURCES:
                    continue
                if identity in seen:
                    raise ValueError(f"Duplicate source coverage: {identity}")
                seen.add(identity)
                if identity in UNIT_COVERAGE_EXCLUDES:
                    continue
                summary = file.get("summary")
                lines = summary.get("lines") if isinstance(summary, dict) else None
                if not isinstance(lines, dict) or "covered" not in lines or "count" not in lines:
                    raise ValueError("Malformed LLVM coverage line summary")
                covered, count = lines["covered"], lines["count"]
                if type(count) is not int or type(covered) is not int or not 0 <= covered <= count:
                    raise ValueError("Invalid covered/total line counts")
                files[identity] = (covered, count)
    return files


def module_totals(files: dict[tuple[str, str], tuple[int, int]]) -> dict[str, tuple[int, int]]:
    counts = {}
    for (module, _), (covered, count) in files.items():
        prior = counts.get(module, (0, 0))
        counts[module] = (prior[0] + covered, prior[1] + count)
    return counts


def module_coverage(report: dict) -> dict[str, tuple[int, int]]:
    counts = module_totals(file_coverage(report))
    if not all(counts.get(module, (0, 0))[1] for module in ("BrowserCore", "ArcusisBrowser")):
        raise ValueError("Missing core or app source coverage")
    return counts


def comparable_base(report: dict, sources: Path) -> dict[str, tuple[int, int]]:
    """The base without the files that the candidate has deleted. Without this, deleting code that is
    tested better than the average looks like a loss of tests.

    The sources decide what is deleted. A file that is only missing from the candidate's report still
    counts. A module of which no measured line is left also counts in full."""
    kept = {(module, name): lines for (module, name), lines in file_coverage(report).items()
            if lines[1] and (sources / module / name).exists()}
    before, after = module_coverage(report), module_totals(kept)
    for module, (covered, count) in after.items():
        if (covered, count) != before[module]:
            print(f"{module}: deleted files do not count in the base, "
                  f"{before[module][0]}/{before[module][1]} to {covered}/{count} lines")
    return before | after


def regressions(base: dict, candidate: dict) -> list[str]:
    errors = []
    for module, (covered, count) in base.items():
        if count == 0:
            continue
        new_covered, new_count = candidate.get(module, (0, 0))
        if not new_count or Fraction(new_covered, new_count) < Fraction(covered, count) - NOISE:
            errors.append(f"{module}: {covered}/{count} to {new_covered}/{new_count}")
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    options = parser.parse_args()
    try:
        base = comparable_base(load_report(options.base, "base"), SOURCES)
        candidate = module_coverage(load_report(options.candidate, "candidate"))
    except ValueError as error:
        print(f"Coverage report error: {error}", file=sys.stderr)
        return 2
    for module, (covered, count) in candidate.items():
        print(f"{module}: {covered}/{count} lines ({100 * covered / count if count else 0:.3f}%)")
    errors = regressions(base, candidate)
    for error in errors:
        print(f"Coverage regression: {error}")
    return int(bool(errors))


if __name__ == "__main__":
    raise SystemExit(main())
