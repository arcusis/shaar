#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Run Python test files in each direct child test directory under Tests."""

from __future__ import annotations

import argparse
import fnmatch
import importlib.util
import os
import sys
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


def matches_pattern(test_file: Path, pattern: str | None) -> bool:
    """Match a glob against the module name (test_x) or its path under Tests (Dir/test_x.py)."""
    if pattern is None:
        return True
    relative = test_file.relative_to(TESTS_ROOT).as_posix()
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
        self.report.set("tests", str(len(self.report)))
        self.report.set("failures", str(len(self.failures) + len(self.unexpectedSuccesses)))
        self.report.set("errors", str(len(self.errors)))
        self.report.set("skipped", str(len(self.skipped) + len(self.expectedFailures)))
        path.parent.mkdir(parents=True, exist_ok=True)
        ET.ElementTree(self.report).write(path, encoding="utf-8", xml_declaration=True)


class ImportFailureTest(unittest.TestCase):
    def __init__(self, path: Path, error: Exception):
        super().__init__("runTest")
        self.path = path
        self.error = error

    def id(self):
        return self.path.name

    def runTest(self):
        raise RuntimeError(f"Could not import test module {self.path}: {self.error}") from self.error


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--junit", type=junit_output_path)
    parser.add_argument("--pattern", action="append",
                        help="Only run test modules whose name or Tests path matches this glob, for example "
                             "test_bundle_app or 'HookTests/*'. Repeat to run the union of several globs")
    options = parser.parse_args()
    prepend_ci_tools()
    sys.path.insert(0, str(REPOSITORY_ROOT))
    entries = sorted(TESTS_ROOT.iterdir())
    symlinked_directories = [path for path in entries if path.is_symlink()]
    test_directories = [path for path in entries if path.is_dir() and not path.is_symlink()]
    loader = unittest.TestLoader()
    suite = unittest.TestSuite()
    discovered_files = len(symlinked_directories)
    for path in symlinked_directories:
        suite.addTest(ImportFailureTest(
            path, ValueError(f"Python test directory must not be a symlink: {path}")
        ))

    for test_directory in test_directories:
        test_files = sorted(test_directory.glob("test_*.py"))
        symlinked_files = [path for path in test_files if path.is_symlink()]
        for path in symlinked_files:
            suite.addTest(ImportFailureTest(
                path, ValueError(f"Python test file must not be a symlink: {path}")
            ))
        test_files = [path for path in test_files
                      if not path.is_symlink() and matches_any_pattern(path, options.pattern)]
        discovered_files += len(symlinked_files)
        if not test_files and not symlinked_files:
            continue
        discovered_files += len(test_files)
        for test_file in test_files:
            module_spec = importlib.util.spec_from_file_location(test_file.stem, test_file)
            if module_spec is None or module_spec.loader is None:
                error = ImportError(f"No import loader available for {test_file}")
                print(f"Could not load Python test module: {test_file}: {error}", file=sys.stderr)
                suite.addTest(load_error_test(test_file, error))
                continue
            module = importlib.util.module_from_spec(module_spec)
            sys.modules[module_spec.name] = module
            try:
                module_spec.loader.exec_module(module)
            except Exception as error:
                print(f"Could not load Python test module: {test_file}: {error}", file=sys.stderr)
                suite.addTest(ImportFailureTest(test_file, error))
                sys.modules.pop(module_spec.name, None)
                continue
            suite.addTests(loader.loadTestsFromModule(module))

    test_count = suite.countTestCases()
    if discovered_files == 0 or test_count == 0:
        print(f"No Python tests discovered under {TESTS_ROOT}", file=sys.stderr)
        return 1

    result = unittest.TextTestRunner(verbosity=2, resultclass=ReportResult).run(suite)
    if options.junit:
        result.write_report(options.junit)
    return 0 if result.wasSuccessful() else 1


if __name__ == "__main__":
    raise SystemExit(main())
