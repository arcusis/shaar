# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the loading of all profiles at the start costs. Runs only when it is named.

Shaar loads every profile that has a Space. Both cases have the same 30 Spaces and 3,000 tabs, once spread over 10
profiles and once in a single one. No profile has an extension, so real ones cost more. The profiles exist on the disk
before the first measured start.
"""

from __future__ import annotations

from collections import Counter
from collections.abc import Callable
import ctypes
import re
import statistics
import subprocess
import time

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence
from scenarios.long_sidebar import name_of, start_saved
from scenarios.many_tabs import with_profiles
from steps import Case, run_cases
from tabs import quit_app


FRONT = f"space-1-{name_of(1)}"
STARTS = 3
LIMIT = 180  # Seconds. 0.3.4 needed more than 60 to show its address field.
MEMORY_AFTER = (10, 30, 60)  # Seconds after the start.
KIND = re.compile(r"--type=([\w-]+)")
FOOTPRINT_VERSION = 0


class Usage(ctypes.Structure):
    """rusage_info_v0 of <sys/resource.h>."""

    _fields_ = [("uuid", ctypes.c_uint8 * 16), *((name, ctypes.c_uint64) for name in (
        "user_time", "system_time", "idle_wakeups", "interrupt_wakeups", "pageins", "wired", "resident",
        "footprint", "started", "ended"))]


def footprint(pid: int) -> int | None:
    """The memory that Activity Monitor shows, in bytes. None when the process has ended."""
    usage = Usage()
    failed = ctypes.CDLL(None).proc_pid_rusage(pid, FOOTPRINT_VERSION, ctypes.byref(usage))
    return None if failed else usage.footprint


def app_processes(listing: str, app: str) -> dict[int, str]:
    """The app and its helpers, from "pid command" lines, with the kind that Chromium gives each."""
    found = {}
    for line in listing.splitlines():
        pid, _, command = line.strip().partition(" ")
        if command.startswith(f"{app}/"):
            kind = KIND.search(command)
            found[int(pid)] = kind[1] if kind else "app"
    return found


def memory(app: str) -> dict:
    """Megabytes of all processes of the app together and by kind."""
    listing = subprocess.run(["ps", "-axww", "-o", "pid=,command="], check=True, capture_output=True, text=True).stdout
    sizes, count = Counter(), Counter()
    for pid, kind in app_processes(listing, app).items():
        if size := footprint(pid):
            sizes[kind] += size
            count[kind] += 1
    megabytes = {kind: round(size / 2**20) for kind, size in sizes.items()}
    return {"total": round(sum(sizes.values()) / 2**20), "megabytes": megabytes, "processes": dict(count)}


def first_time(started: float, condition: Callable[[], object]) -> float:
    if not wait_until(condition, LIMIT, 0.05):
        raise BrowserError("The window did not become usable")
    return round(time.monotonic() - started, 2)


def field_opens(case: Case) -> bool:
    """Presses Command-L until the address field opens: during the launch animation the app can ignore it."""
    if case.desktop.session()["frontmostPID"] != case.browser.pid:
        return False
    case.desktop.key("l", "cmd")
    return bool(wait_until(lambda: case.browser.element("command-search"), 1, 0.05))


def measured_start(case: Case, number: int) -> dict:
    browser, started = case.browser, time.monotonic()
    browser.window_id = None
    subprocess.run(["open", "-a", browser.app], check=True)
    browser.pid = wait_until(browser.running, 30, 0.05)
    if not browser.pid:
        raise BrowserError("The app did not start")
    found = {"window": first_time(started, browser.window)}
    # The page comes first: looking for the address field reads the elements of the app, which can slow it down.
    page = case.site.wait(FRONT, "load", since=started, timeout=60)
    if not page:
        raise BrowserError("The selected page did not load")
    found["page"] = round(page["received"] - started, 2)
    found["address field"] = first_time(started, lambda: field_opens(case))
    browser.close_address_field()
    for seconds in MEMORY_AFTER:
        time.sleep(max(0, started + seconds - time.monotonic()))
        found[f"memory after {seconds} s"] = memory(str(browser.app))
    case.shoot(f"start-{number}")
    return found


def medians(starts: list[dict]) -> dict[str, float]:
    """The middle value of each measurement. Memory counts as one number."""
    return {name: statistics.median(item[name]["total"] if isinstance(item[name], dict) else item[name]
                                    for item in starts) for name in starts[0]}


def measure(profiles: int) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        start_saved(case, lambda session: with_profiles(session, profiles), FRONT)
        time.sleep(MEMORY_AFTER[-1])  # The first start makes the profiles on the disk.
        quit_app(case)
        folder = case.browser.data_directories()[0] / "Chromium"
        made = len(list(folder.glob("Profile *")))
        case.check("the engine has loaded every profile", made >= profiles, made)
        starts = []
        for number in range(1, STARTS + 1):
            starts.append(measured_start(case, number))
            quit_app(case)
        case.save("starts.json", starts)
        case.check("the starts are measured", len(starts) == STARTS, medians(starts))
    return action


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"1 profile": measure(1), "10 profiles": measure(10)})
