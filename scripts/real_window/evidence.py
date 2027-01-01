# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Checks, screenshots and the verdict of a real-window run."""

from __future__ import annotations

from collections import Counter
from collections.abc import Collection
from dataclasses import asdict, dataclass, field
import json
from pathlib import Path
import re

from toolchain import format_toolchain_lines


PASS, FAIL, NOT_TESTED = "pass", "fail", "not tested"
KNOWN_FAILURE, UNEXPECTED_PASS = "known failure", "unexpected pass"
ROUND = re.compile(r"\bround \d+")
FIRST_CLICK = "first-run setup closes on the first click that reaches the Mac"
FAILED_FULLSCREEN = "the failed fullscreen leaves no floating window"
MOST_LOST_CLICKS = 2
# GitHub shows no summary over 1024 KB. A run in which everything fails must still say so.
MOST_ROWS = 500
MARKS = {PASS: "pass", FAIL: "**FAIL**", NOT_TESTED: "not tested",
         KNOWN_FAILURE: "fails, as known", UNEXPECTED_PASS: "**passes, listed as broken**"}


@dataclass
class Check:
    case: str
    name: str
    status: str
    detail: str = ""

    @property
    def key(self) -> str:
        return f"{self.case} / {self.name}"


@dataclass
class Evidence:
    """Collects what one build did. A check that could not run is never a pass."""

    directory: Path
    checks: list[Check] = field(default_factory=list)
    baseline_version: str | None = None

    def check(self, case: str, name: str, passed: bool, detail: object = "") -> bool:
        self.record(case, name, PASS if passed else FAIL, detail)
        return bool(passed)

    def not_tested(self, case: str, name: str, reason: object) -> None:
        self.record(case, name, NOT_TESTED, reason)

    def record(self, case: str, name: str, status: str, detail: object) -> None:
        text = detail if isinstance(detail, str) else json.dumps(detail, sort_keys=True)
        self.checks.append(Check(case, name, status, text))
        print(f"{status.upper():>10}  {case} / {name}  {text}", flush=True)

    def path(self, case: str, name: str) -> Path:
        return self.directory / case / name

    def save(self, case: str, name: str, value: object) -> None:
        path = self.path(case, name)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(value, indent=1), encoding="utf-8")


def expected_failures(record: dict, engine: int | None, release: bool = False,
                      scenarios: Collection[str] | None = None,
                      runner: str | None = None) -> tuple[dict[str, str], dict[str, str]]:
    """What a build with this engine is known to fail: always, and only sometimes.

    "before_engine" holds the failures that a newer engine repairs. With that engine, or when the app does not
    say which one it has, they are not excused. A release run excuses none of them with any engine.

    "only_with_scenario" holds the failures of scenarios that not every full run has. With `scenarios`, only those
    of the named ones count.

    "only_on_runner" scopes failures to a specific runner label (for example "xcode-27"). When `runner` is
    omitted or does not match, those entries are never excused.
    """
    chosen = [failures for name, failures in record.get("only_with_scenario", {}).items()
              if scenarios is None or name in scenarios]
    waiting = [failures for needed, failures in record.get("before_engine", {}).items()
               if not release and engine is not None and engine < int(needed)]
    sources = []
    for source in (record, *chosen, *waiting):
        sources.append(source)
        if runner and (runner_scoped := source.get("only_on_runner", {}).get(runner)):
            sources.append(runner_scoped)

    def merged(name: str) -> dict[str, str]:
        return {key: issue for source in sources for key, issue in source.get(name, {}).items()}

    return merged("known_failures"), merged("intermittent_failures")


def round_n(key: str) -> str:
    """The name that a record uses for this check in any round."""
    return ROUND.sub("round n", key)


def issue_for(item: Check, record: dict[str, str]) -> str | None:
    return record.get(item.key) or record.get(round_n(item.key))


def apply_known_failures(checks: list[Check], known: dict[str, str],
                         intermittent: dict[str, str] | None = None) -> list[Check]:
    """Marks failures already recorded for this build, and passes that contradict the record.

    The record proves that a check can fail: a listed check that passes means that the test no
    longer sees the bug, so it counts against the run. A bug that does not happen every time goes
    in the intermittent record, where only its failures are marked. "round n" stands for any round:
    every one fails in the first record, and nobody knows which one does in the second.
    """
    always = {FAIL: KNOWN_FAILURE, PASS: UNEXPECTED_PASS}
    sometimes = {FAIL: KNOWN_FAILURE}

    def judged(item: Check) -> Check:
        record, changes = (known, always) if issue_for(item, known) else (intermittent or {}, sometimes)
        issue = issue_for(item, record)
        if not issue or item.status not in changes:
            return item
        return Check(item.case, item.name, changes[item.status], f"{item.detail} ({issue})".strip())

    return [judged(item) for item in checks]


def problems(checks: list[Check], known: dict[str, str]) -> list[str]:
    """Why the run must not count as a success."""
    if not checks:
        return ["No check ran"]
    seen = {key for item in checks for key in (item.key, round_n(item.key))}
    found = [f"{item.key}: {item.status}" for item in checks if item.status in (FAIL, UNEXPECTED_PASS)]
    found += [f"{item.key}: listed as a known failure but not tested"
              for item in checks if issue_for(item, known) and item.status == NOT_TESTED]
    found += [f"{key}: listed as a known failure but never checked" for key in known if key not in seen]
    if all(item.status == NOT_TESTED for item in checks):
        found.append("Every check was not tested")
    return found


def lost_clicks_text(lost: list[dict]) -> str:
    """What macOS did not take of the clicks of the test tool. Many of them make the whole job doubtful."""
    if not lost:
        return ""
    parts = ", ".join(f"{part}: {number}" for part, number in sorted(Counter(item["lost"] for item in lost).items()))
    text = f"macOS did not count {len(lost)} click{'s' * (len(lost) > 1)} of the test tool at first ({parts})."
    return f"**{text} That is too many: this Mac loses input.**" if len(lost) > MOST_LOST_CLICKS else text


def heading(title: str, build: dict | None, lost_clicks: list[dict] | None) -> list[str]:
    lines = [f"## {title}", ""]
    if text := lost_clicks_text(lost_clicks or []):
        lines.extend([text, ""])
    if build is not None:
        lines.extend(["### Build and toolchain", "", "| Field | Value |", "| --- | --- |"])
        for field_name, value in format_toolchain_lines(build):
            lines.append(f"| {field_name} | {str(value).replace('|', '/')} |")
        lines.append("")
    return lines


def table(checks: list[Check]) -> list[str]:
    rows = [f"| {item.case} | {item.name} | {MARKS[item.status]} | {item.detail.replace('|', '/')[:300]} |"
            for item in checks]
    return ["| Case | Check | Result | Observed |", "| --- | --- | --- | --- |", *rows, ""]


def markdown(title: str, checks: list[Check], build: dict | None = None, lost_clicks: list[dict] | None = None) -> str:
    return "\n".join([*heading(title, build, lost_clicks), *table(checks)])


def short_report(title: str, jobs: dict[str, list[Check]], build: dict | None = None,
                 lost_clicks: list[dict] | None = None) -> str:
    """For the page of the run: how many checks of each job ended how, and those that failed or were not tested."""
    statuses = (FAIL, UNEXPECTED_PASS, NOT_TESTED, KNOWN_FAILURE, PASS)
    lines = [*heading(title, build, lost_clicks),
             f"| Job | {' | '.join(statuses)} |", f"| --- |{' ---: |' * len(statuses)}"]
    for job, checks in jobs.items():
        counts = Counter(item.status for item in checks)
        lines.append(f"| {job} | {' | '.join(str(counts[status]) for status in statuses)} |")
    shown = [item for status in statuses[:3] for checks in jobs.values() for item in checks if item.status == status]
    lines += ["", *(table(shown[:MOST_ROWS]) if shown else [])]
    if len(shown) > MOST_ROWS:
        lines += [f"{len(shown) - MOST_ROWS} more failed or were not tested.", ""]
    return "\n".join([*lines, "Every check is in `results.md` in the artifact of its job.", ""])


def write_report(directory: Path, build: dict, checks: list[Check], lost_clicks: list[dict],
                 typing: list[str] | None = None) -> str:
    report = {"build": build, "checks": [asdict(item) for item in checks], "lost_clicks": lost_clicks,
              "typing": typing or []}
    (directory / "results.json").write_text(json.dumps(report, indent=1), encoding="utf-8")
    text = markdown(f"Real window: {build['name']}", checks, build=build, lost_clicks=lost_clicks)
    if typing:
        text += "\n".join(["", "### Letters that came late or never", "", *(f"- {note}" for note in typing), ""])
    (directory / "results.md").write_text(text, encoding="utf-8")
    return text
