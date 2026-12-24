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
# The app and its helpers, the command line tool and the program that collects crashes.
DEFAULT_CRASH_PREFIXES = ("Shaar", "ArcusisBrowser", "Chromium", "shaar", "chrome_crashpad_handler")
# macOS writes these about a program that made a mistake and went on running.
SYSTEM_FAULT_PREFIXES = tuple(f"ExcUserFault_{prefix}" for prefix in DEFAULT_CRASH_PREFIXES)
PROCESS_TYPE = re.compile(r" --type=([a-z-]+)")
HELPER_EXIT_SECONDS = 30


class HelpersStillRunning(RuntimeError):
    """The app has exited, but its helpers have not."""


def wait_for_helpers(app: Path, *, limit: float = HELPER_EXIT_SECONDS) -> None:
    """Wait until no helper of this app bundle has outlived its app; fail after the limit.

    At quit the engine starts a helper that deletes a temporary copy of the app once the app is
    gone. It closes its output and is not told the data folder, so only its path identifies it
    (#3953). A helper of a running app has that app as its parent, so another run is not waited for.
    """
    deadline = time.monotonic() + limit
    while helpers := [process for process in running_processes(app)
                      if process["type"] and process["parentIsLaunchd"]]:
        if time.monotonic() >= deadline:
            names = ", ".join(f"{helper['type']} (age {helper['age']})" for helper in helpers)
            raise HelpersStillRunning(f"Helpers still running {limit:g} s after the app exited: {names}")
        time.sleep(0.1)


def remove_probe_directory(root: Path, *, app: Path) -> None:
    """Remove a data folder once the app's helpers are gone. It stays if one is still running."""
    wait_for_helpers(app)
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


def removal_error(root: Path, *, app: Path) -> str:
    """Remove a data folder. Returns why that failed, or nothing."""
    try:
        remove_probe_directory(root, app=app)
    except (OSError, HelpersStillRunning) as error:
        return str(error)
    return ""


@contextmanager
def probe_directory(*, prefix: str, app: Path) -> Iterator[Path]:
    root = Path(tempfile.mkdtemp(prefix=prefix))
    try:
        yield root
    except BaseException:
        if error := removal_error(root, app=app):
            print(f"Failed to remove probe directory {root}: {error}", file=sys.stderr)
        raise
    else:
        remove_probe_directory(root, app=app)


def running_processes(app: Path) -> list[dict]:
    """The processes still running from this app bundle, without paths or other arguments."""
    listing = subprocess.run(["ps", "-axww", "-o", "ppid=,etime=,command="], capture_output=True,
                             text=True, errors="replace", check=True).stdout
    bundles = (f"{app.absolute()}/", f"{app.resolve()}/")
    processes = []
    for line in listing.splitlines():
        fields = line.split(maxsplit=2)
        if len(fields) < 3 or not fields[2].startswith(bundles):
            continue
        parent, age, command = fields
        process_type = PROCESS_TYPE.search(command)
        processes.append({"type": process_type.group(1) if process_type else None, "age": age,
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
