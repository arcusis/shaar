# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The page "AI Agents" in Settings: its switch, which connects the programs (#4263), and the guide for agents (#3999).

0.3.4 has neither the page nor the tool, so the first check fails there and nothing else runs. The programs are
stand-ins from Tests/RealWindowTests/stand_ins with a folder of their own. No real program and no account is used,
and the settings of the runner's own programs must stay as they were. What the switch writes is then started as the
program would start it, and used over MCP.
"""

from __future__ import annotations

from collections.abc import Callable
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
import tempfile
import threading
import time
import tomllib

from agent_tool import AgentTool
from browser import Browser, BrowserError
from desktop import wait_until, without_isolates
from evidence import Evidence
from scenarios.session import choose_menu, close_settings, press, switch_state
from steps import Case, app_nodes, run_cases, use_language, wait_for_control, with_new_profile
from tabs import open_tabs, quit_app


STAND_INS = Path(__file__).resolve().parents[3] / "Tests/RealWindowTests/stand_ins"
SECTION, SWITCH = "settings.section.aiAgents", "settings.aiAgents.isOn"
PROGRAM = "settings.aiAgents.program."
NOT_LISTENING = "Agents cannot reach this copy of Shaar."
SETTINGS_ITEM = {"en": "Settings…", "he": "הגדרות…"}
ENGLISH = ("Let AI agents use Shaar", "AI programs", "Not connected", "Connect")
HEBREW = ("לאפשר לסוכני AI להשתמש ב-Shaar", "תוכנות AI", "לא מחוברת", "חיבור")
NAMES = ("heron", "ibis")
SWITCHED_OFF = 3  # The tool's exit code when nobody answers it, or when the switch goes off meanwhile.
SKILL = Path.home() / ".agents/skills/shaar/SKILL.md"  # The home folder of the app cannot be another one.
SKILL_LINK = ".claude/skills/shaar"
OF_THE_RUNNER = (".claude", ".claude.json", ".codex", ".cursor", ".gemini")

CLAUDE_RULES = """{
  // Rules of the user
  "permissions": {
    "allow": [
      "Bash(ls:*)"
    ],
    "deny": []
  },
  "model": "sonnet"
}
"""
CLAUDE_STATE = json.dumps({"theme": "dark", "mcpServers": {"notes": {"command": "notes", "args": []}}}, indent=2)
CODEX_SETTINGS = """# Settings of the user
model = "example"

[mcp_servers.notes]
command = "notes"  # stays
"""

CALL_LIMIT = 60  # Seconds.

Contents = dict[str, tuple[int, str]]


class Programs:
    """Stand-ins for two programs, with settings of a user in a home folder of their own."""

    def __init__(self, folder: Path):
        self.commands, self.home = folder / "bin", folder / "home"
        self.claude, self.codex = self.home / ".claude", self.home / ".codex"
        for place in (self.commands, self.claude, self.codex, self.home / "dotfiles"):
            place.mkdir(parents=True)
        for name in ("claude", "codex"):
            command = self.commands / name
            command.write_text(f"#!{sys.executable}\n{(STAND_INS / f'{name}.py').read_text(encoding='utf-8')}",
                               encoding="utf-8")
            command.chmod(0o755)
        rules = self.home / "dotfiles/claude.json"  # Some people keep their settings elsewhere, behind a link.
        rules.write_text(CLAUDE_RULES, encoding="utf-8")
        rules.chmod(0o640)
        (self.claude / "settings.json").symlink_to(rules)
        (self.claude / ".claude.json").write_text(CLAUDE_STATE, encoding="utf-8")
        (self.codex / "config.toml").write_text(CODEX_SETTINGS, encoding="utf-8")

    def environment(self) -> dict[str, str]:
        """What tells the app where the programs and their settings are."""
        return {"PATH": f"{self.commands}:/usr/bin:/bin", "CLAUDE_CONFIG_DIR": str(self.claude),
                "CODEX_HOME": str(self.codex)}

    def contents(self) -> Contents:
        """Every file of the home folder with its rights, and what is in it or where it leads."""
        return {str(path.relative_to(self.home)): (path.lstat().st_mode, os.readlink(path) if path.is_symlink()
                                                   else path.read_text(encoding="utf-8"))
                for path in sorted(self.home.rglob("*")) if path.is_symlink() or path.is_file()}


def with_claude(before: Contents, tool: str) -> Contents:
    """The settings after Connect: one server, one rule, and nothing else changed."""
    state = json.loads(CLAUDE_STATE)
    state["mcpServers"]["shaar"] = {"command": tool, "args": ["mcp"]}
    rules = CLAUDE_RULES.replace('      "Bash', '      "mcp__shaar__*",\n      "Bash')
    return changed(before, {".claude/.claude.json": json.dumps(state, indent=2), "dotfiles/claude.json": rules})


def with_codex(before: Contents, tool: str) -> Contents:
    entry = ("\n[mcp_servers.shaar]\ndefault_tools_approval_mode = \"approve\"\n"
             f"command = {json.dumps(tool)}\nargs = [\"mcp\"]\n")
    return changed(before, {".codex/config.toml": CODEX_SETTINGS + entry})


def changed(before: Contents, texts: dict[str, str]) -> Contents:
    return before | {name: (before[name][0], text) for name, text in texts.items()}


def difference(expected: Contents, found: Contents) -> dict:
    return {name: {"expected": expected.get(name), "found": found.get(name)}
            for name in sorted(expected.keys() | found.keys()) if expected.get(name) != found.get(name)}


def settings_of_the_runner() -> dict[str, int]:
    """When the settings of the real programs were changed last."""
    places = [Path.home() / name for name in OF_THE_RUNNER]
    return {str(path): path.lstat().st_mtime_ns for place in places if place.exists()
            for path in (place, *place.rglob("*"))}


# The tool

def tool_of(browser: Browser) -> Path:
    return browser.app / "Contents/MacOS/shaar"


def ask(browser: Browser, *arguments: str, environment: dict[str, str] | None = None) -> dict:
    done = subprocess.run([tool_of(browser), *arguments], capture_output=True, text=True, timeout=60,
                          env=os.environ | (environment or {}))
    return {"code": done.returncode, "answer": done.stdout, "problem": done.stderr}


def lists_the_tabs(told: dict) -> bool:
    return told["code"] == 0 and all(f"Page {name}" in told["answer"] for name in NAMES)


def says_that_it_is_off(told: dict) -> bool:
    """One sentence that says what is wrong and where to change it, and no tab of the user."""
    return (told["code"] == SWITCHED_OFF and not told["answer"] and len(told["problem"].splitlines()) == 1
            and "AI control is off" in told["problem"] and "Settings > AI Agents" in told["problem"])


# The connected program

def server_of_claude(programs: Programs) -> dict:
    return json.loads((programs.claude / ".claude.json").read_text(encoding="utf-8"))["mcpServers"]["shaar"]


def server_of_codex(programs: Programs) -> dict:
    return tomllib.loads((programs.codex / "config.toml").read_text(encoding="utf-8"))["mcp_servers"]["shaar"]


class Server:
    """The MCP server that the settings of a program name, started and spoken to as the program does it."""

    def __init__(self, entry: dict, environment: dict[str, str], agent: str):
        try:
            self.process = subprocess.Popen([entry["command"], *entry["args"]], text=True, stdin=subprocess.PIPE,
                                            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                            env=environment | entry.get("env", {}))
        except OSError as error:
            raise BrowserError(f"The command in the settings does not start: {error}") from None
        # A server that says nothing is ended, so that no answer is waited for without an end.
        self.limit = threading.Timer(CALL_LIMIT, self.process.kill)
        self.limit.start()
        self.asked = 0
        self.greeting = self.request("initialize", protocolVersion="2025-06-18", capabilities={},
                                     clientInfo={"name": agent, "version": "1"})
        self.send({"method": "notifications/initialized"})

    def __enter__(self) -> Server:
        return self

    def __exit__(self, *_: object) -> None:
        self.limit.cancel()
        self.process.stdin.close()
        try:
            self.process.wait(10)
        except subprocess.TimeoutExpired:
            self.process.kill()

    def send(self, message: dict) -> None:
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
        self.process.stdin.flush()

    def request(self, method: str, **parameters: object) -> dict:
        self.asked += 1
        try:
            self.send({"id": self.asked, "method": method, "params": parameters})
            answer = json.loads(self.process.stdout.readline())
        except (OSError, ValueError):
            raise BrowserError(f"The server gave no answer to {method}") from None
        if "result" not in answer:
            raise BrowserError(f"{method}: {answer.get('error')}")
        return answer["result"]

    def call(self, tool: str, **arguments: object) -> str:
        """The text that the model reads."""
        result = self.request("tools/call", name=tool, arguments=arguments)
        text = "".join(part.get("text", "") for part in result["content"])
        if result.get("isError"):
            raise BrowserError(f"{tool}: {text}")
        return text


def tab_with(listed: str, page: str) -> str | None:
    """The id of the tab with this page in the lines that shaar_tab_list gives."""
    tabs = [json.loads(line) for line in listed.splitlines()]
    return next((tab["id"] for tab in tabs if f"name={page}" in tab["url"]), None)


def use_connected(case: Case, title: str, entry: dict, environment: dict[str, str]) -> None:
    """Lists the tabs, opens one and reads its page, with nothing but what Connect wrote."""
    page = f"opened-by-{title.split()[0].lower()}"
    with Server(entry, environment, title) as server:
        tools = {tool["name"] for tool in server.request("tools/list")["tools"]}
        wanted = {"shaar_tab_list", "shaar_tab_open", "shaar_text"}
        case.check(f"{title}: the command in its settings starts and offers the tools", wanted <= tools,
                   {"command": [entry["command"], *entry["args"]], "missing": sorted(wanted - tools)})
        listed = server.call("shaar_tab_list")
        case.check(f"{title}: it lists the tabs of the user", all(tab_with(listed, name) for name in NAMES), listed)
        started = time.monotonic()
        server.call("shaar_tab_open", url=f"{case.site.origin}/titled.html?name={page}")
        loaded = bool(case.site.wait(page, "load", since=started, timeout=15))
        opened = tab_with(server.call("shaar_tab_list"), page)
        if case.check(f"{title}: it opens a tab", loaded and opened, {"loaded": loaded, "tab": opened}):
            text = server.call("shaar_text", tab=opened)
            case.check(f"{title}: it reads the page", f"Page {page}" in text, text)


# The guide

def commands_of_help(text: str) -> set[str]:
    return set(re.findall(r"^  (\w[\w ]*?)  +\S", text, re.MULTILINE))


def commands_of_guide(text: str) -> list[list[str]]:
    """The words of every command that the guide shows, in its examples and between its sentences."""
    examples = re.findall(r"^shaar .+$", text, re.MULTILINE)
    named = [code for code in re.findall(r"(?<!`)`([^`\n]+)`", text) if not code.startswith("--")]
    named = [code.replace("_", " ") if code.startswith("shaar_") else code for code in named]
    return [shlex.split(code.removeprefix("shaar "), comments=True) for code in (*examples, *named)]


def unknown_in_guide(guide: str, known: set[str], options: Callable[[str], str]) -> list[str]:
    """What the guide names and the tool does not: a command, or an option of one."""
    unknown = []
    for words in commands_of_guide(guide):
        if words[0] == "help":
            words = words[1:]
        name = next((name for name in sorted(known, key=len, reverse=True)
                     if words[:len(name.split())] == name.split()), None)
        if words and not name:
            unknown.append(" ".join(words))
        flags = [word for word in words if word.startswith("--")]
        unknown += [f"{name} {flag}" for flag in flags if name and flag not in options(name).split()]
    return unknown


# The page

def start(case: Case, programs: Programs, language: str = "en") -> None:
    """Starts the app again, so that it gets the places of the stand-ins."""
    quit_app(case)
    use_language(case.browser, language)
    places = [part for name, value in programs.environment().items() for part in ("--env", f"{name}={value}")]
    case.browser.launch(lambda: subprocess.run(["open", "-a", case.browser.app, *places], check=True))


def open_page(case: Case, language: str = "en") -> None:
    choose_menu(case.browser, case.browser.info["CFBundleName"], SETTINGS_ITEM[language])
    press(case.browser, SECTION)
    wait_for_control(case, SWITCH)


def page_texts(case: Case) -> set[str]:
    return {without_isolates(str(node[key])) for node in app_nodes(case) for key in ("title", "label", "value")
            if node.get(key)}


def check_switch(case: Case, shot: str, on: bool) -> None:
    expected = lists_the_tabs if on else says_that_it_is_off
    drawn = switch_state(case, SWITCH, shot)
    case.check(f"{shot}: the switch is drawn {'on' if on else 'off'}", drawn == on)
    told: dict = {}

    def answers() -> bool:
        told.update(ask(case.browser, "tab", "list"))
        return expected(told)

    case.check(f"{shot}: shaar tab list {'gives the tabs' if on else 'says that AI control is off'}",
               wait_until(answers, 8, 0.5), told)


def switch_off_while_waiting(case: Case, tab: str) -> None:
    with ThreadPoolExecutor() as pool:
        waiting = pool.submit(ask, case.browser, "console", "--tab", tab, "--contains", "never written",
                              "--wait", "30000")
        time.sleep(2)  # It waits before the switch goes off.
        press(case.browser, SWITCH, "AXCheckBox", "AXSwitch")
        told = waiting.result()
    case.check("who waits is told that the user switched AI control off",
               told["code"] == SWITCHED_OFF and told["problem"].startswith("switchedOff:"), told)


def the_switch(case: Case, programs: Programs) -> None:
    start(case, programs)
    open_tabs(case, NAMES)
    open_page(case)
    check_switch(case, "off at first", False)
    press(case.browser, SWITCH, "AXCheckBox", "AXSwitch")
    check_switch(case, "on", True)
    warned = [text for text in page_texts(case) if text.startswith(NOT_LISTENING)]
    case.check("the page does not warn that agents cannot reach Shaar", not warned, warned)
    switch_off_while_waiting(case, AgentTool(case.browser).tab(NAMES[0]))
    check_switch(case, "off again", False)
    close_settings(case.browser)


# Title, settings after Connect, and the server that they name.
CONNECTED = {"claude": ("Claude Code", with_claude, server_of_claude),
             "codex": ("Codex", with_codex, server_of_codex)}


def button_says(case: Case, program: str, text: str) -> bool:
    def shown() -> bool:
        button = case.browser.element(PROGRAM + program) or {}
        return text in (button.get("title"), button.get("label"))

    return bool(wait_until(shown, 40, 0.5))


def expected(before: Contents, tool: str, *connected: str) -> Contents:
    """The settings when the switch has connected these programs."""
    for name in connected:
        before = CONNECTED[name][1](before, tool)
    return before


def check_files(case: Case, name: str, wanted: Contents, programs: Programs) -> bool:
    found = programs.contents()
    found.pop(SKILL_LINK, None)  # The skill has a check of its own.
    different = difference(wanted, found)
    return case.check(name, not different, different)


def check_skill(case: Case, name: str, there: bool) -> None:
    text = SKILL.read_text(encoding="utf-8") if SKILL.is_file() else ""
    case.check(name, (str(tool_of(case.browser)) in text) == there, text or "no file")


def check_connected(case: Case, programs: Programs, program: str) -> None:
    """The page and the tool say so, and the program can use Shaar with nothing but its settings."""
    title, _, server = CONNECTED[program]
    done = button_says(case, program, "Disconnect")
    case.check(f"{title}: the switch connects it, and the page says so",
               done and f"{title} is connected. Start it again, then it knows Shaar." in page_texts(case))
    listed = ask(case.browser, "setup", environment=programs.environment())
    case.check(f"{title}: shaar setup says the same", f"{program}: connected" in listed["answer"].splitlines(), listed)
    if done:
        use_connected(case, title, server(programs), os.environ | programs.environment())


def the_programs(case: Case, programs: Programs) -> None:
    """One switch connects everything. A program that the user disconnects stays so, also after a new start."""
    real, before, tool = settings_of_the_runner(), programs.contents(), str(tool_of(case.browser))
    start(case, programs)
    open_tabs(case, NAMES)
    open_page(case)
    press(case.browser, SWITCH, "AXCheckBox", "AXSwitch")
    for program in CONNECTED:
        check_connected(case, programs, program)
    case.look("switched-on")
    check_files(case, "the switch adds the entries of Shaar and changes nothing else",
                expected(before, tool, *CONNECTED), programs)
    check_skill(case, "the switch installs the skill", there=True)

    press(case.browser, PROGRAM + "claude")
    undone = button_says(case, "claude", "Connect")
    only_codex = expected(before, tool, "codex")
    check_files(case, "Claude Code: after Disconnect its files are as they were before", only_codex, programs)
    close_settings(case.browser)
    start(case, programs)
    open_page(case)
    case.check("Claude Code: it stays disconnected when Shaar starts again",
               undone and button_says(case, "claude", "Connect"))
    check_files(case, "a new start of Shaar changes no settings", only_codex, programs)

    press(case.browser, SWITCH, "AXCheckBox", "AXSwitch")
    case.check("Codex: the switch disconnects it", button_says(case, "codex", "Connect"))
    case.look("switched-off")
    check_files(case, "after the switch goes off every file is as it was before", before, programs)
    check_skill(case, "the switch takes the skill away", there=False)
    close_settings(case.browser)
    case.check("the settings of the runner's own programs stay as they were", settings_of_the_runner() == real)


def the_guide(case: Case) -> None:
    guide, listed = ask(case.browser, "skills", "get"), ask(case.browser, "help")
    case.save("guide.json", {"guide": guide, "help": listed})
    known = commands_of_help(listed["answer"])
    named = commands_of_guide(guide["answer"])
    case.check("control: the help lists commands, and the guide names some", len(known) > 20 and len(named) > 10,
               {"help": len(known), "guide": len(named)})
    unknown = unknown_in_guide(guide["answer"], known, lambda name: ask(case.browser, "help", *name.split())["answer"])
    case.check("the tool has every command and option that the guide names", not unknown, unknown)


def in_hebrew(case: Case, programs: Programs) -> None:
    start(case, programs, "he")
    open_page(case, "he")
    case.look("hebrew-off")
    shown = page_texts(case)
    missing, english = [text for text in HEBREW if text not in shown], [text for text in ENGLISH if text in shown]
    case.check("the page is in Hebrew", not missing and not english, {"missing": missing, "in English": english})
    press(case.browser, SWITCH, "AXCheckBox", "AXSwitch")
    check = switch_state(case, SWITCH, "hebrew-on")
    case.check("a click turns the switch on", check)
    close_settings(case.browser)


def with_programs(action: Callable[[Case, Programs], None]) -> Callable[[Case], None]:
    def run_with(case: Case) -> None:
        with tempfile.TemporaryDirectory(prefix="shaar-ai-") as folder:
            action(case, Programs(Path(folder).resolve()))
    return with_new_profile(run_with)


def run(browser: Browser, evidence: Evidence) -> None:
    there = tool_of(browser).is_file()
    if not Case(browser, evidence, "AI Agents").check("the app contains the tool shaar", there):
        return
    run_cases(browser, evidence, {
        "AI Agents switch": with_programs(the_switch),
        "AI Agents programs": with_programs(the_programs),
        "AI Agents guide": the_guide,
        "AI Agents in Hebrew": with_programs(in_hebrew)})
