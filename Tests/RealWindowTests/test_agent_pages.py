# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The scenario for reading pages and acting on them tells a good answer from a bad one."""

from __future__ import annotations

from pathlib import Path
import struct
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
from scenarios import agent_pages as scenario
import steps


OUTLINE = '- text "Send letter first"\n- button "Send letter" [e1]\n  - textbox "Mail" [e12] value="old"'


class AgentPagesTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.enterContext(mock.patch("time.sleep"))
        app = mock.Mock(desktop=fake_desktop(), pid=7)
        self.case = steps.Case(app, evidence.Evidence(Path(directory.name)), "case")
        self.case.look = mock.Mock()
        self.case.site.events.return_value = []
        self.tool = mock.Mock(spec=AgentTool)
        self.tool.ask.return_value = {"snapshot": OUTLINE}
        self.page = scenario.Page(self.case, self.tool, "T")

    def results(self):
        return {item.name: item.status for item in self.case.evidence.checks}

    def test_hidden_page_waits_for_both_frames_before_reading(self):
        self.tool.ask.side_effect = [{"id": "T"}, {}]
        self.tool.value.side_effect = [False, True]
        with mock.patch.object(scenario, "AgentTool", return_value=self.tool):
            page = scenario.hidden_page(self.case)
        self.assertIsInstance(page, scenario.IsolatedPage)
        self.tool.ask.assert_called_with("wait", "--tab", "T", "--load")
        self.assertEqual(self.tool.value.call_count, 2)
        self.assertIn("window.sameBox && window.foreignBox", self.tool.value.call_args.args[1])

    def test_missing_state_stops_only_this_case(self):
        self.case.site.state.return_value = None
        with self.assertRaisesRegex(BrowserError, "No state report"):
            self.page.state()
        self.tool.value.return_value = None
        with self.assertRaisesRegex(BrowserError, "No measurements"):
            scenario.IsolatedPage(self.case, self.tool, "T").state()

    def test_isolated_frame_click_must_be_new_and_trusted(self):
        page = scenario.IsolatedPage(self.case, self.tool, "T")
        for trusted in (True, False):
            self.tool.value.side_effect = [7, {"data": {"target": "inner", "trusted": trusted}}]
            self.assertEqual(page.arrives("inner", "--ref", "e8", page="curlew-same"), trusted)
            script = self.tool.value.call_args.args[1]
            self.assertIn("slice(7)", script)
            self.assertIn('e.frame === "same"', script)
        self.case.site.wait.assert_not_called()

    def test_it_finds_the_ref_of_an_element(self):
        self.assertEqual((self.page.ref("Send letter"), self.page.ref("Mail")), ("e1", "e12"))
        with self.assertRaisesRegex(BrowserError, "no 'Basket'"):
            self.page.ref("Basket")

    def test_a_click_counts_only_on_its_element(self):
        for seen, expected in ((None, False), ({"target": "send", "trusted": True}, True),
                               ({"target": "notice", "trusted": True}, False),
                               ({"target": "send", "trusted": False}, False)):
            with self.subTest(seen=seen):
                self.case.site.wait.return_value = seen and {"data": seen}
                self.assertEqual(self.page.arrives("send", "--ref", "e1"), expected)

    def test_a_frame_must_be_cross_origin_and_receive_a_trusted_click(self):
        frame = {"x": 40, "y": 80, "width": 300, "height": 70}
        button = {"x": 10, "y": 20, "width": 60, "height": 30}
        for cross_origin, trusted in ((False, True), (True, False), (True, True)):
            with self.subTest(cross_origin=cross_origin, trusted=trusted):
                self.case.evidence.checks.clear()
                self.case.site.state.side_effect = [{"boxes": {"foreign": frame}}, {"boxes": {"inner": button}}]
                self.case.site.wait.return_value = {"data": {"target": "inner", "trusted": trusted}}
                self.tool.value.return_value = cross_origin
                scenario.foreign_frame(self.case, self.page)
                self.assertEqual(all(status == "pass" for status in self.results().values()), cross_origin and trusted)
                if cross_origin:
                    self.tool.ask.assert_called_with("click", "--tab", "T", "--point", "84,119")
                else:
                    self.tool.ask.assert_not_called()

    def test_a_covered_button_must_not_be_pressed(self):
        name = "a covered button is not pressed, and the answer says what lies there"
        good = {"code": "notVisible", "message": 'This lies over the element: div "We use cookies"'}
        self.case.site.wait.return_value = None
        for error, expected in ((good, "pass"), ({}, "fail")):
            with self.subTest(error=error), mock.patch.object(self.page, "ref", return_value="e1"):
                self.case.evidence.checks.clear()
                self.tool.reply.return_value = {"error": error} if error else {"result": {"done": True}}
                scenario.clicks(self.case, self.page)
                self.assertEqual(self.results()[name], expected)

    def test_a_button_that_is_not_under_the_bar_proves_nothing(self):
        self.case.site.wait.return_value = None
        self.tool.reply.return_value = {}
        with (mock.patch.object(scenario, "shown_page", return_value=self.page),
              mock.patch.object(self.page, "ref", return_value="e1")):
            for top, expected in ((20, "pass"), (300, "fail")):
                with self.subTest(top=top):
                    self.case.evidence.checks.clear()
                    self.case.site.state.return_value = {"boxes": {"below": {"y": top}, "bar": {"height": 80}}}
                    scenario.bars(self.case)
                    self.assertEqual(self.results()["control: the button is under the bar"], expected)
                    self.assertEqual("a button under a bar at the top is hit" in self.results(), expected == "pass")

    def test_a_file_behind_a_link_has_to_arrive_as_itself(self):
        for resolved, wrong in ((True, set()), (False, {"a file behind a link goes there too"})):
            with self.subTest(resolved=resolved), tempfile.TemporaryDirectory() as home, \
                    mock.patch.object(scenario.Path, "home", return_value=Path(home)), \
                    mock.patch.object(self.page, "ref", return_value="e1"):
                self.case.evidence.checks.clear()
                names = []

                def upload(*words):
                    place = Path(words[-1])
                    names.append((place.resolve(strict=True) if resolved else place).name)

                self.tool.ask.side_effect = upload
                self.case.site.wait.side_effect = lambda *_, **__: {"data": {"names": names[-1:]}}
                scenario.uploading(self.case, self.page)
                self.assertEqual(len(names), 2)
                self.assertEqual({item.name for item in self.case.evidence.checks if item.status != "pass"}, wrong)
                self.assertEqual(list(Path(home).iterdir()), [])

    def test_a_pointer_counts_only_in_the_colour_of_its_agent(self):
        blue = [scenario.SECOND_POINTER] * 2
        self.case.desktop.pixels.return_value = blue
        self.assertFalse(scenario.has_pointer(self.case, Path("a.png"), (10, 20)))
        self.assertTrue(scenario.has_pointer(self.case, Path("a.png"), (10, 20), scenario.SECOND_POINTER))
        self.case.desktop.pixels.return_value = [scenario.SECOND_POINTER, (214, 226, 240)]
        self.assertFalse(scenario.has_pointer(self.case, Path("a.png"), (10, 20), scenario.SECOND_POINTER))

    def test_the_pointer_on_a_larger_page_is_looked_for_where_the_button_is(self):
        self.case.browser.origin.return_value = (200, 70)
        self.case.browser.window.return_value = {"frame": {"x": 0, "y": 0, "width": 1000, "height": 700}}
        button = {"send": {"x": 10, "y": 20, "width": 40, "height": 20}}
        self.case.site.state.side_effect = [{"innerWidth": 800}] + [{"innerWidth": 400, "boxes": button}] * 3
        with (mock.patch.object(scenario, "shown_page", return_value=self.page), mock.patch.object(scenario, "clicks"),
              mock.patch.object(scenario, "has_pointer", return_value=True) as looked):
            scenario.zoomed(self.case)
        self.assertEqual(looked.call_args.args[2], [260, 130])

    def test_it_reads_the_size_of_a_picture(self):
        picture = b"\x89PNG\r\n\x1a\n" + struct.pack(">I", 13) + b"IHDR" + struct.pack(">II", 800, 600)
        with tempfile.NamedTemporaryFile(suffix=".png") as file:
            file.write(picture)
            file.flush()
            self.assertEqual(scenario.picture_size({"path": file.name}), (800, 600))

    def test_a_slow_answer_to_an_alert_fails(self):
        name = "a click that opens an alert says so at once"
        self.case.site.wait.return_value = None
        self.tool.reply.return_value = {"error": {"code": "dialogOpen"}}
        with (mock.patch.object(scenario, "shown_page", return_value=self.page),
              mock.patch.object(self.page, "ref", return_value="e1")):
            for seconds, expected in ((1, "pass"), (15, "fail")):
                with self.subTest(seconds=seconds), mock.patch("time.monotonic", side_effect=[0, seconds, 0]):
                    self.case.evidence.checks.clear()
                    scenario.alert(self.case)
                    self.assertEqual(self.results()[name], expected)

    def test_only_the_first_check_runs_without_ai_control(self):
        scenario.run(mock.Mock(app=Path("/nowhere")), self.case.evidence)
        self.assertEqual([(item.key, item.status) for item in self.case.evidence.checks],
                         [("agent pages / the app contains the tool shaar", "fail")])


if __name__ == "__main__":
    unittest.main()
