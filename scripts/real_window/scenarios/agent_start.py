# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A command of an AI agent opens Shaar while the user works in another program (#4264).

macOS decides whether an app that starts comes to the front and how many copies start, so only a real start shows it.
An older version does not start at all, so the first check fails there.
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import time

from agent_tool import SETTING, AgentTool
from browser import Browser
from desktop import wait_until
from evidence import Evidence
from steps import Case, another_app_active, click_dock_icon, run_cases, with_new_profile
from tabs import open_tabs, quit_app


NAMES = ("heron", "ibis")
AGENTS = ("first agent", "second agent", "third agent")
ACTIVATED = "NSWorkspaceDidActivateApplicationNotification"
SETTLED = 5  # Seconds in which something would still come to the front or start.


def close_with_tabs(case: Case, on: bool) -> None:
    """Shaar has two tabs of the user and is closed. The switch is on or off."""
    quit_app(case)
    app = case.browser.info["CFBundleIdentifier"]
    subprocess.run(["defaults", "write", app, SETTING, "-bool", "YES" if on else "NO"], check=True)
    case.browser.launch()
    open_tabs(case, NAMES)
    quit_app(case)


def activated(log: Path) -> list[str]:
    """The apps that came to the front meanwhile."""
    events = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()]
    return [event["app"] for event in events if event["event"] == ACTIVATED]


def lists_the_tabs(reply: dict) -> bool:
    addresses = [tab["url"] for tab in reply.get("result", [])]
    return all(any(f"name={name}" in address for address in addresses) for name in NAMES)


def error_code(reply: dict) -> str | None:
    return reply.get("error", {}).get("code")


def opened_by_agents(case: Case) -> None:
    close_with_tabs(case, on=True)
    log = case.path("front.jsonl")
    with another_app_active(case, "corner") as other, case.desktop.watch(other.pid, log):
        started = time.monotonic()
        with ThreadPoolExecutor() as pool:
            replies = list(pool.map(lambda name: AgentTool(case.browser, name).reply("tab", "list"), AGENTS))
        case.save("start.json", {"seconds": round(time.monotonic() - started, 1), "replies": replies})
        case.check("the first command of every agent opens Shaar and lists the tabs of the user",
                   all(map(lists_the_tabs, replies)), replies)
        heard = bool(wait_until(case.browser.is_heard, SETTLED, 0.2))
        copies = case.browser.pids()
        case.check("one copy of Shaar runs", len(copies) == 1, copies)
        case.check("it starts without a sound", not heard)
        front = case.desktop.session()["frontmostPID"]
        case.look("started-behind")
        case.check("the other program keeps the keyboard all the time", front == other.pid and not activated(log),
                   {"front": front, "other": other.pid, "came to the front": activated(log)})
        case.browser.pid = case.browser.running()
        check_opens_a_page(case)
    clicked = click_dock_icon(case, case.browser.info["CFBundleName"])
    came = wait_until(lambda: case.desktop.session()["frontmostPID"] == case.browser.pid, 10)
    case.look("after-the-dock")
    case.check("a click in the Dock shows the window", clicked and came and case.browser.window(),
               {"clicked": clicked, "in front": bool(came)})


def check_opens_a_page(case: Case) -> None:
    started = time.monotonic()
    AgentTool(case.browser).ask("tab", "open", f"{case.site.origin}/titled.html?name=opened-by-an-agent")
    case.check("a page opens in it", case.site.wait("opened-by-an-agent", "load", since=started, timeout=15))


def stays_closed(case: Case) -> None:
    """What must not happen gets time to happen."""
    close_with_tabs(case, on=True)
    tool = AgentTool(case.browser)
    status = tool.reply("status")
    time.sleep(SETTLED)
    case.check("shaar status says that Shaar does not run, and does not open it",
               error_code(status) == "notRunning" and not case.browser.pids(), status)
    case.browser.launch()
    close_with_tabs(case, on=False)
    refused = tool.reply("tab", "list")
    time.sleep(SETTLED)
    case.check("while AI control is off a command says so, and does not open Shaar",
               error_code(refused) == "switchedOff" and not case.browser.pids(), refused)
    case.browser.launch()


def run(browser: Browser, evidence: Evidence) -> None:
    if not AgentTool(browser).is_in_app(evidence, "Agents open Shaar"):
        return
    run_cases(browser, evidence, {
        "Agents open Shaar": with_new_profile(opened_by_agents),
        "Agents leave Shaar closed": with_new_profile(stays_closed)})
