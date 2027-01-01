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


def cycle(tool: AgentTool, case: Case, events: list) -> None:
    def ask(name: str, *args: str) -> dict:
        start = time.time()
        result = tool.ask(*args)
        events.append((name, start, time.time()))
        return result

    origin = case.site.origin
    url = origin + "/titled.html?name=worker"
    before = tool.ask("tab", "list")
    opened = ask("open", "tab", "open", url)
    tab = opened["id"]
    try:
        if opened["isSelected"]:
            proof = {"command": ["shaar", "tab", "open", url, "--json", "--agent", tool.agent],
                     "before": before, "opened": opened, "times": events[-1],
                     "after": tool.ask("tab", "list"), "observed": time.time()}
            case.save("selected-worker.json", proof)
            case.shoot("selected-worker")
            proof["focus"] = case.desktop.call("keyboard-field", case.browser.pid)
            proof["afterCapture"] = tool.ask("tab", "list")
            case.save("selected-worker.json", proof)
            events.append(("selected", events[-1][2], events[-1][2]))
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


def work(tool: AgentTool, case: Case, events: list, stop: Event) -> None:
    while not stop.is_set():
        cycle(tool, case, events)


def rounds(case: Case, tool: AgentTool, events: list) -> list:
    results = []
    page = "start"
    for number in range(1, 7):
        speed = ("fast", "normal", "bursts")[(number - 1) % 3]
        stop = Event()
        with ThreadPoolExecutor(max_workers=1) as pool:
            worker = pool.submit(work, tool, case, events, stop)
            try:
                page, current = one_round(case, speed, "l", number, page)
                results.append(current)
                new_page, new_tab = one_round(case, speed, "t", number, page)
                results.append(new_tab)
            finally:
                stop.set()
        worker.result()
        # Wait until the agent has closed its tab. Otherwise Cmd-W can select its neighbour.
        if new_page != page:
            case.desktop.key("w", "cmd")
            time.sleep(0.3)
    return results


def run(browser: Browser, evidence: Evidence) -> None:
    browser.hidden_settings = (SETTING,)
    browser.start_clean()
    case = Case(browser, evidence, "late results with a background agent")
    browser.open("/late.html?name=" + BACKGROUND, BACKGROUND, "l")
    browser.open("/late.html?name=start", "start")
    tool = AgentTool(browser, "background typing check")
    events = []
    cycle(tool, case, events)
    try:
        results = rounds(case, tool, events)
    finally:
        case.save("agent.json", events)
    quit_app(case)
    rows = history(case)
    for result in results:
        result["agent"] = [name for name, start, end in events if result["start"] <= end <= result["end"]]
        case.check(result["label"] + " worker stays behind during typing",
                   "selected" not in result["agent"], result["agent"])
        report(case, rows, result)
    case.save("rounds.json", results)
