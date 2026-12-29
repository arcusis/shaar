# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The scenario for the tabs of AI agents tells a good answer from a bad one."""

from __future__ import annotations

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from agent_tool import AgentTool
import evidence
from fake_desktop import fake_desktop
from scenarios import agent_tabs as scenario
import site_server
import steps


STOPPED = {"error": {"code": "stoppedByUser", "message": "The user took this tab back."}}


class AgentTabsTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.enterContext(mock.patch("time.sleep"))
        app = mock.Mock(desktop=fake_desktop(), pid=7)
        self.case = steps.Case(app, evidence.Evidence(Path(directory.name)), "case")
        self.case.look = mock.Mock()
        self.tool = mock.Mock(spec=AgentTool)
        self.enterContext(mock.patch.object(scenario, "two_tabs", return_value=(self.tool, "B", "F")))
        self.choose = self.enterContext(mock.patch.object(scenario, "choose_in_menu"))

    def results(self):
        return {item.name: item.status for item in self.case.evidence.checks}

    def test_the_colours_are_those_of_the_pages(self):
        for name, file in ((scenario.FRONT, "titled.html"), (scenario.BEHIND, "agent.html")):
            colour = "rgb({}, {}, {})".format(*scenario.COLOURS[name])
            self.assertIn(f"background: {colour}", (site_server.PAGES / file).read_text(encoding="utf-8"))

    def test_the_sign_names_the_agent(self):
        self.tool.agent = "first agent"
        for label, expected in (("Page behind, first agent is using this tab", True), ("Page behind", False)):
            with self.subTest(label=label), mock.patch.object(scenario, "row", return_value={"label": label}):
                self.assertEqual(scenario.has_sign(self.case, "behind"), expected)

    def test_stop_has_to_end_everything(self):
        for command, name in (("console", "waiting for the console"), ("wait", "waiting for a text")):
            with self.subTest(goes_on=command):
                self.case.evidence.checks.clear()
                self.tool.reply.side_effect = lambda first, *_: {"result": {}} if first == command else STOPPED
                scenario.check_stop(self.case, self.tool, "B")
                self.assertEqual(self.results()[f"Stop ends {name}"], "fail")
                self.assertEqual(self.results()["Stop ends a script"], "pass")
                self.choose.assert_called_with(self.case, scenario.BEHIND, scenario.STOP)

    def test_who_waits_for_a_closed_tab_has_to_be_told(self):
        gone = {"error": {"code": "tabNotFound"}}
        self.tool.reply.side_effect = lambda first, *_: {"result": {"messages": []}} if first == "console" else gone
        scenario.close_while_waiting(self.case, self.tool, "B")
        self.tool.ask.assert_called_once_with("tab", "close", "B")
        self.assertEqual(self.results(), {
            "who waits for the console is told that the tab has closed": "fail",
            "who waits for a text is told that the tab has closed": "pass", "nobody waits for a closed tab": "pass"})

    def test_a_page_in_the_macos_engine_has_to_be_refused_with_the_reason(self):
        def error(code, message):
            return {"error": {"code": code, "message": message}}

        reason = "This page runs in the macOS web engine, where AI control cannot read or use it."
        for reply, expected in ((error("unsupported", reason), "pass"), ({"result": {"value": 2}}, "fail"),
                                (error("timeout", reason), "fail"),
                                (error("unsupported", "Shaar cannot work on this kind of page."), "fail")):
            with self.subTest(reply=reply):
                self.case.evidence.checks.clear()
                self.tool.reply.return_value = reply
                scenario.check_cannot_use(self.case, self.tool, "B")
                self.assertEqual(set(self.results().values()), {expected})
        self.assertIn(mock.call("eval", "--tab", "B", "1 + 1"), self.tool.reply.mock_calls)

    def test_a_page_that_goes_on_as_if_in_front_fails(self):
        self.tool.value.return_value = ["visible", True]
        with mock.patch.object(scenario, "ENGINE_LETS_GO", 0):
            for hidden, expected in ((True, "pass"), (False, "fail")):
                with self.subTest(hidden=hidden):
                    self.case.evidence.checks.clear()
                    self.case.site.state.return_value = {"hidden": hidden}
                    scenario.lets_go(self.case)
                    self.assertEqual(self.results()["after Stop the page soon knows that it is behind"], expected)

    def test_a_window_that_comes_to_the_front_fails(self):
        self.case.browser.address_field_opens.return_value = True
        for order, expected in (([1, 2], "pass"), ([2, 1], "fail"), ([], "fail")):
            with self.subTest(order=order):
                self.case.evidence.checks.clear()
                self.case.browser.large_windows.return_value = [{"id": number} for number in order]
                scenario.check_window_in_use(self.case, 1, "it")
                self.assertEqual(self.results(), {"it does not come to the front": expected,
                                                  "it leaves the keyboard where it is": expected})

    def test_a_window_opened_during_fullscreen_has_to_wait_and_to_come(self):
        screen = {"x": 0, "y": 0, "width": 10, "height": 10}
        self.case.browser.window.return_value = {"id": 1, "frame": screen}
        self.case.browser.address_field_opens.return_value = True
        self.case.desktop.screen = mock.Mock(return_value=screen)
        waits = "a window that an agent opens during fullscreen does not come to the front"
        comes = "the new window is there after fullscreen"
        for during, after, size, wrong in (
                ([1], [1, 2], [10, 10], set()), ([1], [1], [10, 10], {comes}),
                ([1], [1, 2], [0, 0], {"the agent can use its page meanwhile"}),
                ([2], [1, 2], [10, 10], {waits, waits.replace("does not come to the front",
                                                              "leaves the keyboard where it is")})):
            with (self.subTest(during=during, after=after, size=size),
                  mock.patch.object(scenario, "check_still_in_front"),
                  mock.patch.object(scenario, "wait_until", side_effect=lambda condition, *_: condition())):
                self.case.evidence.checks.clear()
                self.tool.value.return_value = size
                self.case.browser.large_windows.side_effect = [
                    [{"id": number} for number in ids] for ids in (during, after, after)]
                scenario.fullscreen(self.case)
                self.assertEqual({name for name, status in self.results().items() if status != "pass"}, wrong)

    def test_the_menu_of_a_favorite_opens_on_its_tile(self):
        def button(x, y, width, height, **names):
            return {"role": "AXButton", "frame": {"x": x, "y": y, "width": width, "height": height}, **names}

        nodes = [button(84, 33, 28, 28, identifier=scenario.SIDEBAR_BUTTON),
                 button(363, 34, 330, 26, label="Current address: name=behind"),
                 button(300, 70, 90, 20, label="A button of the page"),
                 button(10, 67, 180, 46, label="Any name"),
                 button(9, 120, 85, 18, identifier=scenario.SPACE_HEADER),
                 button(10, 217, 180, 32, label="New tab")]
        self.case.browser.elements.return_value = nodes
        self.case.browser.element.side_effect = lambda name: next(
            (node for node in nodes if node.get("identifier") == name), None)
        self.tool.reply.return_value = STOPPED
        order = mock.Mock()
        for name, step in (("click", self.case.browser.click_control), ("wait", scenario.time.sleep),
                           ("ask", self.tool.reply)):
            order.attach_mock(step, name)
        scenario.favorite(self.case)
        self.case.desktop.right_click.assert_called_once_with(100, 90)
        self.assertEqual([step[0] for step in order.mock_calls[-3:]], ["click", "wait", "ask"])
        self.assertEqual(set(self.results().values()), {"pass"})
        nodes[3]["frame"]["y"] = 217
        self.assertIsNone(scenario.favorite_tile(self.case))

    def test_a_question_over_the_window_in_use_fails(self):
        self.tool.value.side_effect = lambda _, script: [10, 10] if "Rect" in script else 2
        self.tool.reply.return_value = {"error": {"code": "dialogOpen", "message": "Leave?"}}
        found = {"identifier": f"{scenario.ROW}B", "frame": {"x": 0, "y": 0, "width": 10, "height": 10}}
        with (mock.patch.object(scenario, "row", return_value=found),
              mock.patch.object(scenario, "check_still_in_front"),
              mock.patch.object(scenario, "sidebar_ids", return_value=set())):
            for covers, expected in ((None, "pass"), ({"title": "Leave"}, "fail")):
                with self.subTest(covers=covers):
                    self.case.evidence.checks.clear()
                    self.case.browser.element.side_effect = [covers, {"title": "Leave"}]
                    scenario.leaving(self.case)
                    results = self.results()
                    self.assertEqual(results.pop("the window in use shows no question"), expected)
                    self.assertEqual(set(results.values()), {"pass"})

    def close_window(self, action, elements, windows):
        self.case.evidence.checks.clear()
        self.tool.value.side_effect = lambda _, script: [10, 10] if "Rect" in script else 2
        self.case.browser.window.return_value = {"id": 1}
        self.case.browser.element.side_effect = elements
        self.case.browser.windows.side_effect = [[{"id": number} for number in ids] for ids in windows]
        with mock.patch.object(scenario, "wait_until", side_effect=lambda condition, *_: condition()):
            action(self.case)
        return self.results()

    def test_the_user_has_to_be_asked_before_the_window_closes(self):
        press = mock.Mock()
        action, question = scenario.user_closes_window(press), {"title": "Leave"}
        first, second = (f"the user who closes the window is asked, before {button}" for button in ("Cancel", "Leave"))
        good = {first: "pass", "the window stays": "pass", "the agent goes on in the page": "pass",
                second: "pass", "the window closes": "pass"}
        self.assertEqual(self.close_window(action, [question] * 2, [[1], []]), good)
        self.assertEqual(press.call_count, 2)
        clicked = [call.args[0] for call in self.case.browser.click_control.call_args_list]
        self.assertEqual(clicked, ["Cancel", "Leave"])
        self.assertEqual(self.close_window(action, [None], []), {first: "fail"})
        self.assertEqual(self.close_window(action, [question] * 2, [[], []]), good | {"the window stays": "fail"})
        self.assertEqual(self.close_window(action, [question] * 2, [[1], [1]]), good | {"the window closes": "fail"})

    def test_a_window_does_not_close_over_the_question_of_an_agent(self):
        self.tool.reply.return_value = {"error": {"code": "dialogOpen", "message": "Leave?"}}
        self.tool.ask.side_effect = lambda *words: [{"id": "B", "window": "W"}] if words[0] == "tab" else {}
        waits, stays, unseen = "the window waits for the agent", "the window stays", "the user sees no question"
        for covers, windows, wrong in ((None, [[1], [1]], set()), (None, [[], []], {waits, stays}),
                                       (None, [[1], []], {stays}), ({"title": "Leave"}, [[1], [1]], {unseen})):
            with self.subTest(wrong=wrong):
                results = self.close_window(scenario.agent_closes_window, [covers], windows)
                self.assertEqual({name for name, status in results.items() if status != "pass"}, wrong)
        self.tool.reply.assert_called_with("window", "close", "W")

    def test_a_file_window_in_front_fails(self):
        self.tool.value.return_value = [10, 10]
        for after, expected in (([1], "pass"), ([2, 1], "fail")):
            with self.subTest(after=after):
                self.case.evidence.checks.clear()
                self.case.browser.windows.side_effect = [[{"id": 1}], [{"id": number} for number in after]]
                scenario.file_window(self.case)
                self.assertEqual(list(self.results().values()), [expected])

    def test_two_tabs_that_wait_for_each_other_fail(self):
        self.tool.value.return_value = "done"
        for seconds, together, one_tab in (((4, 8), "pass", "pass"), ((8, 8), "fail", "pass"), ((4, 4), "pass", "fail")):
            with (self.subTest(seconds=seconds),
                  mock.patch.object(scenario.time, "monotonic", side_effect=[0, seconds[0], 0, seconds[1]])):
                self.case.evidence.checks.clear()
                scenario.at_the_same_time(self.case)
                self.assertEqual(self.results(), {"two tabs do not wait for each other": together,
                                                  "one tab does one thing after the other": one_tab})

    def test_only_the_first_check_runs_without_ai_control(self):
        scenario.run(mock.Mock(app=Path("/nowhere")), self.case.evidence)
        self.assertEqual([(item.key, item.status) for item in self.case.evidence.checks],
                         [("agent tabs / the app contains the tool shaar", "fail")])



class SleepableHostTests(unittest.TestCase):
    def test_sleepable_http_host_adds_and_removes_tagged_entry_on_ci(self):
        with tempfile.TemporaryDirectory() as directory:
            hosts = Path(directory) / "hosts"
            hosts.write_text("127.0.0.1 localhost\n", encoding="utf-8")
            calls = []

            def fake_run(cmd, **kwargs):
                calls.append((cmd, kwargs.get("input")))
                if cmd[:3] == ["sudo", "-n", "tee"] and "-a" in cmd:
                    hosts.write_text(hosts.read_text(encoding="utf-8") + kwargs["input"], encoding="utf-8")
                elif cmd[:3] == ["sudo", "-n", "tee"]:
                    hosts.write_text(kwargs["input"], encoding="utf-8")

            with (mock.patch.dict("os.environ", GITHUB_ACTIONS="true"),
                  mock.patch.object(scenario, "HOSTS_FILE", hosts),
                  mock.patch.object(scenario.subprocess, "run", side_effect=fake_run),
                  mock.patch.object(scenario.socket, "gethostbyname", return_value="127.0.0.1")):
                with scenario.sleepable_http_host() as host:
                    self.assertEqual(host, "sleep.example.com")
                    self.assertIn("127.0.0.1 sleep.example.com # shaar-real-window-sleep",
                                  hosts.read_text(encoding="utf-8"))
            self.assertEqual(hosts.read_text(encoding="utf-8"), "127.0.0.1 localhost\n")
            self.assertEqual(calls[0][0], ["sudo", "-n", "tee", "-a", str(hosts)])
            self.assertEqual(calls[2][0], ["sudo", "-n", "tee", str(hosts)])

    def test_sleepable_http_host_never_writes_hosts_outside_ci(self):
        with tempfile.TemporaryDirectory() as directory:
            hosts = Path(directory) / "hosts"
            hosts.write_text("127.0.0.1 localhost\n", encoding="utf-8")
            env = {k: v for k, v in scenario.os.environ.items() if k != "GITHUB_ACTIONS"}
            with (mock.patch.dict("os.environ", env, clear=True),
                  mock.patch.object(scenario, "HOSTS_FILE", hosts),
                  mock.patch.object(scenario.subprocess, "run") as run,
                  mock.patch.object(scenario.socket, "gethostbyname", return_value="93.184.216.34")):
                with self.assertRaises(scenario.BrowserError):
                    with scenario.sleepable_http_host():
                        pass
            run.assert_not_called()
            self.assertEqual(hosts.read_text(encoding="utf-8"), "127.0.0.1 localhost\n")

    def test_sleepable_http_host_leaves_existing_entry_untouched(self):
        with tempfile.TemporaryDirectory() as directory:
            hosts = Path(directory) / "hosts"
            hosts.write_text("127.0.0.1 localhost\n127.0.0.1 sleep.example.com\n", encoding="utf-8")
            with (mock.patch.dict("os.environ", GITHUB_ACTIONS="true"),
                  mock.patch.object(scenario, "HOSTS_FILE", hosts),
                  mock.patch.object(scenario.subprocess, "run") as run,
                  mock.patch.object(scenario.socket, "gethostbyname", return_value="127.0.0.1")):
                with scenario.sleepable_http_host() as host:
                    self.assertEqual(host, "sleep.example.com")
            run.assert_not_called()

    def test_sleeping_sets_host_before_launch_and_opens_agent_page(self):
        with tempfile.TemporaryDirectory() as directory:
            order = []
            app = mock.Mock(desktop=fake_desktop(), pid=7, info={"CFBundleIdentifier": "org.example.shaar"})
            app.site.server_port = 49168
            app.launch.side_effect = lambda: order.append("launch")
            case = steps.Case(app, evidence.Evidence(Path(directory)), "case")
            case.look = mock.Mock()
            tool = mock.Mock(spec=AgentTool)
            tool.tab.return_value = "tab-behind"
            tool.reply.return_value = {"result": {"value": 2}}
            labels = iter(["Page behind, Sleeping", "Page behind"])

            @scenario.contextlib.contextmanager
            def fake_host():
                order.append("host-enter")
                yield "sleep.example.com"
                order.append("host-exit")

            with (mock.patch.object(scenario, "quit_app"),
                  mock.patch.object(scenario.subprocess, "run"),
                  mock.patch.object(scenario, "sleepable_http_host", fake_host),
                  mock.patch.object(scenario, "open_settings", side_effect=lambda *_: order.append("open-settings")),
                  mock.patch.object(scenario, "require_secure_connections",
                                    side_effect=lambda _, req: order.append(("https-only", req))),
                  mock.patch.object(scenario, "close_settings", side_effect=lambda *_: order.append("close-settings")),
                  mock.patch.object(scenario, "AgentTool", return_value=tool),
                  mock.patch.object(scenario, "row", side_effect=lambda *_: {"label": next(labels)}),
                  mock.patch.object(scenario, "wait_until", side_effect=lambda ask, *_: ask()),
                  mock.patch.object(scenario, "check_still_in_front"),
                  mock.patch("time.sleep")):
                scenario.sleeping(case)

            self.assertEqual(order, ["host-enter", "launch", "open-settings", ("https-only", False),
                                     "close-settings", "host-exit"])
            app.enter_address.assert_called_once_with(
                "http://sleep.example.com:49168/agent.html?name=behind", "l")
            app.loaded_state.assert_called_once()
            self.assertEqual(app.loaded_state.call_args.args[0], "behind")
            app.open.assert_called_once_with("/titled.html?name=front", "front")
            tool.tab.assert_called_once_with("behind")
            self.assertEqual([item.status for item in case.evidence.checks], [evidence.PASS, evidence.PASS])

if __name__ == "__main__":
    unittest.main()
