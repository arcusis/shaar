# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Which reports macOS wrote about the app and its helpers during a job, and in which scenario each program ended.

A scenario can pass although a program of the app crashed: a helper starts again by itself, and an app that ends at
Command-Q looks like one that quit. So every scenario gets a check of its own. macOS writes a report some seconds after
the end, therefore the job looks once, after its last scenario. Only the reason and the stacks are kept, because the
evidence is public.
"""

from __future__ import annotations

from collections.abc import Iterator
import contextlib
from pathlib import Path
import subprocess
import sys
import time

from desktop import wait_until
from evidence import Evidence

sys.path.append(str(Path(__file__).resolve().parents[1]))
from ci_crash_reports import crashed_program_uuid, public_text, read_report, report_time, save_public_report
from toolchain import UNKNOWN, binary_uuid


FOLDERS = (Path.home() / "Library/Logs/DiagnosticReports", Path("/Library/Logs/DiagnosticReports"))
CHECK = "no program of the app crashes"
SETTLE_SECONDS = 60  # The first report on a new runner came 25 seconds after the crash.
LAST_LINES = 3000
HELPERS = ("Chromium Helper", "Shaar Helper")  # Up to 0.3.4, and since 0.3.5. An update test runs both.
LOG_LINES = " OR ".join(('process == "ArcusisBrowser"', *(f'process BEGINSWITH "{name}"' for name in HELPERS),
                         '(process == "kernel" AND (eventMessage CONTAINS "memorystatus" OR '
                         'eventMessage CONTAINS[c] "memory pressure"))'))
MEMORY = (("vm_stat",), ("memory_pressure", "-Q"), ("sysctl", "kern.memorystatus_vm_pressure_level", "vm.swapusage"))


def binaries(app: Path) -> list[Path]:
    """The app itself, its command line tool and its helpers."""
    helpers = "Contents/Frameworks/*.framework/Versions/*/Helpers/*.app/Contents/MacOS/*"
    return [path for pattern in ("Contents/MacOS/*", helpers) for path in app.glob(pattern) if path.is_file()]


def programs(app: Path, executable: str) -> set[str]:
    """The names of the programs of this app, and those of the helpers in every version."""
    return {executable, *HELPERS, *(path.name for path in binaries(app))}


def reports_about(names: set[str], folders: tuple[Path, ...] = FOLDERS) -> set[Path]:
    """The name of a report is that of the program, a hyphen and the time. A helper can have its kind in brackets."""
    beginnings = (*(f"{name}-" for name in names), *(f"{name} (" for name in HELPERS))
    return {path for folder in folders for path in folder.glob("*.ips")
            if path.is_file() and path.name.startswith(beginnings)}


def ended_at(report: Path) -> float:
    return report_time((read_report(report) or {}).get("captureTime")) or report.stat().st_mtime


def log_around(moment: float) -> list[str]:
    """What the app, its helpers and the kernel said in the two minutes before the end, without paths and addresses."""
    start, end = (time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(moment + shift)) for shift in (-120, 15))
    command = ["log", "show", "--start", start, "--end", end, "--style", "compact", "--predicate", LOG_LINES]
    said = subprocess.run(command, capture_output=True, text=True).stdout
    return [public_text(line) for line in said.splitlines()[-LAST_LINES:]]


def memory() -> list[str]:
    return [public_text(line) for command in MEMORY
            for line in subprocess.run(command, capture_output=True, text=True).stdout.splitlines()]


def keep(report: Path, target: Path) -> bool:
    """The reason and the stacks, without memory and names. False when the report cannot be read."""
    target.parent.mkdir(parents=True, exist_ok=True)
    return save_public_report(report, target)


class CrashWatch:
    """Knows when each scenario ran, and judges all of them after the last one."""

    def __init__(self, app: Path, info: dict, compared_only: bool = False):
        self.names, self.compared_only = programs(app, info["CFBundleExecutable"]), compared_only
        self.uuids = {binary_uuid(path) for path in binaries(app)}
        self.before = reports_about(self.names)
        self.times: list[tuple[str, float]] = []

    @contextlib.contextmanager
    def scenario(self, name: str) -> Iterator[None]:
        self.times.append((name, time.time()))
        yield

    def scenario_at(self, moment: float) -> str:
        """The scenario that ran then. One that began later cannot have caused it."""
        return next((name for name, began in reversed(self.times) if began <= moment), self.times[0][0])

    def is_other_version(self, report: Path) -> bool:
        """The update scenarios run another version too. In doubt a crash belongs to the build under test."""
        uuid = crashed_program_uuid(report)
        return bool(self.uuids) and UNKNOWN not in self.uuids and uuid is not None and uuid not in self.uuids

    def judge(self, evidence: Evidence) -> None:
        """One check for each scenario. Reports of another version are noted and do not count against this one."""
        if not self.times:
            return
        time.sleep(SETTLE_SECONDS)
        wait_until(lambda: all(map(read_report, reports_about(self.names) - self.before)), SETTLE_SECONDS, 1)
        found: dict[str, list[dict]] = {name: [] for name, _ in self.times}
        for report in sorted(reports_about(self.names) - self.before):
            moment = ended_at(report)
            name = self.scenario_at(moment)
            kept = keep(report, evidence.path(name, f"crash-{report.stem}.json"))
            evidence.save(name, f"log-{report.stem}.json", {"log": log_around(moment), "memory now": memory()})
            found[name].append({"report": report.stem, "at": time.strftime("%H:%M:%S", time.gmtime(moment)),
                                "kept": kept, "other version": self.is_other_version(report)})
        for name, crashes in found.items():
            counted = [item for item in crashes if not item["other version"]]
            if crashes and (self.compared_only or not counted):
                evidence.not_tested(name, CHECK, {"crashes that do not count here": crashes})
            else:
                evidence.check(name, CHECK, not counted, crashes)
