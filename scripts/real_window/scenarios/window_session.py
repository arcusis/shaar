# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Measure the desktop immediately after Command-Q on disposable macOS runners."""

from concurrent.futures import ThreadPoolExecutor, wait
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence

CASE = "window_session"
ROUNDS = 60
LIMIT = 5
WATCH = 10


def output(*args: str) -> str:
    try:
        result = subprocess.run(args, capture_output=True, timeout=25, text=True, errors="replace")
        return result.stdout + result.stderr
    except (OSError, subprocess.TimeoutExpired) as error:
        return str(error)


def sample(directory: Path, pid: str) -> None:
    text = output("sudo", "-n", "sample", pid, "2", "10", "-mayDie", "-file", "/dev/stdout")
    # Keep symbolic stacks, not the machine's binary image inventory.
    (directory / f"sample-{pid}.txt").write_text(text.partition("Binary Images:")[0])


def snapshot(directory: Path, pending: list[str], pid: int) -> None:
    directory.mkdir(parents=True, exist_ok=True)
    print(f"::warning::Desktop delay {directory.name}: {pending}, app PID {pid}", flush=True)
    (directory / "trigger.txt").write_text(f"{time.time()} pid {pid} pending {pending}\n")
    processes = output("ps", "-axo", "pid=,ppid=,state=,%cpu=,comm=")
    (directory / "states.txt").write_text(processes)
    targets = set()
    for line in processes.splitlines():
        columns = line.split(None, 4)
        if len(columns) != 5 or not columns[0].isdigit():
            continue
        number, parent, _, _, path = columns
        if (Path(path).name in {"WindowServer", "loginwindow", "launchservicesd", "lsd",
                               "screencapture", "desktop"} or "/Shaar.app/" in path
                or number == str(pid) or parent == str(pid) or "ArcusisBrowser" in path or "Shaar Helper" in path):
            targets.add(number)
    with ThreadPoolExecutor(max_workers=12) as pool:
        tasks = [pool.submit(sample, directory, number) for number in sorted(targets)]
        log = output("sudo", "-n", "/usr/bin/log", "show", "--last", "2m", "--style", "compact",
                     "--predicate", 'process == "WindowServer"')
        (directory / "window-server.txt").write_text(re.sub(re.escape(str(Path.home())), "~", log))
        for task in tasks:
            task.result()


def timed(action):
    start = time.monotonic()
    try:
        value = action()
        error = None
    except Exception as exc:
        value, error = None, str(exc)
    return value, {"seconds": round(time.monotonic() - start, 4), "error": error}


def watched(browser, evidence, number, phase, actions):
    with ThreadPoolExecutor(max_workers=len(actions)) as pool:
        jobs = {name: pool.submit(timed, action) for name, action in actions.items()}
        _, late = wait(jobs.values(), timeout=WATCH)
        if late:
            snapshot(evidence.path(CASE, f"delay-{number:02}-{phase}"),
                     [name for name, job in jobs.items() if job in late], browser.pid)
        return {name: job.result() for name, job in jobs.items()}


def fullscreen(browser: Browser) -> bool:
    return any(space["inFront"] and space["fullscreen"] for space in browser.desktop.call("spaces"))


def measure(browser: Browser, evidence: Evidence, number: int, picture: Path) -> bool:
    desktop = browser.desktop
    if not wait_until(lambda: len(browser.large_windows()) == 1, 10):
        raise BrowserError("Expected one ordinary window")
    changed = number % 2 == 0
    if changed:
        desktop.key("f", "cmd+ctrl")
        if not wait_until(lambda: fullscreen(browser), 10):
            raise BrowserError("The window did not enter fullscreen")
        time.sleep(1)
    if desktop.session()["frontmostPID"] != browser.pid:
        raise BrowserError("Shaar was not frontmost")
    start = time.monotonic()
    sent = watched(browser, evidence, number, "key", {"key": lambda: desktop.key("q", "cmd")})
    probes = {"pid": browser.running, "modifiers": desktop.modifiers,
              "screencapture": lambda: desktop.screenshot(picture)}
    answers = watched(browser, evidence, number, "desktop", probes)
    readings = {name: detail for name, (_, detail) in {**sent, **answers}.items()}
    pid = answers["pid"][0]
    poll = 0
    while pid and time.monotonic() - start < 30:
        time.sleep(0.1)
        poll += 1
        pid, detail = watched(browser, evidence, number, f"exit-{poll}", {"pid": browser.running})["pid"]
        if detail["error"] or detail["seconds"] > readings["pid"]["seconds"]:
            readings["pid"] = detail
    if pid:
        snapshot(evidence.path(CASE, f"delay-{number:02}-still-running"), ["app exit"], browser.pid)
    row = {"round": number, "fullscreen": changed, "pid": browser.pid, "remaining": pid,
           "elapsed": round(time.monotonic() - start, 4), "probes": readings}
    evidence.save(CASE, f"round-{number:02}.json", row)
    passed = pid == 0 and all(not item["error"] and item["seconds"] <= LIMIT for item in readings.values())
    evidence.check(CASE, f"desktop answers after quit {number}", passed, row)
    if pid is None:
        # A timed-out lookup is inconclusive. Wait for the desktop before the next launch.
        for _ in range(4):
            pid, _ = watched(browser, evidence, number, "recovery", {"pid": browser.running})["pid"]
            if pid is not None:
                break
    return pid == 0


def run(browser: Browser, evidence: Evidence) -> None:
    if os.environ.get("GITHUB_ACTIONS") != "true":
        raise BrowserError("Disposable CI runners only")
    with tempfile.TemporaryDirectory() as folder:
        for number in range(1, ROUNDS + 1):
            if number > 1:
                browser.start_clean()
            if not measure(browser, evidence, number, Path(folder) / f"{number}.png"):
                raise BrowserError("Could not confirm process exit")
