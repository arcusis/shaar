# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The command line tool in the app, used as an AI agent uses it."""

from __future__ import annotations

import json
import subprocess

from browser import Browser, BrowserError
from desktop import wait_until
from evidence import Evidence


SETTING = "AIControlIsOn"
LONGEST_ANSWER = 90  # Seconds. The engine waits 35 for a promise.


class AgentTool:
    def __init__(self, browser: Browser, agent: str = "first agent"):
        self.path, self.agent = browser.app / "Contents/MacOS/shaar", agent

    def is_in_app(self, evidence: Evidence, scenario: str) -> bool:
        """The first check of a scenario. 0.3.4 has no tool, so it fails there and nothing else runs."""
        return evidence.check(scenario, "the app contains the tool shaar", self.path.is_file())

    def reply(self, *words: object) -> dict:
        """The whole answer: a "result" or an "error"."""
        done = subprocess.run([self.path, *map(str, words), "--json", "--agent", self.agent],
                              capture_output=True, text=True, timeout=LONGEST_ANSWER)
        try:
            return json.loads(done.stdout)
        except ValueError:
            raise BrowserError(f"shaar {words[0]} gave no JSON: {done.stdout[:300]} {done.stderr[:300]}") from None

    def ask(self, *words: object) -> dict | list:
        reply = self.reply(*words)
        if "error" in reply:
            raise BrowserError(f"shaar {words[0]}: {reply['error']}")
        return reply["result"]

    def tab(self, page: str) -> str:
        """The id of the tab with this test page."""
        found = wait_until(lambda: next((tab["id"] for tab in self.ask("tab", "list")
                                         if f"name={page}" in tab["url"]
                                         or tab.get("title") == f"Page {page}"), None), 10, 0.5)
        if not found:
            raise BrowserError(f"shaar tab list has no tab with {page}")
        return found

    def value(self, tab: str, script: str) -> object:
        return self.ask("eval", "--tab", tab, script).get("value")

    def messages(self, tab: str, *options: object) -> list[str]:
        return [row["text"] for row in self.ask("console", "--tab", tab, *options)["messages"]]
