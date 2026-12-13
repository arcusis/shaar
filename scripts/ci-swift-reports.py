#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Retain native Swift Testing XML and report serial XCTest events as JUnit."""

import argparse
import math
from pathlib import Path
import re
import xml.etree.ElementTree as ET


CASE_EVENT = re.compile(r"^Test Case '(.+)' (started|passed|failed|skipped)(?: \(([^()]*) seconds\))?\.$")
SUITE_END = re.compile(r"^Test Suite '(?:All tests|Selected tests)' (?:passed|failed) at ")
TOTAL = re.compile(r"^\s*Executed ([0-9]+) tests?\b")
SWIFT_TEST_TOTAL = re.compile(r"Test run with ([0-9]+) tests?\b")
XCTEST_MARKER = re.compile(r"^[ \t]*(?:Test (?:Case|Suite)\b|Executed [0-9]+ tests?\b)", re.MULTILINE)
SWIFT_SUMMARY = re.compile(
    r"^(?:[✔✘] )?Test run with ([0-9]+) tests?(?: in [0-9]+ suites?)? (?:passed|failed)\b", re.MULTILINE)


def case_identity(label: str) -> tuple[str, str]:
    if label.startswith("-[") and label.endswith("]"):
        return tuple(label[2:-1].split(" ", 1))
    parts = label.rsplit(".", 1)
    return tuple(parts) if len(parts) == 2 else ("XCTest", label)


def xctest_cases(text: str, *, allow_empty: bool = False) -> list[ET.Element]:
    active = {}
    cases = []
    totals = []
    awaiting_total = False
    for line in text.splitlines():
        event = CASE_EVENT.match(line)
        if event:
            label, state, seconds = event.groups()
            if state == "started":
                if label in active:
                    raise ValueError(f"Duplicate XCTest start: {label}")
                classname, name = case_identity(label)
                active[label] = (ET.Element("testcase", classname=classname, name=name), [])
            else:
                if label not in active or seconds is None:
                    raise ValueError(f"Unpaired or untimed XCTest end: {label}")
                case, details = active.pop(label)
                try:
                    duration = float(seconds)
                except ValueError as error:
                    raise ValueError(f"Invalid XCTest duration for {label}: {seconds!r}") from error
                if not math.isfinite(duration) or duration < 0:
                    raise ValueError(f"Invalid XCTest duration for {label}: {seconds!r}")
                case.set("time", seconds)
                if state in ("failed", "skipped"):
                    tag = "failure" if state == "failed" else "skipped"
                    ET.SubElement(case, tag, message=f"XCTest {state}").text = "\n".join(details)
                cases.append(case)
        elif SUITE_END.match(line):
            awaiting_total = True
        elif awaiting_total and (total := TOTAL.match(line)):
            totals.append(int(total.group(1)))
            awaiting_total = False
        else:
            for _, details in active.values():
                details.append(line)
    if active or awaiting_total or not totals or sum(totals) != len(cases):
        raise ValueError("XCTest log is incomplete or its outer-suite totals do not match cases")
    if not cases and not allow_empty:
        raise ValueError("XCTest filter selected no test cases")
    return cases


def write_reports(log: Path, directory: Path) -> None:
    text = log.read_text()
    # Split test products can omit XCTest entirely for a Swift Testing filter.
    # Any XCTest evidence still requires its complete, balanced transcript.
    expected_native_count = sum(int(match.group(1)) for match in SWIFT_TEST_TOTAL.finditer(text))
    if not XCTEST_MARKER.search(text) and expected_native_count > 0:
        if sum(int(match.group(1)) for match in SWIFT_SUMMARY.finditer(text)) != expected_native_count:
            raise ValueError("Swift Testing log has an incomplete run summary")
        cases = []
    else:
        cases = xctest_cases(text, allow_empty=True)
    native = sorted(directory.glob("swift*-swift-testing.xml"))
    # XCTest-only filters still start Swift Testing, which reports zero tests and
    # writes no native JUnit XML. A run that executed Swift Testing cases must.
    if expected_native_count > 0 and not native:
        raise ValueError("Swift Testing ran without producing its native JUnit XML")
    native_case_count = 0
    for report in native:
        native_case_count += sum(1 for _ in ET.parse(report).iter("testcase"))
    if not cases and native_case_count == 0:
        raise ValueError("Test filter selected no XCTest or Swift Testing cases")
    if expected_native_count > 0 and native_case_count == 0:
        raise ValueError(
            "Swift Testing ran but its native JUnit XML contains no test cases "
            f"(log reports {expected_native_count} tests but native XML contains "
            f"{native_case_count} cases)"
        )
    native_test_count = native_case_count
    if expected_native_count != native_test_count:
        raise ValueError(
            f"Swift Testing log reports {expected_native_count} tests but native XML contains "
            f"{native_test_count} cases")
    failures = sum(case.find("failure") is not None for case in cases)
    skipped = sum(case.find("skipped") is not None for case in cases)
    suite = ET.Element("testsuite", name="XCTest", tests=str(len(cases)),
                       failures=str(failures), errors="0", skipped=str(skipped))
    suite.extend(cases)
    report = directory / "xctest.xml"
    if report.is_symlink():
        raise ValueError(f"XCTest report path must not be a symlink: {report}")
    if report.exists() and not report.is_file():
        raise ValueError(f"XCTest report path is not a regular file: {report}")
    ET.ElementTree(suite).write(report, encoding="utf-8", xml_declaration=True)
    # Some toolchains also emit XCTest XML here. The validated conversion owns
    # that provider's report, so retain one copy of each test rather than two.
    (directory / "swift.xml").unlink(missing_ok=True)
    print(f"XCTest JUnit: {len(cases)} tests, {failures} failures, {skipped} skipped; "
          f"native Swift Testing reports: {len(native)}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--log", type=Path, required=True)
    parser.add_argument("--directory", type=Path, required=True)
    options = parser.parse_args()
    write_reports(options.log, options.directory)


if __name__ == "__main__":
    main()
