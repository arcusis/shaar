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
from typing import Callable

from agent_tool import SETTING, AgentTool
from browser import Browser, BrowserError
from desktop import center, wait_until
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


def open_for_agent(case: Case) -> None:
    AgentTool(case.browser).ask("tab", "list")
    case.browser.pid = case.browser.running()
    if not wait_until(case.browser.window, 15):
        raise BrowserError("The start for an agent showed no window")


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


def check_opens_a_page(case: Case) -> None:
    started = time.monotonic()
    AgentTool(case.browser).ask("tab", "open", f"{case.site.origin}/titled.html?name=opened-by-an-agent")
    case.check("a page opens in it", case.site.wait("opened-by-an-agent", "load", since=started, timeout=15))


def click_dock(case: Case) -> bool:
    return click_dock_icon(case, case.browser.info["CFBundleName"])


def click_window(case: Case) -> bool:
    case.desktop.click(*center(case.browser.window()["frame"]))
    return True


def comes_with(click: Callable[[Case], bool]) -> Callable[[Case], None]:
    """The user turns to the Shaar that an agent opened. The other program still runs, or macOS would choose the next."""
    def action(case: Case) -> None:
        close_with_tabs(case, on=True)
        with another_app_active(case, "corner") as other:
            open_for_agent(case)
            before = case.desktop.session()["frontmostPID"]
            clicked = click(case)
            came = bool(wait_until(lambda: case.desktop.session()["frontmostPID"] == case.browser.pid, 10))
            case.look("after-the-click")
            case.check("the click brings Shaar to the front", before == other.pid and clicked and came,
                       {"in front before": before, "other": other.pid, "clicked": clicked, "came": came})
            case.check("Shaar then has the keyboard", came and case.browser.address_field_opens())
    return action


def setup_waits(case: Case) -> None:
    """The user never finished the setup. An agent must not bring it up."""
    close_with_tabs(case, on=True)
    (case.browser.data_directories()[0] / "first-run-pending").touch()
    with another_app_active(case, "corner") as other:
        open_for_agent(case)
        time.sleep(SETTLED)
        front, setup = case.desktop.session()["frontmostPID"], case.browser.element("Skip Setup")
        case.look("no-setup")
        case.check("no setup opens, and the other program stays in front", not setup and front == other.pid,
                   {"front": front, "other": other.pid, "setup": bool(setup)})
    quit_app(case)
    case.browser.launch()
    case.check("the next start by the user shows the setup", case.browser.element("Skip Setup"))
    case.browser.skip_first_run()


def left_closed(case: Case) -> None:
    """The user quits Shaar while an agent works there. The next command must not open it again."""
    close_with_tabs(case, on=True)
    case.browser.launch()
    tool = AgentTool(case.browser)
    tool.ask("text", "--tab", tool.tab(NAMES[0]))
    quit_app(case)
    refused = tool.reply("tab", "list")
    time.sleep(SETTLED)
    case.check("a command after the quit says that the user has quit Shaar, and does not open it",
               "has quit" in refused.get("error", {}).get("message", "") and not case.browser.pids(), refused)
    case.browser.launch()
    listed = tool.reply("tab", "list")
    case.check("once the user opens Shaar again, agents can use it", lists_the_tabs(listed), listed)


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
        "A click in the Dock after that": with_new_profile(comes_with(click_dock)),
        "A click in the window after that": with_new_profile(comes_with(click_window)),
        "The setup waits for the user": with_new_profile(setup_waits),
        "A quit by the user holds": with_new_profile(left_closed),
        "Agents leave Shaar closed": with_new_profile(stays_closed)})
