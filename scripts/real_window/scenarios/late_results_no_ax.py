# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.


"""Measure Return to the exact loopback page without reading the accessibility tree or field."""

from concurrent.futures import ThreadPoolExecutor
import subprocess
import time

from browser import Browser
from evidence import Evidence
from scenarios.late_results_typing import address, history, saved_titles, visits, watch_titles
from steps import Case
from tabs import quit_app
from threading import Event


def profile(case: Case) -> int:
    path = case.path("main-10s.txt")
    path.parent.mkdir(parents=True, exist_ok=True)
    return subprocess.run(["sample", str(case.browser.pid), "10", "-file", str(path)], timeout=30).returncode


def command(case: Case, key: str, number: int, rate: int, source: str) -> tuple[str, dict]:
    label = f"{key} {number}"
    target = f"speed{key}{number:03}"
    url = address(case.site.origin, target, rate)
    case.desktop.assert_no_modifiers("before " + label)
    case.desktop.key(key, "cmd")
    time.sleep(0.5)
    done = Event()
    with ThreadPoolExecutor(max_workers=1) as pool:
        titles = pool.submit(watch_titles, case, done)
        try:
            events = case.desktop.call("type", url, 10)
        finally:
            done.set()
    time.sleep(2)
    case.shoot("before-return-" + label)
    start = time.monotonic()
    case.desktop.key("return")
    loaded = case.site.wait(target, "destination", since=start, timeout=30)
    received = loaded and loaded["data"]["url"]
    result = {"label": label, "source": source, "events": events, "expected": url, "received": received,
              "seconds": loaded and loaded["received"] - start, "titles": titles.result()}
    case.check(label + " Return reaches the exact address", received == url, result)
    if received != url:
        case.shoot("missing-" + label)
        case.desktop.key("escape")
    elif key == "t":
        time.sleep(0.5)
        case.desktop.key("w", "cmd")
    else:
        source = target
    case.desktop.assert_no_modifiers("after " + label)
    time.sleep(0.5)
    return source, result


def run(browser: Browser, evidence: Evidence) -> None:
    for rate in (250, 100, 45):
        if rate != 250:
            browser.start_clean()
        case = Case(browser, evidence, f"without AX at {rate} ms")
        for name, key in (("background", "l"), ("selected", "t")):
            browser.open(f"/late.html?name={name}&v={rate}", name, key)
        results = []
        source = "selected"
        with ThreadPoolExecutor(max_workers=1) as pool:
            sample = pool.submit(profile, case)
            for number in range(1, 4):
                for key in ("l", "t"):
                    source, result = command(case, key, number, rate, source)
                    results.append(result)
            case.check("the main thread was sampled", sample.result() == 0)
        quit_app(case)
        rows = history(case)
        for item in results:
            start, end = item["events"]["start"], item["events"]["end"]
            item["visits"] = visits(rows, item["source"], start, end)
            item["titleCount"] = max(visits(item["titles"], item["source"], start, end),
                                     saved_titles(rows, item["source"], start, end))
            if min(item["visits"], item["titleCount"]) < 2:
                case.not_tested(item["label"] + " load control", item)
        case.save("return.json", results)
