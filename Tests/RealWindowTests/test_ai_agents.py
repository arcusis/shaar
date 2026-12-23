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

from scenarios import ai_agents  # noqa: E402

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
