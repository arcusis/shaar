# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Starts from Finder and from other programs, with whatever those leave open in the app (#3999).

At its start the app closes the sockets it inherited. macOS stops a program that closes a file that belongs to
the system, so after each way to start, the app must show its window, load a page and still run later.

0.3.4 does not have this code. It passes every start, but keeps the sockets, so the two checks that say
"is closed" are known failures there. The control starts a program that keeps them as well.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
import contextlib
from dataclasses import dataclass, field
import fcntl
import os
from pathlib import Path
import shutil
import socket
import subprocess
import time

from browser import Browser
from desktop import center, wait_until
from evidence import Evidence
from scenarios.fullscreen import is_clip
from steps import Case, run_cases, with_new_profile


RUNS_FOR = 20
HIGHER_NUMBER = 64
KEEPS_EVERYTHING = ["/bin/sleep", "60"]
STANDARD, OTHER = "standard input and output", "a socket with a higher number"
# macOS writes them for the user, or for the whole Mac.
CRASH_REPORTS = (Path.home() / "Library/Logs/DiagnosticReports", Path("/Library/Logs/DiagnosticReports"))
PIPE_AND_FILE = '"$0" 2>"$1" | cat >"$2"'  # Its output is a pipe, its errors go into a file.


@dataclass
class Sockets:
    """Two pairs of connected sockets. The program that is started gets one end of each, the test keeps the other."""

    program: list[str]
    ends: dict[str, socket.socket] = field(default_factory=dict)
    process: subprocess.Popen | None = None

    def start(self) -> None:
        self.ends[STANDARD], standard = socket.socketpair()
        self.ends[OTHER], other = socket.socketpair()
        with standard, other:
            higher = fcntl.fcntl(other, fcntl.F_DUPFD, HIGHER_NUMBER)
            try:
                self.process = subprocess.Popen(self.program, stdin=standard, stdout=standard,
                                                stderr=subprocess.DEVNULL, pass_fds=[higher])
            finally:
                os.close(higher)

    def close(self) -> None:
        for end in self.ends.values():
            end.close()

    def check_closed(self, case: Case) -> None:
        for name, end in self.ends.items():
            case.check(f"the other end sees that {name} is closed", wait_until(lambda: is_closed(end), 5))


def is_closed(end: socket.socket) -> bool:
    """Whether nobody has the other end any more. Reads away what was written before."""
    end.setblocking(False)
    try:
        while end.recv(65536):
            pass
    except BlockingIOError:
        return False
    except ConnectionResetError:
        pass
    return True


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
    with contextlib.closing(Sockets([program(case.browser)])) as sockets:
        with keeps_running(case):
            case.browser.launch(sockets.start)
            sockets.check_closed(case)
            check_works(case, "with-sockets")
        quit_app(case)


def control(case: Case) -> None:
    """The same start of a program that closes nothing. Both sockets have to stay open."""
    with contextlib.closing(Sockets(KEEPS_EVERYTHING)) as sockets:
        sockets.start()
        time.sleep(2)
        try:
            for name, end in sockets.ends.items():
                case.check(f"{name} stays open", not is_closed(end))
        finally:
            sockets.process.kill()
            sockets.process.wait(10)


CASES: dict[str, Callable[[Case], None]] = {
    "start with open": with_new_profile(opened),
    "start with open after quitting": with_new_profile(opened_again),
    "start from a shell with a pipe and a file": with_new_profile(from_a_shell),
    "start with sockets": with_new_profile(with_sockets),
    "control: a program that keeps its sockets": control,
}


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, CASES)
