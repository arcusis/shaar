# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""AI agents work in tabs that are not in front, through the tool in the app.

0.3.4 does not have this. The unit tests have no real page, so this is where one behind the others answers. A page
that an agent uses believes that it is in front, so its own word does not count here: the colour on the screen does.
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import time

from agent_tool import SETTING, AgentTool
from browser import Browser, BrowserError
from desktop import center, wait_until
from evidence import Evidence
from scenarios.save_and_open import shows_colour
from steps import Case, run_cases, with_new_profile
from tabs import ROW, row


FRONT, BEHIND = "front", "behind"
COLOURS = {FRONT: (224, 96, 16), BEHIND: (214, 232, 214)}  # Of titled.html and agent.html.
SIGN = "is using this tab"
STOP, ALLOW = "Stop AI in this tab", "Let AI use this tab again"
SIZE = "[innerWidth, innerHeight]"
WAIT_SECONDS = 4
IN_FRONT = "[document.visibilityState, document.hasFocus()]"
ENGINE_LETS_GO = 45  # Seconds. The engine ends it 30 seconds after the last command.


def page(case: Case, name: str) -> str:
    return f"{case.site.origin}/agent.html?name={name}"


def error_code(reply: dict) -> str | None:
    return reply.get("error", {}).get("code")


def shows(case: Case, name: str) -> bool:
    """Whether this page is drawn in the window."""
    return bool(wait_until(lambda: shows_colour(case, COLOURS[name], name), 5, 1))


def check_still_in_front(case: Case, name: str) -> None:
    """What must not change has nothing to wait for, so this gives a wrong change time to show."""
    time.sleep(1.5)
    case.check(name, shows(case, FRONT))


def two_tabs(case: Case) -> tuple[AgentTool, str, str]:
    """The user opens both tabs. The second one is in front."""
    case.browser.open(f"/agent.html?name={BEHIND}", BEHIND, "l")
    case.browser.open(f"/titled.html?name={FRONT}", FRONT)
    tool = AgentTool(case.browser)
    return tool, tool.tab(BEHIND), tool.tab(FRONT)


def check_can_be_used(case: Case, tool: AgentTool, tab: str, front: str, name: str) -> None:
    """The page has a size, a click by its name arrives, and the user goes on seeing the other tab."""
    size, size_in_front = tool.value(tab, SIZE), tool.value(front, SIZE)
    case.check(f"{name} has the size of the tab in front", size == size_in_front and min(size) > 0,
               {"behind": size, "in front": size_in_front})
    snapshot = tool.ask("snapshot", "--tab", tab, "--interactive")
    case.save("snapshot.json", snapshot)
    x, y = tool.value(tab, "(() => { const box = document.getElementById('write').getBoundingClientRect();"
                           " return [box.x + box.width / 2, box.y + box.height / 2] })()")
    tool.ask("click", "--tab", tab, "--point", f"{round(x)},{round(y)}")
    messages = tool.messages(tab, "--contains", "written-by-a-click", "--wait", 5_000)
    case.check(f"a click in {name} arrives", len(messages) == 1, messages)
    picture = tool.reply("screenshot", "--tab", tab)
    case.check(f"{name} can be photographed", "result" in picture, picture.get("error"))
    state = tool.value(tab, IN_FRONT)
    case.check(f"{name} believes that it is in front", state == ["visible", True], state)
    check_still_in_front(case, f"the user still sees the other tab after work in {name}")


def not_selected(case: Case) -> None:
    tool, behind, front = two_tabs(case)
    check_can_be_used(case, tool, behind, front, "a tab that is not selected")


def never_shown(case: Case) -> None:
    case.browser.open(f"/titled.html?name={FRONT}", FRONT, "l")
    tool = AgentTool(case.browser)
    opened = tool.ask("tab", "open", page(case, BEHIND))
    case.check("a new tab opens behind and is loaded", not opened["isSelected"] and not opened["isLoading"], opened)
    check_can_be_used(case, tool, opened["id"], tool.tab(FRONT), "a tab that was never shown")
    tool.ask("tab", "select", opened["id"])
    case.check("it is drawn when it is shown for the first time", shows(case, BEHIND))
    case.look("shown")


def at_the_same_time(case: Case) -> None:
    tool, behind, front = two_tabs(case)
    slow = f"new Promise(done => setTimeout(() => done('done'), {WAIT_SECONDS * 1000}))"

    def seconds_for(*tabs: str) -> float:
        started = time.monotonic()
        with ThreadPoolExecutor() as pool:
            answers = list(pool.map(lambda tab: tool.value(tab, slow), tabs))
        if answers != ["done"] * len(tabs):
            raise BrowserError(f"The scripts gave {answers}")
        return round(time.monotonic() - started, 1)

    together, one_tab = seconds_for(behind, front), seconds_for(behind, behind)
    case.check("two tabs do not wait for each other", together < 2 * WAIT_SECONDS, together)
    case.check("one tab does one thing after the other", one_tab >= 2 * WAIT_SECONDS, one_tab)


def choose_in_menu(case: Case, name: str, item: str) -> None:
    case.desktop.right_click(*center(row(case, name)["frame"]))
    case.browser.click_control(item)
    time.sleep(0.5)


def has_sign(case: Case, name: str) -> bool:
    return f"first agent {SIGN}" in row(case, name).get("label", "")


def check_stop(case: Case, tool: AgentTool, tab: str) -> None:
    commands = {
        "a script": ("eval", "--tab", tab, "new Promise(done => setTimeout(done, 15000))"),
        "what waits for its turn": ("eval", "--tab", tab, "window.wasReached = true"),
        "waiting for a text": ("wait", "--tab", tab, "--text", "never written", "--timeout", 60_000),
        "waiting for the console": ("console", "--tab", tab, "--contains", "never written", "--wait", 60_000),
    }
    with ThreadPoolExecutor() as pool:
        replies = {}
        for name, words in commands.items():
            replies[name] = pool.submit(tool.reply, *words)
            time.sleep(0.5)  # Each is there before the next one comes.
        choose_in_menu(case, BEHIND, STOP)
        stopped = time.monotonic()
        codes = {name: error_code(reply.result()) for name, reply in replies.items()}
    seconds = round(time.monotonic() - stopped, 1)
    for name, code in codes.items():
        case.check(f"Stop ends {name}", code == "stoppedByUser", code)
    case.check("Stop ends all of it at once", seconds < 3, seconds)


def lets_go(case: Case) -> None:
    """A page that nobody uses any more may not go on as if somebody looked at it."""
    tool, behind, _ = two_tabs(case)
    if not case.check("control: the page behind believes that it is in front",
                      tool.value(behind, IN_FRONT) == ["visible", True]):
        return
    choose_in_menu(case, BEHIND, STOP)
    knows = wait_until(lambda: (case.site.state(BEHIND) or {}).get("hidden"), ENGINE_LETS_GO, 1)
    case.check("after Stop the page soon knows that it is behind", knows, case.site.state(BEHIND))


def sign_and_stop(case: Case) -> None:
    tool, behind, front = two_tabs(case)
    tool.value(behind, "1")
    case.look("sign")
    case.check("the tab in use has the sign", wait_until(lambda: has_sign(case, BEHIND), 5))
    case.check("the other tab has none", not has_sign(case, FRONT))
    check_stop(case, tool, behind)
    case.check("the sign goes", wait_until(lambda: not has_sign(case, BEHIND), 5))
    window = tool.ask("window", "list")[0]["id"]
    refused = tool.reply("window", "close", window)
    case.check("no agent closes the window around that tab",
               error_code(refused) == "stoppedByUser" and len(case.browser.large_windows()) == 1, refused)
    refused = tool.reply("eval", "--tab", behind, "1")
    case.check("the tab stays with the user", error_code(refused) == "stoppedByUser", refused)
    case.check("the other tab can still be used", tool.value(front, "1 + 1") == 2)
    choose_in_menu(case, BEHIND, ALLOW)
    case.check("the user can allow it again", tool.value(behind, "1 + 1") == 2)
    case.check("what waited never ran", tool.value(behind, "window.wasReached === undefined") is True)


def dialog_behind(case: Case) -> None:
    tool, behind, _ = two_tabs(case)
    tool.value(behind, "setTimeout(() => { window.answer = confirm('Really?') }, 200), 1")
    time.sleep(1)
    asked = tool.reply("eval", "--tab", behind, "1")
    case.check("the next command says what the page asks",
               error_code(asked) == "dialogOpen" and "Really?" in asked["error"]["message"], asked)
    case.look("dialog-behind")
    check_still_in_front(case, "a question behind does not come to the front")
    tool.ask("dialog", "--tab", behind, "accept")
    case.check("the page gets the answer", tool.value(behind, "window.answer") is True)


def windows(case: Case) -> None:
    tool, behind, _ = two_tabs(case)
    before = case.browser.window()["id"]
    opened = tool.ask("window", "open", "--url", f"{case.site.origin}/titled.html?name=second")
    time.sleep(1)
    case.look("second-window")
    listed = [window["id"] for window in case.browser.large_windows()]
    case.check("the new window is behind the one in use", len(listed) == 2 and listed[0] == before, listed)
    case.check("the window in use still has the keyboard", case.browser.address_field_opens())
    moved = tool.ask("tab", "move", behind, "--window", opened["id"])
    case.check("a tab moves to the other window", moved["window"] == opened["id"], moved)
    tool.ask("window", "close", opened["id"])
    closed = wait_until(lambda: len(case.browser.large_windows()) == 1, 8)
    case.check("the window closes", closed)
    gone = tool.reply("eval", "--tab", behind, "1")
    case.check("its tabs are gone", error_code(gone) == "tabNotFound", gone)


def sidebar_ids(case: Case) -> set[str]:
    return {node["identifier"].removeprefix(ROW) for node in case.browser.elements(ROW)}


def close_and_go(case: Case) -> None:
    tool, behind, _ = two_tabs(case)
    gone = tool.ask("goto", "--tab", behind, f"{case.site.origin}/titled.html?name=next")
    case.check("a tab behind goes to an address", "name=next" in gone["url"] and not gone["isLoading"], gone)
    back = tool.ask("back", "--tab", behind)
    case.check("it goes back", f"name={BEHIND}" in back["url"], back)
    tool.ask("tab", "close", behind)
    case.check("a closed tab leaves the sidebar", wait_until(lambda: behind not in sidebar_ids(case), 5))
    check_still_in_front(case, "the user still sees the other tab")


def run(browser: Browser, evidence: Evidence) -> None:
    if not AgentTool(browser).path.is_file():
        evidence.not_tested("agent tabs", "AI agents can use tabs", "this build has no AI control")
        return
    browser.hidden_settings = (SETTING,)
    run_cases(browser, evidence, {f"agent, {name}": with_new_profile(action) for name, action in {
        "a tab that is not selected": not_selected,
        "a tab that was never shown": never_shown,
        "two tabs at the same time": at_the_same_time,
        "the sign and Stop": sign_and_stop,
        "a page after Stop": lets_go,
        "a dialog behind": dialog_behind,
        "windows": windows,
        "going and closing": close_and_go,
    }.items()})
