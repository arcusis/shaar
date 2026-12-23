# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Scripts, console and network of a page for AI agents, through the tool in the app.

0.3.4 does not have them. The unit tests use a stand-in for the engine, so this is where the engine itself answers.
"""

from __future__ import annotations

import base64
from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
import hashlib
import time
from urllib.parse import urlsplit

from agent_tool import SETTING, AgentTool
from browser import Browser, BrowserError
from desktop import center
from evidence import Evidence
from scenarios.private_settings import PAGE as PRIVATE, close_private_window, open_private_page
from site_server import PAGES, Handler
from steps import Case, run_cases, with_new_profile
from tabs import ROW, rows


PAGE, STOPS, BUSY, OTHER = "heron", "stops", "busy", "other"
SOCKET_SUFFIX = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"  # From the WebSocket standard.
LONG = 50_000
IDLE_SECONDS = 5 * 60
RELEASE_SECONDS = 15  # The app looks every five seconds and then waits twice three for the page.


class AgentHandler(Handler):
    def do_GET(self) -> None:
        path = urlsplit(self.path).path
        if path == "/agent-moved":
            self.send_response(302)
            self.send_header("Location", "/agent-arrived")
            self.send_header("Content-Length", "0")
            self.end_headers()
        elif path == "/agent-arrived":
            self.respond(b"arrived")
        elif path == "/agent.html":
            # The engine only has the content of a page that its server lets it keep.
            self.respond((PAGES / "agent.html").read_bytes(), "text/html", {"Cache-Control": "max-age=60"})
        elif path == "/agent-broken":
            self.close_connection = True  # Without an answer.
        elif path == "/agent-socket":
            self.open_socket()
        else:
            super().do_GET()

    def open_socket(self) -> None:
        """Takes the socket and closes it at once."""
        digest = hashlib.sha1((self.headers.get("Sec-WebSocket-Key", "") + SOCKET_SUFFIX).encode()).digest()
        self.send_response(101)
        for name, value in {"Upgrade": "websocket", "Connection": "Upgrade",
                            "Sec-WebSocket-Accept": base64.b64encode(digest).decode()}.items():
            self.send_header(name, value)
        self.end_headers()
        self.close_connection = True


def open_tab(case: Case, page: str = PAGE, file: str = "agent.html", shortcut: str = "l") -> tuple[AgentTool, str]:
    case.browser.open(f"/{file}?name={page}", page, shortcut)
    tool = AgentTool(case.browser)
    return tool, tool.tab(page)


def failed_after(tool: AgentTool, tab: str, script: str) -> tuple[dict, float]:
    started = time.monotonic()
    reply = tool.reply("eval", "--tab", tab, script)
    return reply.get("error", {}), round(time.monotonic() - started, 1)


def scripts(case: Case) -> None:
    tool, tab = open_tab(case)
    case.check("a value comes back as JSON", tool.value(tab, "({a: [1, 'two', null]})") == {"a": [1, "two", None]})
    later = "new Promise(done => setTimeout(() => done('later'), 500))"
    case.check("a promise is waited for", tool.value(tab, later) == "later")
    error, _ = failed_after(tool, tab, "(() => { throw new Error('thrown-heron') })()")
    case.check("an error says what was thrown",
               error.get("code") == "pageError" and "thrown-heron" in error.get("message", ""), error)

    part = tool.value(tab, f"'x'.repeat({LONG})")
    text, is_cut = part["text"], part.get("isCut")
    while more := part.get("more"):
        part = tool.ask("more", more["id"], "--from", more["from"])
        text += part["text"]
    case.check("a long text says that it is cut, and the rest can be read",
               is_cut and text == "x" * LONG, {"cut": is_cut, "read": len(text)})

    for name, script, longest in (("a script that never ends", "while (true) {}", 25),
                                  ("a promise that never ends", "new Promise(() => {})", 45)):
        error, seconds = failed_after(tool, tab, script)
        case.check(f"{name} is given up", error and seconds < longest, {"error": error, "seconds": seconds})
        case.check(f"the page can be used after {name}", tool.value(tab, "1 + 1") == 2)


def console(case: Case) -> None:
    tool, tab = open_tab(case)
    first = tool.ask("console", "--tab", tab)["messages"]
    case.check("messages from before the recording are listed as earlier ones",
               any(row["text"] == "written-at-load" and row.get("isEarlier") for row in first), first)
    tool.value(tab, "setTimeout(() => { throw new Error('broken-later') }), 1")
    tool.value(tab, "Promise.reject(new Error('refused-later')), 1")
    time.sleep(1)
    problems = [row for row in tool.ask("console", "--tab", tab, "--errors")["messages"] if not row.get("isEarlier")]
    case.check("an uncaught error and a refused promise are listed",
               len([row for row in problems if row["text"].startswith("Uncaught")]) == 2, problems)

    seen = tool.ask("console", "--tab", tab)["next"]
    tool.ask("reload", "--tab", tab)
    time.sleep(1)
    after = tool.ask("console", "--tab", tab, "--after", seen)["messages"]
    case.check("the message of a page load is there once",
               [row["text"] for row in after].count("written-at-load") == 1, after)
    errors = [row for row in after if row["text"].startswith("Uncaught")]
    case.check("the error and the refused promise of a page load say where they were",
               len(errors) == 2 and all("/agent.js:" in str(row.get("stack")) for row in errors), after)


def waiting(case: Case) -> None:
    tool, tab = open_tab(case)
    tool.messages(tab)
    with ThreadPoolExecutor() as pool:
        started = time.monotonic()
        answer = pool.submit(tool.messages, tab, "--contains", "written-by-a-click", "--wait", 30_000)
        time.sleep(2)
        case.check("control: it waits while the page writes nothing", not answer.done())
        case.browser.click_page(PAGE, "write")
        found, seconds = answer.result(), round(time.monotonic() - started, 1)
    case.check("a click in the page ends the waiting", len(found) == 1 and seconds < 25,
               {"found": found, "seconds": seconds})


def network(case: Case) -> None:
    tool, tab = open_tab(case)
    seen = tool.ask("network", "--tab", tab)["next"]
    tool.ask("reload", "--tab", tab)
    time.sleep(2)
    requests = tool.ask("network", "--tab", tab, "--after", seen, "--contains", "/agent")["requests"]
    case.save("requests.json", requests)

    def listed(end: str) -> list[dict]:
        return [item for item in requests if item["url"].split("?")[0].endswith(end)]

    for end, state, status in (("/agent.html", "done", 200), ("/agent.js", "done", 200),
                               ("/agent-moved", "redirected", None), ("/agent-arrived", "done", 200),
                               ("/agent-broken", "failed", None), ("/agent-socket", "done", 101)):
        rows_of_it = listed(end)
        case.check(f"{end} is listed once, as it ended",
                   [(item["state"], item.get("status")) for item in rows_of_it] == [(state, status)], rows_of_it)
    for end in ("/agent.html", "/agent.js"):
        reply = tool.reply("network", "--tab", tab, "--request", listed(end)[0]["id"]) if listed(end) else {}
        case.check(f"the content of {end} can be read",
                   reply.get("result", {}).get("content") == (PAGES / end[1:]).read_text(encoding="utf-8"), reply)


def several_agents(case: Case) -> None:
    first, tab = open_tab(case)
    second = AgentTool(case.browser, "second agent")
    third = AgentTool(case.browser, "third agent")
    behind = third.ask("tab", "open", f"{case.site.origin}/agent.html?name={OTHER}")["id"]
    for tool, where in ((first, tab), (third, behind)):
        tool.messages(where)

    def write_and_read(tool: AgentTool, where: str, word: str) -> list[str]:
        for number in range(5):
            tool.value(where, f"console.log('{word}-{number}')")
        return tool.messages(where, "--contains", f"{word}-")

    with ThreadPoolExecutor() as pool:
        silent = pool.submit(first.messages, tab, "--contains", "never-written", "--wait", 20_000)
        started = time.monotonic()
        answers = {word: pool.submit(write_and_read, tool, where, word) for word, tool, where in
                   (("one", first, tab), ("two", second, tab), ("three", third, behind))}
        got = {word: answer.result() for word, answer in answers.items()}
        seconds = round(time.monotonic() - started, 1)
        case.check("nobody waits for an agent that waits for a message", not silent.done(), {"seconds": seconds})
        silent.result()
    case.check("each agent reads all of its messages",
               all(got[word] == [f"{word}-{number}" for number in range(5)] for word in got), got)
    here, there = first.messages(tab), third.messages(behind)
    case.check("agents in one tab read the same", {"one-4", "two-4"} <= set(here) and "three-4" not in here, here)
    case.check("the tab in the background has only its own messages",
               "three-4" in there and not {"one-4", "two-4"} & set(there), there)


def check_goes_on(case: Case, name: str, answer: dict) -> None:
    case.check(f"{name}: the recording goes on",
               not answer.get("isIncomplete") and "note" not in answer, answer)


def slow_script(case: Case) -> None:
    tool, tab = open_tab(case)
    tool.ask("console", "--tab", tab)
    for name, script in (
            ("a script that waits", "new Promise(done => setTimeout(() => done(1), 5000))"),
            ("a script that is busy",
             "(() => { const end = Date.now() + 5000; while (Date.now() < end); return 1 })()")):
        tool.value(tab, f"console.log('before {name}')")
        with ThreadPoolExecutor() as pool:
            running = pool.submit(tool.value, tab, script)
            time.sleep(1)
            during = tool.ask("console", "--tab", tab)
            case.check(f"{name}: control: it takes its time", running.result() == 1)
        after = tool.ask("console", "--tab", tab)
        case.check(f"{name}: the message from before it is there",
                   all(f"before {name}" in [row["text"] for row in answer["messages"]] for answer in (during, after)))
        check_goes_on(case, name, after)


def busy_page(case: Case) -> None:
    """The page works for four seconds while it loads, and asks the server before and after that."""
    tool, tab = open_tab(case, BUSY, "agent-busy.html")
    seen = tool.ask("network", "--tab", tab)["next"]
    with ThreadPoolExecutor() as pool:
        loading = pool.submit(tool.reply, "reload", "--tab", tab)
        while not loading.done():
            tool.ask("network", "--tab", tab)
            time.sleep(0.5)
    time.sleep(2)
    took = tool.value(tab, "busyMilliseconds")
    case.check("control: the page was busy", took >= 4000, took)
    answer = tool.ask("network", "--tab", tab, "--after", seen, "--contains", "/agent-")
    asked = [item["url"].split("/")[-1] for item in answer["requests"]]
    case.check("all requests of the page are there",
               asked == [f"agent-busy.html?name={BUSY}", "agent-arrived?busy=before", "agent-arrived?busy=after"],
               asked)
    check_goes_on(case, "a busy page", answer)


def moved_tab(case: Case) -> None:
    tool, tab = open_tab(case)
    case.browser.open(f"/titled.html?name={OTHER}", OTHER)
    seen = tool.ask("console", "--tab", tab)["next"]
    window = tool.ask("window", "open", "--url", f"{case.site.origin}/titled.html?name=target")["id"]
    moved = tool.ask("tab", "move", tab, "--window", window)
    case.look("moved")
    if not case.check("control: the tab is in the other window", moved["window"] == window, moved):
        return
    tool.value(tab, "console.log('after-the-move')")
    time.sleep(0.5)
    # The page loads again in the other window, so its console is a new one.
    after = tool.ask("console", "--tab", tab, "--after", seen)
    case.check("the answer after the move says that something is missing", after.get("isIncomplete"), after)
    found = tool.messages(tab)
    case.check("messages from after the move are there", {"written-at-load", "after-the-move"} <= set(found), found)


def stands_still(case: Case) -> bool:
    """A page that goes on reports four times a second."""
    time.sleep(1.5)
    return case.site.state(STOPS, timeout=4) is None


def agent_clicks(case: Case, tool: AgentTool, tab: str) -> bool:
    x, y = center(case.site.state(STOPS)["boxes"]["press"])
    started = time.monotonic()
    tool.ask("click", "--tab", tab, "--point", f"{round(x)},{round(y)}")
    return bool(case.site.wait(STOPS, "click", since=started, timeout=5))


def debugger_and_agents(case: Case) -> None:
    tool, tab = open_tab(case, STOPS, "agent-stops.html")
    case.check("a script runs", tool.value(tab, "1 + 1") == 2)
    case.check("a click of the agent arrives", agent_clicks(case, tool, tab))
    case.check("the page goes on when an agent uses it", not stands_still(case))
    first = tool.reply("console", "--tab", tab)
    case.save("first-answer.json", first)
    time.sleep(RELEASE_SECONDS)
    case.check("the page goes on by itself after an agent read its console", not stands_still(case))
    note = tool.ask("console", "--tab", tab).get("note", "")
    case.check("the next answer says that the page stood still", "debugger" in note, note)
    time.sleep(RELEASE_SECONDS)
    case.check("the page goes on after the second time too", not stands_still(case))


def debugger_and_developer_tools(is_recorded: bool) -> Callable[[Case], None]:
    """Whoever opens the Developer Tools wants the page to stop."""
    def action(case: Case) -> None:
        tool, tab = open_tab(case, STOPS, "agent-stops.html")
        if is_recorded:
            tool.reply("console", "--tab", tab)
        elif not case.check("control: the page goes on before", not stands_still(case)):
            return
        case.desktop.key("i", "cmd+alt")
        time.sleep(4)
        case.look("developer-tools")
        case.check("the page stops with the Developer Tools open", stands_still(case))
    return action


def recording_ends(case: Case) -> None:
    tool, tab = open_tab(case)
    first = tool.ask("console", "--tab", tab)
    case.check("control: nothing is missing in the first recording", not first.get("isIncomplete"), first)
    time.sleep(IDLE_SECONDS + 10)
    tool.value(tab, "console.log('nobody-listens')")
    second = tool.ask("console", "--tab", tab, "--after", first["next"])
    case.check("after five minutes a new recording says that something is missing", second.get("isIncomplete"), second)
    case.check("nothing from before it comes as new", not second["messages"], second)
    every = tool.messages(tab)
    case.check("what was written in between can still be read", "nobody-listens" in every, every)


def private_window(case: Case) -> None:
    tool, _ = open_tab(case)
    window = open_private_page(case)
    case.look("private")
    listed = tool.ask("tab", "list")
    case.check("control: the ordinary tab is listed", any(PAGE in tab["url"] for tab in listed), listed)
    case.check("the private tab is not listed", not any(PRIVATE in tab["url"] for tab in listed), listed)
    ids = {node["identifier"].removeprefix(ROW) for node in rows(case.browser)} - {tab["id"] for tab in listed}
    if not ids:
        raise BrowserError("The sidebar shows no row for the private tab")
    for words in (("eval", "1 + 1"), ("console",), ("network",)):
        codes = [tool.reply(words[0], "--tab", tab, *words[1:]).get("error", {}).get("code") for tab in ids]
        case.check(f"{words[0]} does not know the private tab", set(codes) == {"tabNotFound"}, codes)
    close_private_window(case, window)


def run(browser: Browser, evidence: Evidence) -> None:
    if not AgentTool(browser).path.is_file():
        evidence.not_tested("agent page tools", "AI agents can use a page", "this build has no AI control")
        return
    browser.hidden_settings = (SETTING,)
    browser.site.RequestHandlerClass = AgentHandler
    try:
        run_cases(browser, evidence, {f"agent, {name}": with_new_profile(action) for name, action in {
            "scripts": scripts,
            "console": console,
            "waiting for a message": waiting,
            "network": network,
            "several agents": several_agents,
            "a slow script": slow_script,
            "a busy page": busy_page,
            "a tab changes its window": moved_tab,
            "a page with debugger": debugger_and_agents,
            "debugger and the Developer Tools": debugger_and_developer_tools(is_recorded=False),
            "debugger and the Developer Tools, recorded": debugger_and_developer_tools(is_recorded=True),
            "private window": private_window,
            "the recording ends": recording_ends,
        }.items()})
    finally:
        browser.site.RequestHandlerClass = Handler
