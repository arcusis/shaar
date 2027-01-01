# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.


"""Type into native fields while the selected tab and another tab change their titles and URLs.

Only sidebar titles read from the app and visits found in Chromium history count. Page timers are
not evidence. The desktop helper records wall times around the actual key events for both controls.
"""

from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import re
import sqlite3
from threading import Event
import time
from urllib.parse import parse_qs, urlsplit

from browser import Browser, BrowserError
from desktop import walk
from evidence import Evidence
from scenarios.long_history import CHROMIUM_EPOCH
from scenarios.panel_typing import SEARCH, FIND
from scenarios.session import press
from steps import Case
from tabs import ROW, quit_app


FIELDS = {"l": SEARCH, "t": SEARCH, "f": FIND, "rename": "Space name"}
BACKGROUND = "background"


def address(origin: str, page: str) -> str:
    return f"{origin}/late.html?name={page}&v=sample"


def chunks(text: str, speed: str) -> list[str]:
    if speed != "bursts":
        return [text]
    return [text[i:i + 12] for i in range(0, len(text), 12)]


def lost(expected: str, actual: str) -> int:
    """Letters missing in order. Extra letters also fail the exact comparison."""
    lengths = [0] * (len(actual) + 1)
    for letter in expected:
        previous = lengths.copy()
        for i, other in enumerate(actual, 1):
            lengths[i] = previous[i - 1] + 1 if letter == other else max(lengths[i - 1], previous[i])
    return len(expected) - lengths[-1]


def history(case: Case) -> list[tuple[float, str, str]]:
    rows = []
    query = """SELECT visits.visit_time, urls.url FROM visits JOIN urls ON visits.url = urls.id
               WHERE urls.url LIKE ?"""
    for path in case.browser.data_directories()[0].glob("Chromium/*/History"):
        with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
            for stamp, url in db.execute(query, (case.site.origin + "/late.html?name=%&tick=%",)):
                page = parse_qs(urlsplit(url).query)["name"][0]
                rows.append((stamp / 1_000_000 - CHROMIUM_EPOCH, page, url))
    return rows


def visits(rows: list, page: str, start: float, end: float) -> int:
    return len({url for stamp, name, url in rows if name == page and start <= stamp <= end})


def verdict(correct: bool, titles: int, entries: int, active: bool = True) -> str:
    if not correct:
        return "fail"
    if not active or min(titles, entries) < 2:
        return "not tested"
    return "pass"


def watch_titles(case: Case, done: Event) -> list:
    samples = []
    while not done.is_set():
        tree = case.desktop.parts(case.browser.pid, ROW)
        stamp = time.time()
        for node in walk(tree):
            label = node.get("label", "") or node.get("title", "")
            if match := re.search(r"Typing (\w+) (\d+)", label):
                samples.append((stamp, *match.groups()))
        done.wait(0.035)
    return samples


def keyboard(case: Case, when: str) -> dict:
    case.desktop.assert_no_modifiers(when)
    pid = case.desktop.session()["frontmostPID"]
    state = {"front": pid, "path": case.browser.keyboard_path()}
    case.check(f"browser in front {when}", pid == case.browser.pid, state)
    return state


def open_field(case: Case, key: str) -> None:
    if key == "rename":
        case.browser.click_control("sidebar-space-header-menu")
        press(case.browser, "Rename Space…", "AXMenuItem")
    else:
        case.desktop.key(key, "cmd")
    case.browser.control(FIELDS[key])
    if key in ("f", "rename"):
        case.desktop.key("a", "cmd")


def read_text(case: Case, field: str) -> str:
    return (case.browser.element(field) or {}).get("value", "")


def type_text(case: Case, field: str, text: str, speed: str) -> dict:
    expected = ""
    readings = []
    done = Event()
    with ThreadPoolExecutor(max_workers=1) as pool:
        titles = pool.submit(watch_titles, case, done)
        try:
            for part in chunks(text, speed):
                if expected:
                    time.sleep(0.25)
                events = case.desktop.call("type", part, 60 if speed == "normal" else 10)
                expected += part
                value = read_text(case, field)
                readings.append({"expected": expected, "value": value, "events": events})
        finally:
            done.set()
    start, end = readings[0]["events"]["start"], readings[-1]["events"]["end"]
    time.sleep(0.25)
    final = read_text(case, field)
    return {"start": start, "end": end, "readings": readings, "final": final, "letters": len(text),
            "lost": lost(text, final), "correct": final == text and all(r["value"] == r["expected"] for r in readings),
            "samples": titles.result()}


def one_round(case: Case, speed: str, key: str, number: int, page: str) -> tuple[str, dict]:
    label = f"{speed} {key} {number}"
    before = keyboard(case, "before " + label)
    open_field(case, key)
    focused = keyboard(case, "in " + label)
    target = f"target{key}{number:02}"
    text = address(case.site.origin, target)
    if key == "rename":
        text = "Letters keep their place"
    result = type_text(case, FIELDS[key], text, speed)
    result.update(label=label, key=key, page=page, before=before, focused=focused)
    if not result["correct"]:
        case.check(label + " exact text before leaving the field", False, result["readings"])
        case.look("mismatch-" + label)
    if key in ("t", "l") and result["correct"]:
        started = time.monotonic()
        case.desktop.key("return")
        loaded = case.site.wait(target, "destination", since=started, timeout=8)
        case.check(label + " Return opens the typed page", loaded and loaded["data"]["url"] == text, target)
        if loaded:
            page = target
    else:
        case.desktop.key("escape")
    result["after"] = keyboard(case, "after " + label)
    case.save(label + ".json", result)
    return page, result


def report(case: Case, rows: list, result: dict) -> None:
    start, end = result["start"], result["end"]
    for role, page in (("selected", result["page"]), ("background", BACKGROUND)):
        result[role] = {"titles": visits(result["samples"], page, start, end),
                        "visits": visits(rows, page, start, end)}
    selected = result["selected"]
    active = "agent" not in result or bool(result["agent"])
    outcome = verdict(result["correct"], selected["titles"], selected["visits"], active)
    detail = {k: v for k, v in result.items() if k not in ("samples", "readings")}
    name = result["label"] + " keeps every letter"
    if outcome == "not tested":
        case.not_tested(name, detail)
    else:
        case.check(name, outcome == "pass", detail)
    result["status"] = outcome


def measure(browser: Browser, evidence: Evidence, speed: str, first: int) -> None:
    case = Case(browser, evidence, f"late results {speed} {first}")
    browser.open("/late.html?name=" + BACKGROUND, BACKGROUND, "l")
    page = "start"
    browser.open("/late.html?name=" + page, page)
    results = []
    for number in range(first, first + 10):
        page, command = one_round(case, speed, "l", number, page)
        results.append(command)
        original = page
        page, new_tab = one_round(case, speed, "t", number, page)
        results.append(new_tab)
        page, find = one_round(case, speed, "f", number, page)
        results.append(find)
        if page != original:
            case.desktop.key("w", "cmd")
            page = original
            time.sleep(0.3)
    try:
        _, rename = one_round(case, speed, "rename", first, page)
        results.append(rename)
    except BrowserError as error:
        case.stopped(error)
        case.desktop.key("escape")
    quit_app(case)
    rows = history(case)
    for result in results:
        report(case, rows, result)
    case.save("rounds.json", results)
    for metric in ("titles", "visits"):
        count = sum(item["background"][metric] for item in results)
        if count < 2:
            case.not_tested("background " + metric, count)
        else:
            case.check("background " + metric, True, count)


def run(browser: Browser, evidence: Evidence) -> None:
    measure(browser, evidence, "fast", 1)
