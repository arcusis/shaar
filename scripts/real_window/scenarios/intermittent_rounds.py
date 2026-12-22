# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Twenty rounds each of two faults that come and go in 0.3.4.

Command-Q after a cancelled print does not always quit (#4017), and text typed after Command-T can go
to the page instead of the launcher (#4026).
"""

from __future__ import annotations

from collections.abc import Callable
import time

from browser import Browser, BrowserError
from desktop import center, wait_until, walk
from evidence import Evidence
from scenarios.dialogs import PromptCase
from scenarios.printing import panel_is_open
from steps import Case, clear_system_prompt, run_cases, wait_for_window


ROUNDS = 20
PAUSES = (0.0, 0.3, 1.0)
NEEDLE = "needle"
DIALOG_PAGE = "intermittent-4026"


def twenty_rounds(case: Case, name: str, play: Callable[[Case, int], dict | None]) -> None:
    """A round gives None when it passed, and else what went wrong."""
    failed = []
    for number in range(1, ROUNDS + 1):
        case.desktop.assert_no_modifiers(f"{case.name}, start of round {number}")
        problem = play(case, number)
        if problem:
            failed.append({"round": number, **problem})
        print(f"  {case.name}: round {number} of {ROUNDS}: {problem or 'pass'}", flush=True)
        case.desktop.assert_no_modifiers(f"{case.name}, end of round {number}")
    case.check(name, not failed, {"passed": ROUNDS - len(failed), "rounds": ROUNDS, "failed rounds": failed})


def cancel_print_and_quit(case: Case, number: int) -> dict | None:
    """Clicks nothing between the panel and Command-Q, and reads no element tree: that refreshes the menus."""
    if not case.browser.running():
        case.browser.launch()
    page = f"intermittent-4017-{number}"
    case.browser.open(f"/print.html?name={page}", page)
    case.desktop.key("p", "cmd")
    wait_for_window(case, "Print")
    time.sleep(2)
    clear_system_prompt(case)
    case.desktop.key("escape")
    if not wait_until(lambda: not panel_is_open(case), 8):
        case.look(f"round-{number:02}-panel-stuck")
        case.browser.stop()
        return {"reason": "the print panel did not close"}
    time.sleep(0.5)
    if case.browser.quit():
        return None
    case.look(f"round-{number:02}-still-running")
    if window := case.browser.window():
        case.desktop.click(*center(window["frame"]))
    if not case.browser.quit():
        case.browser.stop()
    return {"reason": "Command-Q did not quit"}


def quit_after_cancel_rounds(case: Case) -> None:
    try:
        twenty_rounds(case, f"Command-Q quits after cancelled print in {ROUNDS} of {ROUNDS} rounds",
                      cancel_print_and_quit)
    finally:
        if not case.browser.running():
            case.browser.launch()


def close_an_alert(case: PromptCase, number: int) -> None:
    case.click_page(DIALOG_PAGE, "alert")
    if not case.wait_sheet("The alert text"):
        case.look(f"round-{number:02}-no-alert")
        raise BrowserError(f"The alert did not appear in round {number}")
    case.press("OK")
    if not case.gone():
        case.look(f"round-{number:02}-alert-stuck")
        raise BrowserError(f"The alert did not close in round {number}")


def type_after_command_t(case: PromptCase, number: int) -> dict | None:
    close_an_alert(case, number)
    case.click_page(DIALOG_PAGE, "draft")
    time.sleep(PAUSES[(number - 1) % len(PAUSES)])
    started = time.monotonic()
    case.desktop.key("t", "cmd")
    opened = bool(wait_until(lambda: case.browser.element("command-search"), 10))
    nodes: list[dict] = []
    if opened:
        case.desktop.type(NEEDLE)
        time.sleep(0.7)
        nodes = list(walk(case.desktop.tree(case.browser.pid)))
    text = next((node.get("value") or "" for node in nodes if node.get("identifier") == "command-search"), "")
    leaked = [item["data"]["value"] for item in case.site.events(DIALOG_PAGE, "draft", since=started)]
    passed = opened and text == NEEDLE and not leaked
    if not passed:
        case.shoot(f"round-{number:02}-miss")
    if case.browser.element("command-search"):
        case.browser.close_address_field()
    if leaked:
        case.click_page(DIALOG_PAGE, "draft")
        case.desktop.key("a", "cmd")
        case.desktop.key("backspace")
        time.sleep(0.3)
    return None if passed else {"opened": opened, "field": text, "typed into the page": leaked,
                                "focused": [str(node.get("role")) for node in nodes if node.get("focused")]}


def command_t_focus_rounds(case: PromptCase) -> None:
    case.browser.open(f"/dialogs.html?name={DIALOG_PAGE}", DIALOG_PAGE)
    twenty_rounds(case, f"Command-T opens and receives '{NEEDLE}' with zero page leak in {ROUNDS} of {ROUNDS} rounds",
                  type_after_command_t)


def run(browser: Browser, evidence: Evidence) -> None:
    run_cases(browser, evidence, {"quit after cancelled print (20 rounds)": quit_after_cancel_rounds})
    run_cases(browser, evidence, {"Command-T focus after alert (20 rounds)": command_t_focus_rounds}, PromptCase)
