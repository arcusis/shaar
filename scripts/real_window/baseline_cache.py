# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Cache and reuse published baseline results per test-suite version.

The baseline release (e.g. v0.3.6) never changes, so once it passes for a given test-suite
fingerprint and runner label, later release runs can reuse its verified build result and
tested check list instead of repeating all baseline Mac shards.
"""

from __future__ import annotations

from collections.abc import Collection
import hashlib
import json
from pathlib import Path
import re


SCHEMA = 1
UNIT_TEST = re.compile(r"test_\w+\.py$")


class BaselineCacheError(ValueError):
    """A cached baseline snapshot is missing, corrupt, or does not match this suite version."""


def _suite_files(root: Path) -> list[Path]:
    files: list[Path] = []
    scripts_dir = root / "scripts/real_window"
    if scripts_dir.is_dir():
        for path in scripts_dir.rglob("*"):
            if path.is_file() and "__pycache__" not in path.parts and path.suffix != ".pyc":
                files.append(path)
    tests_dir = root / "Tests/RealWindowTests"
    pages_dir = tests_dir / "pages"
    if pages_dir.is_dir():
        for path in pages_dir.rglob("*"):
            if path.is_file():
                files.append(path)
    if tests_dir.is_dir():
        for path in tests_dir.iterdir():
            if path.is_file() and path.suffix == ".json" and not UNIT_TEST.fullmatch(path.name):
                files.append(path)
    return sorted(files, key=lambda item: item.relative_to(root).as_posix())


def suite_version(root: Path, runner: str, baseline_record: dict) -> str:
    """Deterministic SHA-256 fingerprint of the test suite, runner label, and baseline config."""
    digest = hashlib.sha256()
    header = json.dumps({"runner": runner, "baseline": baseline_record}, sort_keys=True)
    digest.update(header.encode("utf-8"))
    digest.update(b"\0")
    for path in _suite_files(root):
        digest.update(path.relative_to(root).as_posix().encode("utf-8"))
        digest.update(b"\0")
        digest.update(path.read_bytes())
        digest.update(b"\0")
    return digest.hexdigest()


def cache_key(baseline_release: str, runner: str, version: str) -> str:
    return f"real-window-baseline-{baseline_release}-{runner}-{version[:16]}"


def build_snapshot(*, version: str, baseline_release: str, runner: str, source_run: int,
                   source_attempt: int, source_commit: str, shards: Collection[str],
                   build_result: dict, checked_names: Collection[str]) -> dict:
    if build_result.get("problems"):
        raise BaselineCacheError("Refusing to cache a baseline result with problems")
    return {
        "schema": SCHEMA,
        "suite_version": version,
        "baseline_release": baseline_release,
        "runner": runner,
        "source_run": source_run,
        "source_attempt": source_attempt,
        "source_commit": source_commit,
        "shards": sorted(set(shards)),
        "build": build_result,
        "checked_names": sorted(set(checked_names)),
    }


def save_snapshot(path: Path, snapshot: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(snapshot, indent=1) + "\n", encoding="utf-8")


def load_snapshot(path: Path, *, expected_version: str, expected_release: str,
                  expected_runner: str, expected_shards: Collection[str]) -> dict:
    if not path.is_file():
        raise BaselineCacheError(f"baseline cache file not found: {path}")
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError) as error:
        raise BaselineCacheError(f"baseline cache cannot be read: {error}") from error
    if not isinstance(data, dict):
        raise BaselineCacheError("baseline cache is not a JSON object")
    if data.get("schema") != SCHEMA:
        raise BaselineCacheError(f"baseline cache schema is {data.get('schema')!r}, expected {SCHEMA}")
    if data.get("suite_version") != expected_version:
        raise BaselineCacheError("baseline cache suite_version does not match current test suite")
    if data.get("baseline_release") != expected_release:
        raise BaselineCacheError(
            f"baseline cache release is {data.get('baseline_release')!r}, expected {expected_release!r}")
    if data.get("runner") != expected_runner:
        raise BaselineCacheError(
            f"baseline cache runner is {data.get('runner')!r}, expected {expected_runner!r}")
    cached_shards = set(data.get("shards") or [])
    missing_shards = sorted(set(expected_shards) - cached_shards)
    if missing_shards:
        raise BaselineCacheError(f"baseline cache is missing shards: {', '.join(missing_shards)}")
    build = data.get("build")
    if not isinstance(build, dict):
        raise BaselineCacheError("baseline cache has no build result")
    if build.get("problems"):
        raise BaselineCacheError("baseline cache build result contains problems")
    if not isinstance(data.get("checked_names"), list):
        raise BaselineCacheError("baseline cache has no checked_names list")
    return data
