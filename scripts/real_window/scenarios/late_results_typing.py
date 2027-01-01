# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.


"""Type into native fields while the selected tab and another tab change their titles and URLs.

Only window titles read from the app and visits found in Chromium history count. Page timers are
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
from desktop import wait_until, walk
from evidence import Evidence
from scenarios.long_history import CHROMIUM_EPOCH
from scenarios.panel_typing import SEARCH, FIND
from scenarios.session import press
from steps import Case
from tabs import quit_app


FIELDS = {"l": SEARCH, "t": SEARCH, "f": FIND, "rename": "Space name"}
BACKGROUND = "background"


def address(origin: str, page: str, rate: int = 45) -> str:
    return f"{origin}/late.html?name={page}&v={rate}"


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


def history(case: Case) -> list[tuple[float, str, str, str]]:
    rows = []
    query = """SELECT visits.visit_time, urls.url, urls.title FROM visits JOIN urls ON visits.url = urls.id
               WHERE urls.url LIKE ?"""
    for path in case.browser.data_directories()[0].glob("Chromium/*/History"):
        with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
            for stamp, url, title in db.execute(query, (case.site.origin + "/late.html?name=%tick=%",)):
                page = parse_qs(urlsplit(url).query)["name"][0]
                rows.append((stamp / 1_000_000 - CHROMIUM_EPOCH, page, url, title))
    return rows


def visits(rows: list, page: str, start: float, end: float) -> int:
    return len({url for stamp, name, url, *_ in rows if name == page and start <= stamp <= end})


def saved_titles(rows: list, page: str, start: float, end: float) -> int:
    """Count only titles matching the exact sequence in an app-recorded history visit."""
    return len({title for stamp, name, url, title in rows if name == page and start <= stamp <= end
                and title == f"Typing {name} {url.rsplit('tick=', 1)[-1]}"})


def verdict(correct: bool, titles: int, entries: int, active: bool = True) -> str:
    if not correct:
        return "fail"
    if not active or min(titles, entries) < 2:
        return "not tested"
    return "pass"


def watch_titles(case: Case, done: Event) -> list:
    samples = []
    while not done.is_set():
        windows = case.desktop.windows()
        stamp = time.time()
        for node in windows:
            if node["pid"] != case.browser.pid:
                continue
            label = node.get("title", "")
            if match := re.search(r"Typing (\w+) (\d+)", label):
                samples.append((stamp, *match.groups()))
        done.wait(0.015)
    return samples


def keyboard(case: Case, when: str) -> dict:
    case.desktop.assert_no_modifiers(when)
    pid = case.desktop.session()["frontmostPID"]
    state = {"front": pid, "field": case.desktop.call("keyboard-field", case.browser.pid)}
    case.check(f"browser in front {when}", pid == case.browser.pid, state)
    return state


def open_field(case: Case, key: str) -> None:
    if key == "rename":
        case.browser.click_control("sidebar-space-header-menu")
        press(case.browser, "Rename Space…", "AXMenuItem")
    else:
        case.desktop.key(key, "cmd")
    if not wait_until(lambda: field_node(case, FIELDS[key]), 30 if key != "f" else 4):
        raise BrowserError(f"No focused field for {key}")
    if key in ("f", "rename"):
        case.desktop.key("a", "cmd")


def field_node(case: Case, field: str) -> dict:
    node = case.desktop.call("keyboard-field", case.browser.pid)
    if field in (node.get("identifier"), node.get("label"), node.get("title")):
        return node
    if field == SEARCH:
        return {}
    tree = case.desktop.parts(case.browser.pid, field)
    return next((n for n in walk(tree) if n.get("focused") and n.get("role") == "AXTextField"), {})


def read_text(case: Case, field: str) -> str:
    return field_node(case, field).get("value", "")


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
    observed = []
    final = readings[-1]["value"]
    while True:
        elapsed = time.time() - end
        observed.append({"after": elapsed, "value": final})
        if final == text or elapsed >= 30:
            break
        time.sleep(0.2)
        final = read_text(case, field)
    delay = observed[-1]["after"]
    if final == text:
        time.sleep(0.25)
        final = read_text(case, field)
        if final != text:
            observed.append({"after": time.time() - end, "value": final})
            while final != text and time.time() - end < 30:
                time.sleep(0.2)
                final = read_text(case, field)
                observed.append({"after": time.time() - end, "value": final})
            delay = observed[-1]["after"]
    return {"start": start, "end": end, "readings": readings, "final": final, "letters": len(text),
            "lost": lost(text, final), "correct": final == text,
            "delay": delay, "observed": observed, "late": any(r["value"] != r["expected"] for r in readings),
            "samples": titles.result()}


def one_round(case: Case, speed: str, key: str, number: int, page: str, rate: int = 45) -> tuple[str, dict]:
    label = f"{speed} {key} {number}"
    before = keyboard(case, "before " + label)
    open_field(case, key)
    focused = keyboard(case, "in " + label)
    target = f"target{key}{number:02}"
    text = address(case.site.origin, target, rate)
    if key == "rename":
        text = "Letters keep their place"
    result = type_text(case, FIELDS[key], text, speed)
    result.update(rate=rate, label=label, key=key, page=page, before=before, focused=focused)
    if not result["correct"]:
        result["atFailure"] = keyboard(case, "at loss " + label)
        case.check(label + " exact text after 30 seconds", False, result["observed"])
        case.shoot("mismatch-" + label)
    if key in ("t", "l") and result["final"] == text:
        started = time.monotonic()
        case.desktop.key("return")
        loaded = case.site.wait(target, "destination", since=started, timeout=30)
        result["destination"] = loaded and loaded["data"]["url"]
        case.check(label + " Return opens the typed page", result["destination"] == text, result["destination"])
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
        shown = visits(result["samples"], page, start, end)
        saved = saved_titles(rows, page, start, end)
        result[role] = {"titles": max(shown, saved), "shown": shown, "saved": saved,
                        "visits": visits(rows, page, start, end)}
    selected = result["selected"]
    active = "agent" not in result or bool(result["agent"])
    outcome = verdict(result["correct"], selected["titles"], selected["visits"], active)
    detail = {k: v for k, v in result.items() if k not in ("samples", "readings", "observed")}
    name = result["label"] + " keeps every letter"
    if outcome == "not tested":
        case.not_tested(name, detail)
    else:
        case.check(name, outcome == "pass", detail)
    result["status"] = outcome


def measure(browser: Browser, evidence: Evidence, speed: str, first: int) -> None:
    case = Case(browser, evidence, f"late results {speed} {first}")
    rate = 45 if first == 1 else 250
    browser.open(f"/late.html?name={BACKGROUND}&v={rate}", BACKGROUND, "l")
    page = "start"
    browser.open(f"/late.html?name={page}&v={rate}", page)
    results = []
    for number in range(first, first + 10):
        page, command = one_round(case, speed, "l", number, page, rate)
        results.append(command)
        original = page
        page, new_tab = one_round(case, speed, "t", number, page, rate)
        results.append(new_tab)
        if page != original:
            case.desktop.key("w", "cmd")
            page = original
            time.sleep(0.3)
    for number in range(first, first + 10):
        page = f"targettfind{number}"
        try:
            browser.open(f"/late.html?name={page}&v={rate}", page, "l")
            page, find = one_round(case, speed, "f", number, page, rate)
            results.append(find)
        except BrowserError as error:
            case.check(f"Find opens in round {number}", False, str(error))
            case.desktop.key("escape")
    try:
        _, rename = one_round(case, speed, "rename", first, page, rate)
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
