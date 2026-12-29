# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""AI agents work in tabs that are not in front, through the tool in the app.

0.3.4 does not have this. The unit tests have no real page, so this is where one behind the others answers. A page
that an agent uses believes that it is in front, so its own word does not count here: the colour on the screen does.
"""

from __future__ import annotations

from collections.abc import Callable, Iterator
from concurrent.futures import ThreadPoolExecutor
import contextlib
import json
import os
from pathlib import Path
import socket
import subprocess
import time

from agent_tool import SETTING, AgentTool
from browser import Browser, BrowserError
from desktop import center, same_frame, wait_until, walk
from evidence import Evidence
from page_engine import (CHROMIUM, WEBKIT, check_engine, open_ordinary, open_player, page_url,
                         require_secure_connections, with_player_site)
from scenarios.session import close_settings, open_settings
from scenarios.save_and_open import shows_colour
from steps import Case, run_cases, with_new_profile
from tabs import CLOSE_BUTTON, ROW, quit_app, row


FRONT, BEHIND = "front", "behind"
COLOURS = {FRONT: (224, 96, 16), BEHIND: (214, 232, 214)}  # Of titled.html and agent.html.
SIGN = "is using this tab"
SIDEBAR_BUTTON, SPACE_HEADER = "sidebar.leading", "sidebar-space-header-menu"
STOP, ALLOW = "Stop AI in this tab", "Let AI use this tab again"
SIZE = "[innerWidth, innerHeight]"
WAIT_SECONDS = 4
IN_FRONT = "[document.visibilityState, document.hasFocus()]"
ENGINE_LETS_GO = 45  # Seconds. The engine ends it 30 seconds after the last command.
SLEEP_MINUTES = 5
HOSTS_FILE = Path("/etc/hosts")
SLEEPABLE_HOST = "sleep.example.com"
HOSTS_MARKER = "# shaar-real-window-sleep"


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


ASK = "setTimeout(() => { window.answer = confirm('Really?') }, 200), 1"


def two_tabs(case: Case) -> tuple[AgentTool, str, str]:
    """The user opens both tabs. The second one is in front."""
    case.browser.open(f"/agent.html?name={BEHIND}", BEHIND, "l")
    case.browser.open(f"/titled.html?name={FRONT}", FRONT)
    tool = AgentTool(case.browser)
    return tool, tool.tab(BEHIND), tool.tab(FRONT)


def add(tool: AgentTool, tab: str, html: str) -> None:
    tool.value(tab, f"document.body.insertAdjacentHTML('beforeend', {json.dumps(html)})")


def click_on(tool: AgentTool, tab: str, element: str) -> None:
    x, y = tool.value(tab, f"(() => {{ const box = document.getElementById('{element}').getBoundingClientRect();"
                           " return [box.x + box.width / 2, box.y + box.height / 2] })()")
    tool.ask("click", "--tab", tab, "--point", f"{round(x)},{round(y)}")


def check_can_be_used(case: Case, tool: AgentTool, tab: str, front: str, name: str) -> None:
    """The page has a size, a click by its name arrives, and the user goes on seeing the other tab."""
    size, size_in_front = tool.value(tab, SIZE), tool.value(front, SIZE)
    case.check(f"{name} has the size of the tab in front", size == size_in_front and min(size) > 0,
               {"behind": size, "in front": size_in_front})
    snapshot = tool.ask("snapshot", "--tab", tab, "--interactive")
    case.save("snapshot.json", snapshot)
    click_on(tool, tab, "write")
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
    choose_at(case, row(case, name)["frame"], item)


def choose_at(case: Case, frame: dict, item: str) -> None:
    case.desktop.right_click(*center(frame))
    case.browser.click_control(item)
    time.sleep(0.5)  # The menu closes first, and then the app acts.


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
        answers = {name: reply.result() for name, reply in replies.items()}
    seconds = round(time.monotonic() - stopped, 1)
    for name, answer in answers.items():
        case.check(f"Stop ends {name}", error_code(answer) == "stoppedByUser", answer)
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
    heard = tool.ask("console", "--tab", behind)["next"]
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
    console = tool.ask("console", "--tab", behind, "--after", heard)
    case.check("nobody recorded the page after Stop", console.get("isIncomplete") is True, console)


def favorite_tile(case: Case) -> dict | None:
    """The button between the row of the sidebar button and the header of the space. Its name does not count."""
    above, below = (case.browser.element(name) for name in (SIDEBAR_BUTTON, SPACE_HEADER))
    if not above or not below:
        return None
    top, bottom = above["frame"]["y"] + above["frame"]["height"], below["frame"]["y"]
    right = below["frame"]["x"] + below["frame"]["width"]
    return next((node for node in case.browser.elements("") if node.get("role") == "AXButton" and "frame" in node
                 and node["frame"]["x"] < right and top <= node["frame"]["y"]
                 and node["frame"]["y"] + node["frame"]["height"] <= bottom), None)


def favorite(case: Case) -> None:
    tool, _, _ = two_tabs(case)
    choose_in_menu(case, BEHIND, "Add to Favorites")
    tab = tool.tab(BEHIND)
    tool.value(tab, "1")
    tile = wait_until(lambda: favorite_tile(case), 5)
    if not case.check("the favorite is in the sidebar", tile):
        return
    choose_at(case, tile["frame"], STOP)
    refused = tool.reply("eval", "--tab", tab, "1")
    case.check("a favorite can be taken back in its menu", error_code(refused) == "stoppedByUser", refused)


def long_wait(case: Case) -> None:
    """The engine lets a page behind go after 30 seconds without a command, and it would stop drawing."""
    tool, behind, _ = two_tabs(case)
    tool.value(behind, "setTimeout(() => requestAnimationFrame(() => document.body.append('drawn late')), 40000), 1")
    reply = tool.reply("wait", "--tab", behind, "--text", "drawn late", "--timeout", 60_000)
    case.check("a page behind draws for as long as an agent waits", "result" in reply, reply)


def is_selected(tool: AgentTool, tab: str) -> bool:
    return next(item for item in tool.ask("tab", "list") if item["id"] == tab)["isSelected"]


def check_window_in_use(case: Case, window: int, name: str) -> None:
    """The new window is there, and the user goes on in the old one."""
    listed = [item["id"] for item in case.browser.large_windows()]
    in_front = case.check(f"{name} does not come to the front", listed[:1] == [window], listed)
    # A window that came to the front has an address field too.
    case.check(f"{name} leaves the keyboard where it is", in_front and case.browser.address_field_opens())


def opens_behind(case: Case) -> None:
    tool, behind, _ = two_tabs(case)
    add(tool, behind, f'<p><a id="link" target="_blank" href="{page(case, "linked")}">Link</a></p>')
    click_on(tool, behind, "link")
    case.check("a link in a tab behind opens its tab behind", not is_selected(tool, tool.tab("linked")))
    check_still_in_front(case, "the user still sees the other tab after the link")

    window = case.browser.window()["id"]
    small = f"open('{page(case, 'popup')}', '', 'width=500,height=400')"
    add(tool, behind, f'<p><button id="popup" onclick="{small}">Window</button></p>')
    click_on(tool, behind, "popup")
    case.check("the agent finds the page of the new window", tool.tab("popup"))
    time.sleep(1.5)
    case.look("popup")
    check_window_in_use(case, window, "a window that a page behind opens")


def file_window(case: Case) -> None:
    tool, behind, _ = two_tabs(case)
    before = [item["id"] for item in case.browser.windows()]
    add(tool, behind, '<p><input id="file" type="file"></p>')
    click_on(tool, behind, "file")
    time.sleep(3)
    case.look("file-window")
    after = [item["id"] for item in case.browser.windows()]
    case.check("the file window of a page behind does not come over the window in use", after == before,
               {"before": before, "after": after})


def tab_that_asks(case: Case) -> tuple[AgentTool, str]:
    """An agent works in a page behind that asks whether to leave it."""
    tool, behind, _ = two_tabs(case)
    tool.value(behind, "addEventListener('beforeunload', event => event.preventDefault()), 1")
    click_on(tool, behind, "write")  # A page that nobody touched may not ask.
    return tool, behind


def leaving(case: Case) -> None:
    tool, behind = tab_that_asks(case)
    asked = tool.reply("tab", "close", behind)
    case.check("the agent is asked whether to leave", error_code(asked) == "dialogOpen", asked)
    case.look("asked-behind")
    case.check("the window in use shows no question", not case.browser.element("Leave"))
    check_still_in_front(case, "the user still sees the other tab while the page asks")
    tool.ask("dialog", "--tab", behind, "dismiss")
    case.check("the page stays", tool.value(behind, "1 + 1") == 2)

    found = row(case, BEHIND)
    case.desktop.move(*center(found["frame"]))
    case.browser.click_control(CLOSE_BUTTON + found["identifier"].removeprefix(ROW))
    shown = wait_until(lambda: case.browser.element("Leave"), 5)
    case.look("asked-the-user")
    if case.check("the user who closes the tab is asked", shown):
        case.browser.click_control("Leave")
        case.check("the tab closes", wait_until(lambda: behind not in sidebar_ids(case), 5))


def press_shortcut(case: Case) -> None:
    case.desktop.key("w", "cmd+shift")


def press_red_button(case: Case) -> None:
    button = next((node for node in walk(case.desktop.tree(case.browser.pid))
                   if node.get("subrole") == "AXCloseButton" and "frame" in node), None)
    if not button:
        raise BrowserError("The window has no close button")
    case.desktop.click(*center(button["frame"]))


def is_open(case: Case, window: int) -> bool:
    return any(item["id"] == window for item in case.browser.windows())


def answer_user(case: Case, close: Callable[[Case], None], button: str) -> bool:
    """The user closes the window and answers. False when no question comes."""
    close(case)
    shown = wait_until(lambda: case.browser.element("Leave"), 8)
    case.look(f"before-{button}")
    if case.check(f"the user who closes the window is asked, before {button}", shown):
        time.sleep(0.6)  # The question takes no yes in its first half second.
        case.browser.click_control(button)
    return bool(shown)


def user_closes_window(close: Callable[[Case], None]) -> Callable[[Case], None]:
    def action(case: Case) -> None:
        tool, behind = tab_that_asks(case)
        window = case.browser.window()["id"]
        if not answer_user(case, close, "Cancel"):
            return
        time.sleep(4)  # A window that nobody holds closes after three seconds.
        case.check("the window stays", is_open(case, window))
        case.check("the agent goes on in the page", tool.value(behind, "1 + 1") == 2)
        if answer_user(case, close, "Leave"):
            gone = wait_until(lambda: not is_open(case, window), 10)
            case.check("the window closes", gone and case.browser.running())
    return action


def agent_closes_window(case: Case) -> None:
    tool, behind = tab_that_asks(case)
    window = case.browser.window()["id"]
    own = next(tab["window"] for tab in tool.ask("tab", "list") if tab["id"] == behind)
    asked = tool.reply("window", "close", own)
    case.check("the agent is asked whether to leave", error_code(asked) == "dialogOpen", asked)
    time.sleep(4)  # A window that nobody holds closes after three seconds.
    case.look("agent-asked")
    case.check("the user sees no question", not case.browser.element("Leave"))
    case.check("the window waits for the agent", is_open(case, window))
    tool.ask("dialog", "--tab", behind, "dismiss")
    time.sleep(4)
    case.check("the window stays", is_open(case, window))
    case.check("the agent goes on in the page", tool.value(behind, "1 + 1") == 2)


def fullscreen(case: Case) -> None:
    tool, _, _ = two_tabs(case)
    window = case.browser.window()["id"]
    case.desktop.key("f", "cmd+ctrl")
    if not wait_until(lambda: same_frame(case.browser.window()["frame"], case.desktop.screen()), 8):
        raise BrowserError("The window did not go fullscreen")
    time.sleep(2)
    try:
        tool.ask("window", "open", "--url", page(case, "second"))
        time.sleep(2)
        case.look("window-in-fullscreen")
        check_window_in_use(case, window, "a window that an agent opens during fullscreen")
        check_still_in_front(case, "the user still sees the fullscreen window")
        second = tool.tab("second")
        size = tool.value(second, SIZE)
        case.check("the agent can use its page meanwhile", min(size) > 0, size)
        tool.value(second, "setTimeout(() => alert('Unseen'), 200), 1")
        check_still_in_front(case, "a message of that page leaves the user in fullscreen")
        tool.ask("dialog", "--tab", second, "accept")
    finally:
        case.desktop.key("f", "cmd+ctrl")
        time.sleep(2)
    shown = wait_until(lambda: len(case.browser.large_windows()) == 2, 8)
    case.look("after-fullscreen")
    case.check("the new window is there after fullscreen", shown)
    check_window_in_use(case, window, "the window that waited for the end of fullscreen")


@contextlib.contextmanager
def sleepable_http_host(host: str = SLEEPABLE_HOST) -> Iterator[str]:
    """Maps a non-development hostname to loopback so an HTTP tab can sleep and still be used by an agent."""
    entry = f"127.0.0.1 {host} {HOSTS_MARKER}"
    added = False
    if os.environ.get("GITHUB_ACTIONS"):
        existing = HOSTS_FILE.read_text(encoding="utf-8")
        if not any(line.split()[:2] == ["127.0.0.1", host] for line in existing.splitlines()):
            prefix = "" if not existing or existing.endswith("\n") else "\n"
            subprocess.run(["sudo", "-n", "tee", "-a", str(HOSTS_FILE)],
                           input=f"{prefix}{entry}\n", text=True, stdout=subprocess.DEVNULL, check=True)
            subprocess.run(["dscacheutil", "-flushcache"], check=False)
            added = True
    try:
        try:
            resolved = socket.gethostbyname(host)
        except OSError as error:
            raise BrowserError(f"{host} did not resolve to 127.0.0.1: {error}") from None
        if resolved != "127.0.0.1":
            raise BrowserError(f"{host} resolved to {resolved} instead of 127.0.0.1")
        yield host
    finally:
        if added:
            updated = "".join(line for line in HOSTS_FILE.read_text(encoding="utf-8").splitlines(keepends=True)
                              if line.strip() != entry)
            subprocess.run(["sudo", "-n", "tee", str(HOSTS_FILE)],
                           input=updated, text=True, stdout=subprocess.DEVNULL, check=True)
            subprocess.run(["dscacheutil", "-flushcache"], check=False)


def sleeping(case: Case) -> None:
    with sleepable_http_host() as host:
        quit_app(case)
        subprocess.run(["defaults", "write", case.browser.info["CFBundleIdentifier"],
                        "settingsSleepTimeoutMinutes", "-int", str(SLEEP_MINUTES)], check=True)
        case.browser.launch()
        # Allow plain HTTP on sleep.example.com so the test page loads; unrelated to what the case checks.
        open_settings(case.browser, "privacy")
        require_secure_connections(case, False)
        close_settings(case.browser)
        started = time.monotonic()
        case.browser.enter_address(f"http://{host}:{case.site.server_port}/agent.html?name={BEHIND}", "l")
        try:
            case.browser.loaded_state(BEHIND, started)
        except BrowserError:
            case.look("sleep-page-did-not-load")
            raise
        case.browser.open(f"/titled.html?name={FRONT}", FRONT)
        tool = AgentTool(case.browser)
        behind = tool.tab(BEHIND)

        def sleeps() -> bool:
            return "Sleeping" in row(case, BEHIND)["label"]

        if not wait_until(sleeps, (SLEEP_MINUTES + 4) * 60, 5):
            case.not_tested("a tab that sleeps can be used", "the tab did not go to sleep")
            return
        case.look("asleep")
        started = time.monotonic()
        answer = tool.reply("eval", "--tab", behind, "1 + 1")
        case.check("a tab that sleeps can be used", answer.get("result", {}).get("value") == 2,
                   {"answer": answer, "seconds": round(time.monotonic() - started, 1)})
        case.check("it is awake", wait_until(lambda: not sleeps(), 5))
        check_still_in_front(case, "the user still sees the other tab after it woke")


def check_question(case: Case, tool: AgentTool, tab: str) -> None:
    tool.value(tab, ASK)
    time.sleep(1)
    asked = tool.reply("eval", "--tab", tab, "1")
    case.check("the next command says what the page asks",
               error_code(asked) == "dialogOpen" and "Really?" in asked["error"]["message"], asked)
    case.look("question")
    tool.ask("dialog", "--tab", tab, "accept")
    case.check("the page gets the answer", tool.value(tab, "window.answer") is True)


def dialog_in_front(case: Case) -> None:
    tool, _, front = two_tabs(case)
    check_question(case, tool, front)
    case.check("the question is gone for the user too", case.browser.address_field_opens())


def dialog_behind(case: Case) -> None:
    tool, behind, _ = two_tabs(case)
    check_question(case, tool, behind)
    check_still_in_front(case, "a question behind does not come to the front")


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


def close_while_waiting(case: Case, tool: AgentTool, tab: str) -> None:
    commands = {
        "for the console": ("console", "--tab", tab, "--contains", "never written", "--wait", 30_000),
        "for a text": ("wait", "--tab", tab, "--text", "never written", "--timeout", 30_000),
    }
    with ThreadPoolExecutor() as pool:
        replies = {name: pool.submit(tool.reply, *words) for name, words in commands.items()}
        time.sleep(2)  # Both wait before the tab closes.
        tool.ask("tab", "close", tab)
        closed = time.monotonic()
        answers = {name: reply.result() for name, reply in replies.items()}
    seconds = round(time.monotonic() - closed, 1)
    for name, answer in answers.items():
        case.check(f"who waits {name} is told that the tab has closed", error_code(answer) == "tabNotFound", answer)
    case.check("nobody waits for a closed tab", seconds < 5, seconds)


def close_and_go(case: Case) -> None:
    tool, behind, _ = two_tabs(case)
    gone = tool.ask("goto", "--tab", behind, f"{case.site.origin}/titled.html?name=next")
    case.check("a tab behind goes to an address", "name=next" in gone["url"] and not gone["isLoading"], gone)
    back = tool.ask("back", "--tab", behind)
    case.check("it goes back", f"name={BEHIND}" in back["url"], back)
    close_while_waiting(case, tool, behind)
    case.check("a closed tab leaves the sidebar", wait_until(lambda: behind not in sidebar_ids(case), 5))
    check_still_in_front(case, "the user still sees the other tab")


def check_cannot_use(case: Case, tool: AgentTool, tab: str) -> None:
    """Every command that needs the page says at once why it cannot have it."""
    for words in (("snapshot",), ("eval", "1 + 1"), ("click", "--point", "20,20"), ("screenshot",), ("console",),
                  ("network",), ("wait", "--text", "never written", "--timeout", 60_000)):
        asked = time.monotonic()
        reply = tool.reply(words[0], "--tab", tab, *words[1:])
        seconds = round(time.monotonic() - asked, 1)
        says_why = error_code(reply) == "unsupported" and "macOS web engine" in reply["error"]["message"]
        case.check(f"{words[0]} says at once that it cannot use the page", says_why and seconds < 5,
                   {"answer": reply, "seconds": seconds})


def macos_engine(case: Case) -> None:
    """An agent cannot use a page in the macOS web engine, but it can do everything else with its tab."""
    page, following, beside = "player", "next-player", "beside"
    open_player(case, page, shortcut="l")
    if not check_engine(case, "control: the page is in the macOS web engine", page, WEBKIT):
        return
    open_ordinary(case, beside)
    tool = AgentTool(case.browser)
    tab = tool.tab(page)
    engines = {item["id"]: item.get("engine") for item in tool.ask("tab", "list")}
    case.check("only the tab in the macOS web engine is listed as one",
               engines == {tab: "webkit", tool.tab(beside): None}, engines)
    check_cannot_use(case, tool, tab)

    gone = tool.ask("goto", "--tab", tab, page_url(case.site.origin, following))
    arrived = f"name={following}" in gone["url"] and gone.get("engine") == "webkit"
    case.check("the tab goes to an address", arrived, gone)
    check_engine(case, "the user still sees the other tab", beside, CHROMIUM)
    tool.ask("tab", "select", tab)
    check_engine(case, "an agent can show the tab", following, WEBKIT)
    ordinary = tool.ask("goto", "--tab", tab, page_url(case.site.other_origin, "ordinary"))
    case.check("the tab leaves the macOS web engine for another site", "engine" not in ordinary, ordinary)
    case.check("the agent can use the page then", tool.value(tab, "1 + 1") == 2)
    tool.ask("tab", "close", tab)
    case.check("a closed tab leaves the sidebar", wait_until(lambda: tab not in sidebar_ids(case), 5))


def run(browser: Browser, evidence: Evidence) -> None:
    if not AgentTool(browser).is_in_app(evidence, "agent tabs"):
        return
    browser.hidden_settings = (SETTING,)
    run_cases(browser, evidence, {f"agent, {name}": with_new_profile(action) for name, action in {
        "a tab that is not selected": not_selected,
        "a tab that was never shown": never_shown,
        "two tabs at the same time": at_the_same_time,
        "the sign and Stop": sign_and_stop,
        "Stop in a favorite": favorite,
        "a page after Stop": lets_go,
        "a long wait": long_wait,
        "a dialog in front": dialog_in_front,
        "a dialog behind": dialog_behind,
        "what a page behind opens": opens_behind,
        "a file window behind": file_window,
        "leaving a page behind": leaving,
        "the user closes the window with the keyboard": user_closes_window(press_shortcut),
        "the user closes the window with the red button": user_closes_window(press_red_button),
        "an agent closes the window": agent_closes_window,
        "windows": windows,
        "a window during fullscreen": fullscreen,
        "going and closing": close_and_go,
        "a tab that sleeps": sleeping,
    }.items()} | {"agent, a tab in the macOS web engine": with_player_site(macos_engine)})
