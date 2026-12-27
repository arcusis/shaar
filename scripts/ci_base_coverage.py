#!/usr/bin/env python3
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Transfer only source line counts. Apply the candidate's exclusions at comparison time."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess

from ci_support import ROOT, output_file


CACHE = ROOT / "build/ci/coverage-cache/summary.json"
LIMIT = 200_000


def revision(value: str) -> str:
    if not re.fullmatch(r"[0-9a-f]{40}", value):
        raise ValueError("Expected an immutable coverage revision")
    return value


def pack(report: dict, sha: str, toolchain: str) -> dict:
    if report["type"] != "llvm.coverage.json.export":
        raise ValueError("Missing LLVM coverage data")
    rows = []
    for group in report["data"]:
        for file in group["files"]:
            _, marker, name = file["filename"].partition("/Sources/")
            if marker:
                lines = file["summary"]["lines"]
                rows.append([name, lines["covered"], lines["count"]])
    return {"revision": revision(sha), "toolchain": toolchain, "files": rows}


def expand(summary: dict) -> dict:
    """Reconstruct only the LLVM fields read by check-coverage.py."""
    files = []
    seen = set()
    for name, covered, count in summary["files"]:
        if (not isinstance(name, str) or not name or name.startswith("/") or ".." in name.split("/")
                or name in seen or type(count) is not int or type(covered) is not int or not 0 <= covered <= count):
            raise ValueError("Invalid coverage row")
        seen.add(name)
        files.append({"filename": "/Sources/" + name, "summary": {"lines": {"covered": covered, "count": count}}})
    if not files:
        raise ValueError("Empty coverage summary")
    return {"type": "llvm.coverage.json.export", "data": [{"files": files}]}


def read(path: Path) -> dict:
    if path.is_symlink() or path.stat().st_size >= LIMIT:
        raise ValueError("Invalid coverage summary file")
    summary = json.loads(path.read_text())
    revision(summary["revision"])
    if not re.fullmatch(r"[0-9a-f]{64}", summary["toolchain"]):
        raise ValueError("Invalid coverage toolchain")
    expand(summary)
    return summary


def production_base(base: str, queue: bool) -> str:
    # A queue base may include earlier, still speculative entries. Even on a completely
    # cold cache only measure the real production ancestor, concurrently with the unit job.
    if not queue:
        return revision(base)
    return revision(subprocess.check_output(
        ["git", "merge-base", "origin/production", revision(base)], cwd=ROOT, text=True).strip())


def select(path: Path, base: str, queue: bool, toolchain: str) -> tuple[str, bool]:
    target = production_base(base, queue)
    try:
        summary = read(path)
        sha = summary["revision"]
        if summary["toolchain"] != toolchain:
            raise ValueError("Toolchain mismatch")
        if sha != base and (not queue or subprocess.run(
                ["git", "merge-base", "--is-ancestor", sha, target], cwd=ROOT).returncode):
            raise ValueError("Unrelated baseline")
    except (OSError, TypeError, KeyError, ValueError) as error:
        print(f"Coverage cache miss ({error}). Measuring {target}.")
        return target, False
    return sha, True


def emit(**values) -> None:
    with output_file(Path(os.environ["GITHUB_OUTPUT"])).open("a") as output:
        for key, value in values.items():
            print(f"{key}={value}", file=output)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["unit", "coverage-base", "select", "compare", "promote"])
    command = parser.parse_args().command
    if command == "select":
        sha, hit = select(CACHE, os.environ["CI_BASE_SHA"], os.environ["GITHUB_EVENT_NAME"] == "merge_group",
                          os.environ["CI_TOOLCHAIN_ID"])
        emit(revision=sha, hit=str(hit).lower())
        with output_file(Path(os.environ["GITHUB_STEP_SUMMARY"])).open("a") as output:
            output.write("### Coverage baseline\n\n| Source | Revision |\n| --- | --- |\n"
                         f"| {'Cache' if hit else 'Fresh build'} | `{sha}` |\n")
    elif command in ("compare", "promote"):
        candidate = read(CACHE)
        if candidate["revision"] != os.environ["GITHUB_SHA"]:
            raise ValueError("Candidate revision mismatch")
        if command == "compare":
            base = read(ROOT / "build/ci/coverage-base/summary.json")
            if base["revision"] != os.environ["CI_BASE_SHA"] or base["toolchain"] != candidate["toolchain"]:
                raise ValueError("Baseline revision or toolchain mismatch")
            for stage, data in (("unit", candidate), ("coverage-base", base)):
                directory = ROOT / "build/ci" / stage
                directory.mkdir(exist_ok=True)
                output_file(directory / "coverage.json").write_text(json.dumps(expand(data)))
                metadata = {key: data[key] for key in ("revision", "toolchain")}
                output_file(directory / "metadata.json").write_text(json.dumps(metadata))
        emit(toolchain=candidate["toolchain"])
    else:
        sha = os.environ["GITHUB_SHA" if command == "unit" else "CI_BASE_SHA"]
        report = json.loads((ROOT / "build/ci" / command / "coverage.json").read_text())
        data = pack(report, sha, os.environ["CI_TOOLCHAIN_ID"])
        CACHE.parent.mkdir(parents=True, exist_ok=True)
        output_file(CACHE).write_text(json.dumps(data, separators=(",", ":")))
        read(CACHE)


if __name__ == "__main__":
    main()
