# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Command evidence shared by CI stages and local fast checks."""

import contextlib
import hashlib
import json
import os
import queue
import re
import signal
import subprocess
import threading
import time
import xml.etree.ElementTree as ET
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
# Exit status of a command stopped for printing nothing for its stall limit, as timeout(1) uses.
STALLED_STATUS = 124
STALL_DRAIN_SECONDS = 10
# Local Python test runs (fast gates and hooks) run test directories in parallel; the CI job stays serial.
LOCAL_PYTHON_TEST_JOBS = ("--jobs", "4")
# This test runs in its own process. All windows of a process share one text field editor, so another
# focus test takes the keyboard from its window, and a window that is never key cannot take it back.
ISOLATED_FOCUS_TEST = "BrowserWindowSidebarTests.openingPaneCommandMakesSearchFieldFirstResponderOffscreen"
# These assert a time or compare two, so they run with nothing else beside them.
SERIAL_TIMING_TESTS = (
    "selectedFavoriteValidationScalesWithFavoritePages",
    "favoritePageValidationScalesWithFavoritePagesAndSpaces",
    "dropSlotLookupAvoidsPerTargetSiblingMaterialization",
    "workspaceFavoritePageValidationScalesWithSpaces",
    "workspaceSpaceDefinitionValidationScalesWithSpaces",
    "htmlBookmarkScannerHandlesLargeAdversarialUnclosedInput",
    "projectsPinnedSplitsAndRoundTripsCompactJSON",
    "findsLastOpenTabAmongLibraryResults",
    "scrubsTwoDevelopmentPagesPerSpace",
)
SERIAL_TIMING_FILTER = "|".join(SERIAL_TIMING_TESTS)
SERIAL_RUN = "--no-parallel"
# These read the text of a picture (`VisualTextRecognition`). The hosted Macs with macOS 27 cannot do
# that, so in CI they run on macOS 26, in a job of their own. See Notebook/CI_Xcode.md.
TEXT_READING_TESTS = (
    "aPictureIsReadOnTheProcessorOnly",
    "bookmarkEditorShowsWarningAfterProfileSwitch",
    "developmentLabelShowsDetectedFrameworkAndPort",
    "emptyProfileShowsDownloadsEmptyState",
    "libraryPanelOffersExportForBookmarksOnly",
    "libraryPanelShowsStaleProfileStateAfterSpaceSwitch",
    "longTitleDoesNotWidenTheRow",
    "oomFailureShowsRecoveryMessageAndReloadAction",
    "restingRowShowsTheFullDevToolsTitle",
    "selectedResultRowShowsItsTitleSubtitleAndActionHint",
    "siteControlCenterRendersOffscreenInLightAndDark",
    "testDeveloperModeRefusalRendersInLightAndDark",
    "testExtensionDetailsShowsInlinePrivateWindowsDisabledStatusWithoutToggle",
    "testSidebarFooterShowsPlayerForHiddenPlayingTab",
)
TEXT_READING_FILTER = "|".join(TEXT_READING_TESTS)
# Swift Testing starts every test at once by default. Most app tests need the main actor, so they
# queued for up to a minute with their time limit running (#4115). With this set, a test waits for
# one of these places first, and its limit starts when it gets one.
PARALLEL_SWIFT_TESTS = {"SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH": "8"}

SWIFT_START = re.compile(r"^(?:\S+ )?Test run started\.$", re.MULTILINE)
SWIFT_SUMMARY = re.compile(
    r"^(?:\S+ )?Test run with ([0-9]+) tests?(?: in [0-9]+ suites?)? (?:passed|failed)\b", re.MULTILINE)


SWIFT_SOURCE_ROOTS = ("Sources", "Tests/TestSupport")


def github_api(path: str, timeout: int = 60) -> dict | list:
    """What GitHub answers to this path, asked with its own command-line tool."""
    try:
        response = subprocess.check_output(
            ["gh", "api", path], text=True, timeout=timeout)
    except subprocess.TimeoutExpired as error:
        raise ValueError(f"GitHub API request timed out after {timeout}s: {path}") from error
    try:
        return json.loads(response)
    except json.JSONDecodeError as error:
        raise ValueError(f"GitHub API returned invalid JSON for {path}: {error}") from error


def require_complete_swift_runs(output: str) -> None:
    """Every test bundle says when its run starts and when it ends. A test can end the process with
    code 0, for example when it stops the main run loop, and `swift test` then reports success."""
    started, ended = len(SWIFT_START.findall(output)), len(SWIFT_SUMMARY.findall(output))
    if started != ended:
        raise ValueError(f"Swift Testing started {started} test runs, but {ended} came to their end")


def swift_source_files(root: Path, scope: str = "full", *, tracked: bool = True,
                       include_build_inputs: bool = False) -> set[str]:
    if scope not in {"full", "shipping"}:
        raise ValueError("Unknown Swift analysis scope")
    roots = (*SWIFT_SOURCE_ROOTS, *(("Package.swift", "Plugins") if include_build_inputs else ()))
    if tracked:
        files = [os.fsdecode(name) for name in subprocess.check_output(
            ["git", "ls-files", "-z", "--", *roots], cwd=root).split(b"\0") if name]
    else:
        files = []
        for name in roots:
            entry = root / name
            candidates = [entry] if entry.is_file() else entry.rglob("*.swift")
            files.extend(path.relative_to(root).as_posix() for path in candidates if path.is_file())
    return {name for name in files if name.endswith(".swift")
            and (scope == "full" or not name.startswith("Sources/ShaarVerification/"))}


def swift_package_pins(root: Path) -> list[dict]:
    """Dependency pins from the committed SwiftPM lockfile. A lockfile without pins is an error."""
    try:
        lockfile = json.loads((root / "Package.resolved").read_text())
    except json.JSONDecodeError as error:
        raise ValueError(f"Package.resolved is not valid JSON: {error}") from error
    pins = lockfile.get("pins") if isinstance(lockfile, dict) else None
    if not isinstance(pins, list) or not pins:
        raise ValueError("Package.resolved has no dependency pins")
    return pins


def file_sha256(path: Path) -> str:
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest()


def junit_totals(report: Path) -> dict[str, int]:
    root = ET.parse(report).getroot()
    suites = [root] if root.tag == "testsuite" else root.findall(".//testsuite")
    leaves = [suite for suite in suites if not suite.findall("testsuite")]
    if not leaves:
        raise ValueError("JUnit report contains no test suites")
    totals = {}
    for key in ("tests", "failures", "errors", "skipped"):
        values = []
        for suite in leaves:
            raw = suite.get(key, "0")
            try:
                value = int(raw)
            except (TypeError, ValueError) as error:
                raise ValueError(f"invalid {key} count {raw!r}") from error
            if value < 0:
                raise ValueError(f"negative {key} count {value}")
            values.append(value)
        totals[key] = sum(values)
    return totals


def output_file(path: Path) -> Path:
    if path.is_symlink():
        raise ValueError(f"CI evidence output must not be a symlink: {path}")
    return path


def queue_lines(stream, lines: queue.Queue) -> None:
    for line in stream:
        lines.put(line)
    lines.put(None)


def copy_lines(lines: queue.Queue, output, stall_seconds: float | None) -> bool:
    """Echo and record command output until it ends. False if none arrived for stall_seconds."""
    while True:
        try:
            line = lines.get(timeout=stall_seconds)
        except queue.Empty:
            return False
        if line is None:
            return True
        print(line, end="", flush=True)
        output.write(line)


def follow(process: subprocess.Popen, output, name: str, stall_seconds: float | None, on_stall) -> int:
    """Echo and record a started command until it exits. With stall_seconds the command leads its
    own process group: a stalled run is handed to on_stall, then stopped with every process it
    started, and an interrupted parent stops them before it exits."""
    with process:
        try:
            lines = queue.Queue()
            threading.Thread(target=queue_lines, args=(process.stdout, lines), daemon=True).start()
            if copy_lines(lines, output, stall_seconds):
                return process.wait()
            report(output, "error", f"No output for {stall_seconds:g} seconds; stopping {name}.")
            if on_stall is not None:
                try:
                    on_stall(process)
                except Exception as error:
                    report(output, "warning", f"Stall diagnostics for {name} failed: {error!r}")
            stop_command(process)
            # A process that lost its parent could hold the pipe open; stop waiting.
            copy_lines(lines, output, STALL_DRAIN_SECONDS)
            return STALLED_STATUS
        except BaseException:
            if stall_seconds is not None:
                stop_command(process)
            raise


def report(output, level: str, message: str) -> None:
    print(f"::{level}::{message}", flush=True)
    output.write(message + "\n")


def started_processes(root: int) -> list[int]:
    """Every process that this one started, directly or through another. `swift test` puts each test
    process into a group of its own, so the process group of the command does not have them all."""
    listing = subprocess.run(["ps", "-axo", "pid=,ppid="], capture_output=True, text=True)
    children: dict[int, list[int]] = {}
    for line in listing.stdout.splitlines():
        pid, parent = map(int, line.split())
        children.setdefault(parent, []).append(pid)
    found = list(children.get(root, ()))
    for pid in found:
        found.extend(children.get(pid, ()))
    return found


def stop_command(process: subprocess.Popen) -> None:
    others = started_processes(process.pid)
    with contextlib.suppress(ProcessLookupError):
        os.killpg(process.pid, signal.SIGKILL)
    for pid in others:
        with contextlib.suppress(ProcessLookupError):
            os.kill(pid, signal.SIGKILL)
    process.wait()


class Commands:
    def __init__(self, stage: str):
        if not stage or Path(stage).name != stage or stage in {".", ".."}:
            raise ValueError("CI stage must be a single directory name")
        self.directory = ROOT / "build/ci" / stage
        for path in (ROOT / "build", ROOT / "build/ci", self.directory):
            if path.is_symlink():
                raise ValueError(f"CI output path must not be a symlink: {path}")
        self.directory.mkdir(parents=True, exist_ok=True)
        self.results = []
        metadata = dict(revision=os.environ.get("GITHUB_SHA", "local"),
                        toolchain=os.environ.get("CI_TOOLCHAIN_ID", "local"))
        output_file(self.directory / "metadata.json").write_text(json.dumps(metadata, indent=2) + "\n")

    def run(self, name: str, arguments: list[str], *, cwd: Path = ROOT, env=None,
            stall_seconds: float | None = None, on_stall=None) -> int:
        """With stall_seconds, a command that prints nothing for that long is handed to on_stall
        for diagnostics, then stopped with every process it started."""
        print(f"::group::{name}", flush=True)
        started, started_at = time.monotonic(), time.time()
        log = output_file(self.directory / f"{name}.log")
        with log.open("w") as output:
            try:
                process = subprocess.Popen(
                    arguments, cwd=cwd, env=env, stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
                    start_new_session=stall_seconds is not None,
                )
            except OSError as error:
                output.write(f"{error}\n")
                print(error, flush=True)
                status = 127
            else:
                status = follow(process, output, name, stall_seconds, on_stall)
        self.results.append(dict(name=name, command=arguments, status=status,
                                 startedAt=round(started_at, 3),
                                 seconds=round(time.monotonic() - started, 3)))
        self.write_reports()
        print("::endgroup::", flush=True)
        return status

    def write_reports(self) -> None:
        commands_json = output_file(self.directory / "commands.json")
        commands_xml = output_file(self.directory / "commands.xml")
        commands_json.write_text(json.dumps(self.results, indent=2) + "\n")
        suite = ET.Element("testsuite", name=self.directory.name, tests=str(len(self.results)),
                           failures=str(sum(item["status"] != 0 for item in self.results)))
        for item in self.results:
            case = ET.SubElement(suite, "testcase", name=item["name"], time=str(item["seconds"]))
            if item["status"]:
                ET.SubElement(case, "failure", message=f"Exit {item['status']}; see {item['name']}.log")
        ET.ElementTree(suite).write(commands_xml, encoding="utf-8", xml_declaration=True)

    def finish(self) -> int:
        invalid_reports = []
        report_totals = {}
        for report in sorted(self.directory.glob("*.xml")):
            if report.name == "commands.xml":
                continue
            try:
                report_totals[report.name] = junit_totals(report)
            except (ET.ParseError, OSError, ValueError) as error:
                name = f"invalid-report-{report.name}"
                action = "parse" if isinstance(error, (ET.ParseError, OSError)) else "validate"
                message = f"Could not {action} {report.name}: {error}"
                output_file(self.directory / f"{name}.log").write_text(message + "\n")
                self.results.append(dict(name=name, command=["validate XML report", str(report)],
                                         status=1, seconds=0.0))
                invalid_reports.append(message)
        self.write_reports()
        summary = os.environ.get("GITHUB_STEP_SUMMARY")
        if summary:
            with output_file(Path(summary)).open("a") as output:
                output.write(f"### {self.directory.name}\n\nCommit: `{os.environ.get('GITHUB_SHA', 'local')}`\n\n")
                output.write("| Check | Exit | Seconds |\n| --- | ---: | ---: |\n")
                for item in self.results:
                    output.write(f"| {item['name']} | {item['status']} | {item['seconds']} |\n")
                for message in invalid_reports:
                    output.write(f"\n{message}\n")
                for report in sorted(self.directory.glob("*.xml")):
                    totals = report_totals.get(report.name)
                    if totals is None:
                        continue
                    output.write(f"\n`{report.name}`: {totals['tests']} tests, {totals['failures']} failures, "
                                 f"{totals['errors']} errors, {totals['skipped']} skipped.\n")
        return int(not self.results or any(item["status"] != 0 for item in self.results))
