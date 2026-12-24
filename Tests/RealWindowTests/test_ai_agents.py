# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The parts of the "AI Agents" scenario that need no window: its stand-ins, comparisons and reading of the guide."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))

from browser import BrowserError  # noqa: E402
from scenarios import ai_agents  # noqa: E402

# Answers as the tool does. "silent" says nothing, and "refuses" cannot read the page.
SERVER = """
import json, sys
kind, page = sys.argv[1], ""
def answer(message):
    global page
    if message["method"] == "tools/list":
        return {"tools": [{"name": name} for name in ("shaar_tab_list", "shaar_tab_open", "shaar_text")]}
    if message["method"] != "tools/call":
        return {}
    name, given = message["params"]["name"], message["params"]["arguments"]
    if name == "shaar_tab_open":
        page = given["url"].partition("name=")[2]
    if name == "shaar_text":
        return {"content": [{"type": "text", "text": "Page " + page}], "isError": kind == "refuses"}
    lines = [json.dumps({"id": "T" + tab, "url": "http://127.0.0.1/?name=" + tab}) for tab in ("heron", "ibis", page)]
    return {"content": [{"type": "text", "text": "\\n".join(lines)}]}
for line in sys.stdin:
    message = json.loads(line)
    if "id" in message and kind != "silent":
        print(json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": answer(message)}), flush=True)
"""
TOOL = "/Applications/Shaar.app/Contents/MacOS/shaar"
HELP = """Usage: shaar <command>

  tab list          Lists the tabs
  click             Clicks an element
  help [<command>]  Shows this
"""
OFF = "notRunning: Shaar does not run, or AI control is off. The user can turn it on in Settings > AI Agents.\n"


class StandIns(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.programs = ai_agents.Programs(Path(folder.name).resolve())
        self.before = self.programs.contents()

    def start(self, name: str, *arguments: str) -> int:
        command = [self.programs.commands / name, "mcp", *arguments]
        return subprocess.run(command, env=os.environ | self.programs.environment(), capture_output=True).returncode

    def test_claude_adds_once_and_removes_once(self) -> None:
        add, remove = ("add", "--scope", "user", "shaar", "--", TOOL, "mcp"), ("remove", "--scope", "user", "shaar")
        self.assertEqual([self.start("claude", *words) for words in (remove, add, add)], [1, 0, 1])
        expected = ai_agents.with_claude(self.before, TOOL)
        # The rule comes from Shaar and not from the program.
        self.assertEqual(list(ai_agents.difference(expected, self.programs.contents())), ["dotfiles/claude.json"])
        self.assertEqual(self.start("claude", *remove), 0)
        self.assertEqual(self.programs.contents(), self.before)

    def test_codex_replaces_its_entry_and_takes_only_that_one_out(self) -> None:
        add = ("add", "shaar", "--", TOOL, "mcp")
        self.assertEqual([self.start("codex", *add), self.start("codex", *add)], [0, 0])
        text = (self.programs.codex / "config.toml").read_text(encoding="utf-8")
        self.assertEqual(text, ai_agents.CODEX_SETTINGS
                         + f'\n[mcp_servers.shaar]\ncommand = "{TOOL}"\nargs = ["mcp"]\n')
        self.assertEqual(self.start("codex", "remove", "shaar"), 0)
        self.assertEqual(self.programs.contents(), self.before)

    def test_the_command_is_read_from_the_settings_of_each_program(self) -> None:
        self.start("claude", "add", "--scope", "user", "shaar", "--", TOOL, "mcp")
        self.start("codex", "add", "shaar", "--", TOOL, "mcp")
        for server in (ai_agents.server_of_claude, ai_agents.server_of_codex):
            self.assertEqual(server(self.programs), {"command": TOOL, "args": ["mcp"]})

    def test_a_lost_link_or_right_or_comment_is_seen(self) -> None:
        settings, rules = self.programs.claude / "settings.json", self.programs.home / "dotfiles/claude.json"
        rules.chmod(0o600)
        self.assertIn("dotfiles/claude.json", ai_agents.difference(self.before, self.programs.contents()))
        rules.chmod(0o640)
        copy = rules.with_name("copy.json")
        copy.write_text(ai_agents.CLAUDE_RULES, encoding="utf-8")
        settings.unlink()
        settings.symlink_to(copy)
        self.assertIn(".claude/settings.json", ai_agents.difference(self.before, self.programs.contents()))
        copy.unlink()
        settings.unlink()
        settings.write_text(ai_agents.CLAUDE_RULES, encoding="utf-8")
        self.assertEqual(list(ai_agents.difference(self.before, self.programs.contents())), [".claude/settings.json"])
        codex = self.programs.codex / "config.toml"
        codex.write_text(ai_agents.CODEX_SETTINGS.replace("  # stays", ""), encoding="utf-8")
        self.assertIn(".codex/config.toml", ai_agents.difference(self.before, self.programs.contents()))


class Files(unittest.TestCase):
    """What the switch writes, done here by the stand-ins."""

    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.programs = ai_agents.Programs(Path(folder.name).resolve())
        self.before = self.programs.contents()
        self.case = mock.Mock(**{"check.side_effect": lambda name, passed, detail: passed})

    def test_the_skill_does_not_count_and_a_changed_file_does(self) -> None:
        link = self.programs.home / ai_agents.SKILL_LINK
        link.parent.mkdir()
        link.symlink_to(self.programs.home)
        self.assertTrue(ai_agents.check_files(self.case, "", self.before, self.programs))
        both = ai_agents.expected(self.before, TOOL, "claude", "codex")
        self.assertFalse(ai_agents.check_files(self.case, "", both, self.programs))
        self.assertEqual(set(ai_agents.difference(self.before, both)),
                         {".claude/.claude.json", "dotfiles/claude.json", ".codex/config.toml"})

    def test_the_skill_has_to_name_this_copy(self) -> None:
        self.case.browser.app = Path("/Applications/Shaar.app")
        skill = self.programs.home / "SKILL.md"
        with mock.patch.object(ai_agents, "SKILL", skill):
            for text, there, expected in ((None, False, True), (None, True, False), (TOOL, True, True),
                                          ("/an/older/shaar", True, False), (TOOL, False, False)):
                if text:
                    skill.write_text(text, encoding="utf-8")
                ai_agents.check_skill(self.case, "", there)
                self.assertEqual(self.case.check.call_args.args[1], expected, (text, there))


class Answers(unittest.TestCase):
    def test_off_needs_the_sentence_and_no_tab(self) -> None:
        off = {"code": 3, "answer": "", "problem": OFF}
        self.assertTrue(ai_agents.says_that_it_is_off(off))
        for change in ({"code": 0}, {"answer": "Page heron"}, {"problem": "Error 61"},
                       {"problem": "AI control is off."}, {"problem": OFF + "more\n"}):
            self.assertFalse(ai_agents.says_that_it_is_off(off | change), change)

    def test_on_needs_every_tab(self) -> None:
        both = "\n".join(f"Page {name}" for name in ai_agents.NAMES)
        self.assertTrue(ai_agents.lists_the_tabs({"code": 0, "answer": both, "problem": ""}))
        self.assertFalse(ai_agents.lists_the_tabs({"code": 0, "answer": "Page heron", "problem": ""}))
        self.assertFalse(ai_agents.lists_the_tabs({"code": 1, "answer": both, "problem": ""}))


    def test_who_waits_has_to_be_told_that_it_went_off(self) -> None:
        for problem, expected in (("switchedOff: The user switched AI control off.\n", True),
                                  ("notRunning: Shaar closed the connection.\n", False)):
            case, told = mock.Mock(), {"code": 3, "answer": "", "problem": problem}
            with self.subTest(problem), mock.patch.object(ai_agents, "ask", return_value=told), \
                    mock.patch.object(ai_agents, "press") as press, mock.patch("time.sleep"):
                ai_agents.switch_off_while_waiting(case, "T")
                press.assert_called_once()
                self.assertEqual(case.check.call_args.args[1], expected)


class ConnectedProgram(unittest.TestCase):
    def use(self, kind: str) -> list[bool]:
        case = mock.Mock(**{"site.origin": "http://127.0.0.1",
                            "check.side_effect": lambda name, passed, detail: passed})
        entry = {"command": sys.executable, "args": ["-c", SERVER, kind]}
        ai_agents.use_connected(case, "Claude Code", entry, dict(os.environ))
        return [bool(call.args[1]) for call in case.check.call_args_list]

    def test_a_server_that_works_passes_every_check(self) -> None:
        self.assertEqual(self.use("works"), [True] * 4)

    def test_an_error_of_a_tool_stops_the_case(self) -> None:
        with self.assertRaisesRegex(BrowserError, "shaar_text: Page opened-by-claude"):
            self.use("refuses")

    def test_a_server_that_says_nothing_is_ended(self) -> None:
        with mock.patch.object(ai_agents, "CALL_LIMIT", 0.5), \
                self.assertRaisesRegex(BrowserError, "no answer to initialize"):
            self.use("silent")

    def test_a_command_that_is_not_there_stops_the_case(self) -> None:
        with self.assertRaisesRegex(BrowserError, "does not start"):
            ai_agents.Server({"command": "/nowhere/shaar", "args": ["mcp"]}, {}, "Codex")


class Guide(unittest.TestCase):
    def unknown(self, guide: str) -> list[str]:
        known = ai_agents.commands_of_help(HELP)
        return ai_agents.unknown_in_guide(guide, known, lambda name: {"click": "--tab <id>\n"}.get(name, ""))

    def test_help_gives_the_commands(self) -> None:
        self.assertEqual(ai_agents.commands_of_help(HELP), {"tab list", "click"})

    def test_what_is_there_is_accepted(self) -> None:
        self.assertEqual(self.unknown("```sh\nshaar click --tab T e5  # one\n```\nAlso `shaar_tab_list`, `click`, "
                                      "`--json`, `shaar help` and `shaar help click`."), [])

    def test_what_is_missing_is_named(self) -> None:
        self.assertEqual(self.unknown("```sh\nshaar click --hard T\nshaar fly\n```\nAlso `shaar_tab_close`."),
                         ["click --hard", "fly", "tab close"])


if __name__ == "__main__":
    unittest.main()
