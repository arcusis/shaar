# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Validate the optimized scale benchmark transcript and publish work counts and timings."""

import json
import math
import os
from pathlib import Path
import re

from ci_support import output_file


SIDEBAR_TABS = 10_000
# Maximum lists and rows built by each change. Initial layout, scrolling to the selection
# and switching Spaces can materialize a variable number of rows, so only cap their lists.
WORK_LIMITS = {
    "start": (2, None),
    "title of a visible tab": (1, 1),
    "title of a tab out of view": (1, 0),
    "title in another Space": (0, 0),
    "sleep or wake": (0, 1),
    "sound starts or stops": (0, 1),
    "select": (1, None),
    "open": (1, 1),
    "close": (1, 0),
    "move": (1, 1),
    "search a letter": (0, 0),
    "command bar opens or closes": (0, 0),
    "drag starts": (0, 0),
    "swipe step": (0, 0),
    "swipe back": (0, 0),
    "switch Space": (3, None),
}
SEARCH_CASES = {(tabs, query) for tabs in (300, 2400) for query in ("empty", "late")}
SIDEBAR = re.compile(r"SIDEBAR tabs=(\d+) (.+): lists=(\d+) rows=(\d+) ms=(\S+)")
SEARCH = re.compile(r"COMMAND_SEARCH_BENCHMARK tabs=(\d+) query=(\w+) warmup=(\d+) "
                    r"batches=(\d+) iterations=(\d+) median_batch_ms=(\S+)")


def milliseconds(value: str) -> float:
    number = float(value)
    if not math.isfinite(number) or number < 0:
        raise ValueError(f"Invalid benchmark duration: {value}")
    return number


def parse_benchmarks(text: str) -> dict:
    sidebar = {}
    searches = {}
    for line in text.splitlines():
        if match := SIDEBAR.fullmatch(line):
            tabs, name, lists, rows, ms = match.groups()
            if int(tabs) != SIDEBAR_TABS or name not in WORK_LIMITS or name in sidebar:
                raise ValueError(f"Unexpected or repeated sidebar measurement: {line}")
            sidebar[name] = dict(tabs=int(tabs), change=name, lists=int(lists), rows=int(rows),
                                 ms=milliseconds(ms))
        elif match := SEARCH.fullmatch(line):
            tabs, query, warmup, batches, iterations, ms = match.groups()
            case = (int(tabs), query)
            if case not in SEARCH_CASES or case in searches:
                raise ValueError(f"Unexpected or repeated search measurement: {line}")
            searches[case] = dict(tabs=int(tabs), query=query, warmup=int(warmup), batches=int(batches),
                                  iterations=int(iterations), median_batch_ms=milliseconds(ms))
        elif line.startswith(("SIDEBAR ", "COMMAND_SEARCH_BENCHMARK ")):
            raise ValueError(f"Malformed benchmark measurement: {line}")
    missing = sorted(WORK_LIMITS.keys() - sidebar.keys())
    missing_searches = sorted(SEARCH_CASES - searches.keys())
    if missing or missing_searches:
        raise ValueError(f"Missing benchmark measurements: sidebar {missing}, command search {missing_searches}")
    return {"sidebar": list(sidebar.values()), "command_search": list(searches.values())}


def report_benchmarks(directory: Path) -> None:
    metrics = parse_benchmarks((directory / "benchmarks.log").read_text())
    errors = []
    lines = [f"### Sidebar with {SIDEBAR_TABS:,} tabs", "",
             "| Change | Lists | Rows | Main thread (ms) |", "| --- | ---: | ---: | ---: |"]
    for item in metrics["sidebar"]:
        name = item["change"]
        for field, limit in zip(("lists", "rows"), WORK_LIMITS[name]):
            if limit is not None and item[field] > limit:
                errors.append(f"{name}: {field}={item[field]} exceeds {limit}")
        lines.append(f"| {name} | {item['lists']} | {item['rows']} | {item['ms']:.3f} |")
    lines += ["", "### Command search", "", "| Tabs | Query | Iterations per batch | Median batch (ms) |",
              "| ---: | --- | ---: | ---: |"]
    for item in metrics["command_search"]:
        lines.append(f"| {item['tabs']} | {item['query']} | {item['iterations']} | {item['median_batch_ms']:.3f} |")
    metrics["regressions"] = errors
    output_file(directory / "metrics.json").write_text(json.dumps(metrics, indent=2) + "\n")
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with output_file(Path(summary)).open("a") as output:
            output.write("\n".join(lines + [""] + [f"- {error}" for error in errors]) + "\n\n")
    if errors:
        raise ValueError("Sidebar work exceeded the limits: " + ", ".join(errors))
