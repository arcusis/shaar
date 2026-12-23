# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Starts from Finder and from other programs, with whatever those leave open in the app (#3999).

A program can leave a pipe, a file or sockets open in the app that it starts. After each way to start, the app
must show its window, load a page and still run later.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
import fcntl
import os
from pathlib import Path
import shutil
import socket
import subprocess
import time

from browser import Browser
from desktop import center
from evidence import Evidence
from scenarios.fullscreen import is_clip
from steps import Case, run_cases, with_new_profile


RUNS_FOR = 20
HIGHER_NUMBER = 64
# macOS writes them for the user, or for the whole Mac.
CRASH_REPORTS = (Path.home() / "Library/Logs/DiagnosticReports", Path("/Library/Logs/DiagnosticReports"))
PIPE_AND_FILE = '"$0" 2>"$1" | cat >"$2"'  # Its output is a pipe, its errors go into a file.


@contextlib.contextmanager
def open_sockets() -> Iterator[Callable[[list[str]], subprocess.Popen]]:
    """Starts a program with one end of two pairs of connected sockets. The other ends stay open here."""
    standard_end, standard = socket.socketpair()
    other_end, other = socket.socketpair()
    with standard_end, standard, other_end, other:
        higher = fcntl.fcntl(other, fcntl.F_DUPFD, HIGHER_NUMBER)
        try:
            yield lambda command: subprocess.Popen(command, stdin=standard, stdout=standard,
                                                   stderr=subprocess.DEVNULL, pass_fds=[higher])
        finally:
            os.close(higher)


def program(browser: Browser) -> str:
    return str(browser.app / "Contents/MacOS" / browser.info["CFBundleExecutable"])


def shell_command(started: str, folder: Path) -> list[str]:
    folder.mkdir(parents=True, exist_ok=True)
    return ["/bin/sh", "-c", PIPE_AND_FILE, started, str(folder / "errors.txt"), str(folder / "output.txt")]


def crash_reports(browser: Browser) -> set[Path]:
    """The reports about the app and its helpers, whose names all start with the name of the app."""
    name = browser.info["CFBundleExecutable"]
    return {path for folder in CRASH_REPORTS for path in folder.glob(f"{name}*") if path.is_file()}


@contextlib.contextmanager
def keeps_running(case: Case) -> Iterator[None]:
    """Wrapped around one start and what the test does with the app. Judges a start that failed too."""
    before = crash_reports(case.browser)
    try:
        yield
    finally:
        time.sleep(RUNS_FOR)
        check_running(case)
        check_no_crash(case, before)


def check_running(case: Case) -> None:
    started, running = case.browser.pid, case.browser.running()
    case.check(f"the app still runs {RUNS_FOR} seconds later", running and running == started,
               {"started": started, "running": running})


def check_no_crash(case: Case, before: set[Path]) -> None:
    reports = crash_reports(case.browser) - before
    for report in reports:
        with contextlib.suppress(OSError):  # Only the name is needed, and some belong to the system.
            shutil.copy(report, case.path(report.name))
    case.check("macOS wrote no crash report", not reports, sorted(path.name for path in reports))


def check_works(case: Case, page: str) -> None:
    browser = case.browser
    case.check("the browser window opens", browser.window(), browser.window())
    browser.bring_to_front()
    browser.open(f"/plain.html?name={page}", page)
    image, window = case.shoot(page), browser.window()["frame"]
    case.check("a page loads and is drawn", is_clip(case.desktop.pixels(image, [center(window)])[0]), window)


def quit_app(case: Case) -> None:
    case.browser.bring_to_front()
    case.check("the app quits", case.browser.quit())


def opened(case: Case) -> None:
    """The way of Finder and of `open`, with the new profile that every case starts with."""
    with keeps_running(case):
        check_works(case, "opened")


def opened_again(case: Case) -> None:
    quit_app(case)
    with keeps_running(case):
        case.browser.launch()
        check_works(case, "opened-again")
    quit_app(case)


def from_a_shell(case: Case) -> None:
    quit_app(case)
    command = shell_command(program(case.browser), case.path("shell"))
    with keeps_running(case):
        case.browser.launch(lambda: subprocess.Popen(command, stdin=subprocess.DEVNULL))
        check_works(case, "from-a-shell")
    quit_app(case)


def with_sockets(case: Case) -> None:
    quit_app(case)
    with open_sockets() as start:
        with keeps_running(case):
            case.browser.launch(lambda: start([program(case.browser)]))
            check_works(case, "with-sockets")
        quit_app(case)


CASES: dict[str, Callable[[Case], None]] = {
    "start with open": with_new_profile(opened),
    "start with open after quitting": with_new_profile(opened_again),
    "start from a shell with a pipe and a file": with_new_profile(from_a_shell),
    "start with sockets": with_new_profile(with_sockets),
}


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, CASES)
