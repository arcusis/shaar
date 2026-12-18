#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run Python test files in each direct child test directory under Tests."""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import fnmatch
import importlib.util
import os
import subprocess
import sys
import tempfile
import time
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path


REPOSITORY_ROOT = Path(__file__).resolve().parents[1]
TESTS_ROOT = REPOSITORY_ROOT / "Tests"
CI_TOOLS = REPOSITORY_ROOT / "build/ci-tools"


def junit_output_path(value: str) -> Path:
    path = Path(value)
    if path.parent.is_symlink():
        raise argparse.ArgumentTypeError(f"parent must not be a symlink: {path.parent}")
    if path.exists() and path.is_dir():
        raise argparse.ArgumentTypeError("must name a file, not a directory")
    if path.parent.exists() and not path.parent.is_dir():
        raise argparse.ArgumentTypeError(f"parent is not a directory: {path.parent}")
    return path


def job_count(value: str) -> int:
    count = int(value)
    if count < 1:
        raise argparse.ArgumentTypeError("must be at least 1")
    return count


def matches_pattern(test_file: Path, pattern: str | None) -> bool:
    """Match a glob against the module name (test_x) or its path under Tests (Dir/test_x.py)."""
    if pattern is None:
        return True
    relative = f"{test_file.parent.name}/{test_file.name}"
    return fnmatch.fnmatchcase(test_file.stem, pattern) or fnmatch.fnmatchcase(relative, pattern)


def matches_any_pattern(test_file: Path, patterns: list[str] | None) -> bool:
    return not patterns or any(matches_pattern(test_file, pattern) for pattern in patterns)


def prepend_ci_tools() -> None:
    """Pinned CI tools (gitleaks) live in build/ci-tools; tests find them through PATH."""
    if CI_TOOLS.is_dir():
        os.environ["PATH"] = str(CI_TOOLS) + os.pathsep + os.environ.get("PATH", "")


def load_error_test(test_file: Path, error: Exception) -> unittest.FunctionTestCase:
    def fail():
        raise RuntimeError(f"Could not load Python test module {test_file}: {error}") from error

    return unittest.FunctionTestCase(fail, description=f"load {test_file}")


class ReportResult(unittest.TextTestResult):
    """Record per-test JUnit results, including failures in unittest subtests."""

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.report = ET.Element("testsuite", name="Python")
        self.cases = {}
        self.started = {}

    def startTest(self, test):
        super().startTest(test)
        self.started[test] = time.monotonic()
        self.case_for(test)

    def case_for(self, test):
        parent = getattr(test, "test_case", test)
        if parent not in self.cases:
            self.cases[parent] = ET.SubElement(self.report, "testcase", name=parent.id())
        return self.cases[parent]

    def stopTest(self, test):
        self.cases[test].set("time", str(time.monotonic() - self.started[test]))
        super().stopTest(test)

    def addFailure(self, test, err):
        super().addFailure(test, err)
        ET.SubElement(self.case_for(test), "failure").text = self._exc_info_to_string(err, test)

    def addError(self, test, err):
        super().addError(test, err)
        ET.SubElement(self.case_for(test), "error").text = self._exc_info_to_string(err, test)

    def addSkip(self, test, reason):
        super().addSkip(test, reason)
        ET.SubElement(self.case_for(test), "skipped", message=reason)

    def addSubTest(self, test, subtest, err):
        super().addSubTest(test, subtest, err)
        if err is not None:
            ET.SubElement(self.cases[test], "failure", message=str(subtest)).text = self._exc_info_to_string(err, test)

    def addExpectedFailure(self, test, err):
        super().addExpectedFailure(test, err)
        ET.SubElement(self.cases[test], "skipped", message="Expected failure")

    def addUnexpectedSuccess(self, test):
        super().addUnexpectedSuccess(test)
        ET.SubElement(self.cases[test], "failure", message="Unexpected success")

    def write_report(self, path):
        self.report.set("tests", str(len(self.report)))
        self.report.set("failures", str(len(self.failures) + len(self.unexpectedSuccesses)))
        self.report.set("errors", str(len(self.errors)))
        self.report.set("skipped", str(len(self.skipped) + len(self.expectedFailures)))
        write_junit(self.report, path)


REPORT_COUNTS = ("tests", "failures", "errors", "skipped")


def write_junit(report: ET.Element, path) -> None:
    path = Path(path)
    if path.parent.is_symlink():
        raise ValueError(f"JUnit report parent directory must not be a symlink: {path.parent}")
    if path.is_symlink():
        raise ValueError(f"JUnit report path must not be a symlink: {path}")
    absolute = Path(os.path.abspath(path))
    system_aliases = {Path("/var"): Path("/private/var"),
                      Path("/tmp"): Path("/private/tmp")}
    for parent in absolute.parents:
        if parent.is_symlink() and system_aliases.get(parent) != parent.resolve():
            raise ValueError(f"JUnit report parent must not be a symlink: {parent}")
    if path.exists() and not path.is_file():
        raise ValueError(f"JUnit report path is not a regular file: {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    ET.ElementTree(report).write(path, encoding="utf-8", xml_declaration=True)


def merge_reports(reports: list[ET.Element]) -> ET.Element:
    merged = ET.Element("testsuite", name="Python")
    totals = dict.fromkeys(REPORT_COUNTS, 0)
    for report in reports:
        for key in REPORT_COUNTS:
            totals[key] += int(report.get(key, "0"))
        merged.extend(report.findall("testcase"))
    for key, value in totals.items():
        merged.set(key, str(value))
    return merged


class ImportFailureTest(unittest.TestCase):
    def __init__(self, path: Path, error: Exception):
        super().__init__("runTest")
        self.path = path
        self.error = error

    def id(self):
        return self.path.name

    def runTest(self):
        raise RuntimeError(f"Could not import test module {self.path}: {self.error}") from self.error


def directory_test_files(test_directory: Path, patterns: list[str] | None) -> tuple[list[Path], list[Path]]:
    """Return (symlinked, selected) test files of one directory; symlinks are never imported."""
    test_files = sorted(test_directory.glob("test_*.py"))
    symlinked = [path for path in test_files if path.is_symlink()]
    selected = [path for path in test_files if not path.is_symlink() and matches_any_pattern(path, patterns)]
    return symlinked, selected


def add_module(suite: unittest.TestSuite, loader: unittest.TestLoader, test_file: Path) -> None:
    module_spec = importlib.util.spec_from_file_location(test_file.stem, test_file)
    if module_spec is None or module_spec.loader is None:
        error = ImportError(f"No import loader available for {test_file}")
        print(f"Could not load Python test module: {test_file}: {error}", file=sys.stderr)
        suite.addTest(load_error_test(test_file, error))
        return
    module = importlib.util.module_from_spec(module_spec)
    sys.modules[module_spec.name] = module
    try:
        module_spec.loader.exec_module(module)
    except Exception as error:
        print(f"Could not load Python test module: {test_file}: {error}", file=sys.stderr)
        suite.addTest(ImportFailureTest(test_file, error))
        sys.modules.pop(module_spec.name, None)
        return
    suite.addTests(loader.loadTestsFromModule(module))


def build_suite(symlinked_directories: list[Path], test_directories: list[Path],
                patterns: list[str] | None) -> tuple[unittest.TestSuite, int]:
    loader = unittest.TestLoader()
    suite = unittest.TestSuite()
    discovered_files = len(symlinked_directories)
    for path in symlinked_directories:
        suite.addTest(ImportFailureTest(
            path, ValueError(f"Python test directory must not be a symlink: {path}")
        ))
    for test_directory in test_directories:
        symlinked_files, test_files = directory_test_files(test_directory, patterns)
        for path in symlinked_files:
            suite.addTest(ImportFailureTest(
                path, ValueError(f"Python test file must not be a symlink: {path}")
            ))
        discovered_files += len(symlinked_files) + len(test_files)
        for test_file in test_files:
            add_module(suite, loader, test_file)
    return suite, discovered_files


def run_suite(suite: unittest.TestSuite, discovered_files: int, junit: Path | None) -> int:
    if discovered_files == 0 or suite.countTestCases() == 0:
        print(f"No Python tests discovered under {TESTS_ROOT}", file=sys.stderr)
        return 1
    result = unittest.TextTestRunner(verbosity=2, resultclass=ReportResult).run(suite)
    if junit:
        result.write_report(junit)
    return 0 if result.wasSuccessful() else 1


def directory_report(directory: Path, report: Path, status: int) -> ET.Element:
    """Read one worker's JUnit report; a worker that crashed before writing it becomes an error."""
    if report.is_file():
        return ET.parse(report).getroot()
    missing = ET.Element("testsuite", name=directory.name, tests="1", errors="1")
    case = ET.SubElement(missing, "testcase", name=directory.name)
    ET.SubElement(case, "error").text = f"{directory.name} test worker exited {status} without a report"
    return missing


def run_in_parallel(test_directories: list[Path], options: argparse.Namespace) -> int:
    """Run each test directory in its own interpreter, print each log whole, and merge the reports."""
    pattern_arguments = [argument for pattern in options.pattern or () for argument in ("--pattern", pattern)]
    with tempfile.TemporaryDirectory(prefix="shaar-python-tests-") as temporary:
        def run_directory(directory: Path) -> tuple[Path, int, ET.Element]:
            report = Path(temporary) / f"{directory.name}.xml"
            command = [sys.executable, str(Path(__file__).resolve()), "--directory", str(directory),
                       "--junit", str(report), *pattern_arguments]
            completed = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                       text=True, errors="replace")
            print(f"== {directory.name} (exit {completed.returncode})\n{completed.stdout}", end="", flush=True)
            return directory, completed.returncode, directory_report(directory, report, completed.returncode)

        with ThreadPoolExecutor(max_workers=options.jobs) as pool:
            results = list(pool.map(run_directory, test_directories))
    merged = merge_reports([report for _, _, report in results])
    failed = [directory.name for directory, status, _ in results if status]
    print(f"Ran {merged.get('tests')} tests in {len(results)} directories with {options.jobs} jobs: "
          f"{merged.get('failures')} failures, {merged.get('errors')} errors, {merged.get('skipped')} skipped",
          file=sys.stderr)
    if failed:
        print("Failed directories: " + ", ".join(failed), file=sys.stderr)
    if options.junit:
        write_junit(merged, options.junit)
    return 1 if failed else 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--junit", type=junit_output_path)
    parser.add_argument("--pattern", action="append",
                        help="Only run test modules whose name or Tests path matches this glob, for example "
                             "test_bundle_app or 'HookTests/*'. Repeat to run the union of several globs")
    parser.add_argument("--jobs", type=job_count, default=1,
                        help="Run up to this many test directories at once, each in its own interpreter")
    parser.add_argument("--directory", type=Path, help=argparse.SUPPRESS)
    options = parser.parse_args()
    prepend_ci_tools()
    sys.path.insert(0, str(REPOSITORY_ROOT))
    if options.directory:
        if options.directory.is_symlink() or not options.directory.is_dir():
            parser.error(f"--directory must be a real test directory: {options.directory}")
        return run_suite(*build_suite([], [options.directory], options.pattern), options.junit)
    entries = sorted(TESTS_ROOT.iterdir())
    symlinked_directories = [path for path in entries if path.is_symlink()]
    test_directories = [path for path in entries if path.is_dir() and not path.is_symlink()]
    busy = [path for path in test_directories if any(directory_test_files(path, options.pattern))]
    if options.jobs > 1 and len(busy) > 1 and not symlinked_directories:
        return run_in_parallel(busy, options)
    return run_suite(*build_suite(symlinked_directories, test_directories, options.pattern), options.junit)


if __name__ == "__main__":
    raise SystemExit(main())
