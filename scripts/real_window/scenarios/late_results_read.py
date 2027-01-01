# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.


"""Compare a whole tree read with a single field while sending real keys on a changing page."""

from concurrent.futures import ThreadPoolExecutor
import subprocess
import time

from browser import Browser
from evidence import Evidence
from scenarios.late_results_typing import open_field
from steps import Case
from tabs import quit_app


def whole_tree(case: Case) -> dict:
    start = time.monotonic()
    try:
        tree = case.desktop.tree(case.browser.pid)
        return {"seconds": time.monotonic() - start, "unanswered": tree.get("unanswered")}
    except subprocess.TimeoutExpired:
        return {"seconds": time.monotonic() - start, "timeout": True}


def compare(case: Case, number: int) -> None:
    pid = case.browser.pid
    case.desktop.key("a", "cmd")
    case.desktop.key("backspace")
    expected = ""
    timings = []
    start = time.monotonic()
    with ThreadPoolExecutor(max_workers=2) as pool:
        tree = pool.submit(whole_tree, case)
        def watch():
            time.sleep(1)
            if not tree.done():
                return sample(case, pid, number)
            return None

        watcher = pool.submit(watch)
        for letter in "abcdefgh":
            expected += letter
            sent = time.monotonic()
            case.desktop.call("type", letter, 10)
            posted = time.monotonic()
            while True:
                asked = time.monotonic()
                field = case.desktop.call("keyboard-field", pid)
                now = time.monotonic()
                timings.append({"sent": sent - start, "posted": posted - start, "asked": asked - start,
                                "answered": now - start, "expected": expected, "seen": field.get("value")})
                if field.get("value") == expected or now - sent > 5:
                    break
            if field.get("value") != expected:
                break
        result = tree.result()
    result.update(keys=timings, sample=watcher.result())
    case.save(f"read-{number}.json", result)
    case.check(f"read {number} returns", not result.get("timeout"), result["seconds"])
    case.check(f"read {number} keeps all eight keys", timings[-1]["seen"] == "abcdefgh", timings[-1])
    case.check(f"read {number} reflects keys in one second",
               all(t["answered"] - t["posted"] < 1 for t in timings), timings)


def sample(case: Case, pid: int, number: int) -> int:
    path = case.path(f"main-{number}.txt")
    path.parent.mkdir(parents=True, exist_ok=True)
    return subprocess.run(["sample", str(pid), "2", "-file", str(path)], timeout=20).returncode


def run(browser: Browser, evidence: Evidence) -> None:
    for rate in (250, 100, 45):
        case = Case(browser, evidence, f"reading at {rate} ms")
        if rate != 250:
            browser.start_clean()
        for name, key in (("background", "l"), ("selected", "t")):
            browser.open(f"/late.html?name={name}&v={rate}", name, key)
        open_field(case, "l")
        for number in range(1, 4):
            compare(case, number)
        case.desktop.key("escape")
        quit_app(case)
