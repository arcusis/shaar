# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Shared CLI, crash-report, and report-IO helpers for verification probe scripts."""

from __future__ import annotations

import argparse
from contextlib import contextmanager
import errno
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
from typing import Iterator


DEFAULT_CRASHES_DIR = Path.home() / "Library/Logs/DiagnosticReports"
DEFAULT_CRASH_PREFIXES = ("Shaar", "ArcusisBrowser", "Chromium")
PROCESS_TYPE = re.compile(r" --type=([a-z-]+)")


def _remove_probe_directory(root: Path) -> None:
    # Chromium helpers can briefly write into a directory as it is being removed.
    attempts = 40
    for attempt in range(attempts):
        try:
            shutil.rmtree(root)
            return
        except FileNotFoundError:
            if root.exists():
                raise
            return
        except OSError as error:
            if error.errno not in {errno.ENOTEMPTY, errno.EEXIST, errno.EBUSY} or attempt + 1 == attempts:
                raise
            time.sleep(0.05)


@contextmanager
def probe_directory(*, prefix: str) -> Iterator[Path]:
    root = Path(tempfile.mkdtemp(prefix=prefix))
    try:
        yield root
    except BaseException:
        try:
            _remove_probe_directory(root)
        except OSError as error:
            print(f"Failed to remove probe directory {root}: {error}", file=sys.stderr)
        raise
    else:
        _remove_probe_directory(root)


def running_processes(app: Path) -> list[dict]:
    """The processes still running from this app bundle, without paths or other arguments."""
    listing = subprocess.run(["ps", "-axww", "-o", "ppid=,command="], capture_output=True, text=True,
                             errors="replace", check=False).stdout
    processes = []
    for line in listing.splitlines():
        parent, _, command = line.strip().partition(" ")
        if not command.lstrip().startswith(f"{app.resolve()}/"):
            continue
        process_type = PROCESS_TYPE.search(command)
        processes.append({"type": process_type.group(1) if process_type else None,
                          "hasDataFolderArgument": " --user-data-dir=" in command,
                          "parentIsLaunchd": parent == "1"})
    return processes


def crash_paths(
    crashes_dir: Path = DEFAULT_CRASHES_DIR,
    prefixes: tuple[str, ...] = DEFAULT_CRASH_PREFIXES,
) -> list[Path]:
    return [
        path
        for directory in (crashes_dir, crashes_dir / "Retired")
        if directory.is_dir()
        for path in directory.iterdir()
        if path.suffix in {".ips", ".crash"} and path.name.startswith(prefixes)
    ]


def crash_names(
    crashes_dir: Path = DEFAULT_CRASHES_DIR,
    prefixes: tuple[str, ...] = DEFAULT_CRASH_PREFIXES,
) -> set[str]:
    return {path.name for path in crash_paths(crashes_dir, prefixes)}


def verification_app_path(value: str) -> Path:
    app = Path(value)
    executable = app / "Contents/MacOS/ShaarVerification"
    if not app.is_dir() or not executable.is_file():
        raise argparse.ArgumentTypeError(
            f"verification app is missing or incomplete: {app}"
        )
    return app


def receipt_output_path(value: str) -> Path:
    path = Path(value)
    if path.is_symlink():
        raise argparse.ArgumentTypeError(f"receipt output must not be a symlink: {path}")
    if path.parent.is_symlink():
        raise argparse.ArgumentTypeError(
            f"receipt output parent must not be a symlink: {path.parent}"
        )
    return path


def read_report(path: Path) -> dict:
    if not path.is_file():
        return {}
    try:
        value = json.loads(path.read_text())
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return {}
    return value if isinstance(value, dict) else {}
