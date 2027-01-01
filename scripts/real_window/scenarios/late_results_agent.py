# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.


"""Run the command line tool in other tabs before and throughout native command field typing."""

from concurrent.futures import ThreadPoolExecutor
from threading import Event
import time

from agent_tool import AgentTool, SETTING
from browser import Browser, BrowserError
from evidence import Evidence
from scenarios.agent_focus_isolation import snapshot_ref
from scenarios.late_results_typing import BACKGROUND, history, one_round, report
from steps import Case
from tabs import quit_app


def cycle(tool: AgentTool, origin: str, events: list) -> None:
    def ask(name: str, *args: str) -> dict:
        start = time.time()
        result = tool.ask(*args)
        events.append((name, start, time.time()))
        return result

    opened = ask("open", "tab", "open", origin + "/titled.html?name=worker")
    tab = opened["id"]
    try:
        if opened["isSelected"]:
            raise BrowserError("The worker tab opened in front")
        ask("goto", "goto", "--tab", tab, origin + "/late-agent.html")
        button = snapshot_ref(tool, tab, "Start")
        ask("click", "click", "--tab", tab, "--ref", button)
        field = snapshot_ref(tool, tab, "Message")
        ask("fill", "fill", "--tab", tab, "--ref", field, "from the worker")
        ask("snapshot", "snapshot", "--tab", tab, "--interactive")
        if not tool.value(tab, """document.querySelector('button').textContent === 'Clicked' &&
                                  document.querySelector('input').value === 'from the worker'"""):
            raise BrowserError("Background click or fill did not reach its page")
    finally:
        ask("close", "tab", "close", tab)


def work(tool: AgentTool, origin: str, events: list, stop: Event) -> None:
    while not stop.is_set():
        cycle(tool, origin, events)


def rounds(case: Case, worker) -> list:
    results = []
    page = "start"
    for number in range(1, 31):
        speed = ("fast", "normal", "bursts")[(number - 1) % 3]
        for key in ("l", "t"):
            if worker.done():
                worker.result()
            previous = page
            page, result = one_round(case, speed, key, number, page)
            results.append(result)
            if key == "t" and page != previous:
                case.desktop.key("w", "cmd")
                time.sleep(0.3)
                page = previous
    return results


def run(browser: Browser, evidence: Evidence) -> None:
    browser.hidden_settings = (SETTING,)
    browser.start_clean()
    case = Case(browser, evidence, "late results with a background agent")
    browser.open("/late.html?name=" + BACKGROUND, BACKGROUND, "l")
    browser.open("/late.html?name=start", "start")
    tool = AgentTool(browser, "background typing check")
    events = []
    cycle(tool, case.site.origin, events)
    stop = Event()
    with ThreadPoolExecutor(max_workers=1) as pool:
        worker = pool.submit(work, tool, case.site.origin, events, stop)
        try:
            results = rounds(case, worker)
        finally:
            stop.set()
    case.save("agent.json", events)
    worker.result()
    quit_app(case)
    rows = history(case)
    for result in results:
        result["agent"] = [name for name, start, end in events if result["start"] <= end <= result["end"]]
        report(case, rows, result)
    case.save("rounds.json", results)
