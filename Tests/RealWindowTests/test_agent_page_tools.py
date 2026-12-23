# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The scenario for the page tools of AI agents tells a good answer from a bad one."""

from __future__ import annotations

import base64
import http.client
from pathlib import Path
import socket
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from agent_tool import AgentTool
from browser import BrowserError
import evidence
from fake_desktop import fake_desktop
from scenarios import agent_page_tools as scenario
import site_server
import steps


class AgentSiteTests(unittest.TestCase):
    def setUp(self):
        self.site = site_server.Site()
        self.addCleanup(self.site.server_close)
        self.addCleanup(self.site.shutdown)
        self.site.RequestHandlerClass = scenario.AgentHandler

    def ask(self, path):
        connection = http.client.HTTPConnection("127.0.0.1", self.site.server_port, timeout=5)
        self.addCleanup(connection.close)
        connection.request("GET", path)
        answer = connection.getresponse()
        return answer, answer.read()

    def test_each_address_ends_as_the_scenario_expects(self):
        answer, _ = self.ask("/agent-moved")
        self.assertEqual((answer.status, answer.getheader("Location")), (302, "/agent-arrived"))
        self.assertEqual(self.ask("/agent-arrived")[1], b"arrived")
        self.assertEqual(self.ask("/agent.html?name=heron")[1], (site_server.PAGES / "agent.html").read_bytes())
        with self.assertRaises(http.client.RemoteDisconnected):
            self.ask("/agent-broken")

    def test_the_socket_is_accepted_and_closed(self):
        nonce = base64.b64encode(b"the sample nonce")  # The example of the standard, with its answer.
        with socket.create_connection(("127.0.0.1", self.site.server_port), timeout=5) as connection:
            connection.sendall(b"GET /agent-socket HTTP/1.1\r\nHost: x\r\n"
                               b"Sec-WebSocket-Key: " + nonce + b"\r\n\r\n")
            with connection.makefile("rb") as stream:
                answer = stream.read()
        self.assertIn(b" 101 ", answer)
        self.assertIn(b"s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", answer)


class AgentToolTests(unittest.TestCase):
    def tool(self, answer):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        path = Path(directory.name) / "Contents/MacOS/shaar"
        path.parent.mkdir(parents=True)
        path.write_text(f"#!/bin/sh\ncat <<'END'\n{answer}\nEND\n", encoding="utf-8")
        path.chmod(0o755)
        return AgentTool(mock.Mock(app=Path(directory.name)))

    def test_it_reads_results_and_errors(self):
        self.assertEqual(self.tool('{"result":{"type":"number","value":2}}').value("t", "1 + 1"), 2)
        self.assertEqual(self.tool('{"result":[{"id":"T","url":"http://x/?name=heron"}]}').tab("heron"), "T")
        with self.assertRaisesRegex(BrowserError, "tabNotFound"):
            self.tool('{"error":{"code":"tabNotFound","message":"No"}}').ask("console", "--tab", "t")
        with self.assertRaisesRegex(BrowserError, "no JSON"):
            self.tool("Killed").reply("console")


class AgentCaseTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.enterContext(mock.patch("time.sleep"))
        app = mock.Mock(desktop=fake_desktop(), pid=7)
        self.case = steps.Case(app, evidence.Evidence(Path(directory.name)), "case")
        self.case.look = mock.Mock()
        self.tool = mock.Mock(spec=AgentTool)
        self.enterContext(mock.patch.object(scenario, "open_tab", return_value=(self.tool, "T")))

    def results(self):
        return {item.name: item.status for item in self.case.evidence.checks}

    def test_a_page_stands_still_when_it_reports_nothing(self):
        self.case.site.state.return_value = None
        self.assertTrue(scenario.stands_still(self.case))
        self.case.site.state.return_value = {"hidden": False}
        self.assertFalse(scenario.stands_still(self.case))

    def test_the_developer_tools_have_to_stop_the_page(self):
        for after, expected in ((None, "pass"), ({}, "fail")):
            with self.subTest(after=after):
                self.case.evidence.checks.clear()
                self.case.site.state.side_effect = [{}, after]
                scenario.debugger_and_developer_tools(is_recorded=False)(self.case)
                self.assertEqual(self.results()["the page stops with the Developer Tools open"], expected)

    def test_a_private_tab_that_answers_fails(self):
        self.tool.ask.return_value = [{"id": "T", "url": "http://x/?name=heron"}]
        shown = [{"identifier": scenario.ROW + "P"}]
        with (mock.patch.object(scenario, "open_private_page"), mock.patch.object(scenario, "close_private_window"),
              mock.patch.object(scenario, "rows", return_value=shown)):
            for reply, expected in (({"error": {"code": "tabNotFound"}}, "pass"), ({"result": {}}, "fail")):
                with self.subTest(expected=expected):
                    self.case.evidence.checks.clear()
                    self.tool.reply.return_value = reply
                    scenario.private_window(self.case)
                    self.assertEqual(self.results()["eval does not know the private tab"], expected)
                    self.assertEqual(self.tool.reply.call_args.args[:3], ("network", "--tab", "P"))

    def test_only_the_first_check_runs_without_ai_control(self):
        browser = mock.Mock(app=Path("/nowhere"))
        scenario.run(browser, self.case.evidence)
        self.assertEqual([(item.key, item.status) for item in self.case.evidence.checks],
                         [("agent page tools / the app contains the tool shaar", "fail")])


if __name__ == "__main__":
    unittest.main()
