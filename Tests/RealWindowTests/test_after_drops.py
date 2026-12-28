# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the cases about the moment after a drop in the other pane record, without an app."""

import json
from pathlib import Path
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from desktop import Desktop, DesktopError
from evidence import FAIL, NOT_TESTED, PASS, Evidence
from fake_desktop import fake_desktop
from scenarios import command_panel_clicks as clicks
from steps import Case


HEADING = 1000  # Added to the place of a pane, so that a click on its heading can be told from a drag.
PLACES = {"pane-one": 1, "pane-two": 2}


class FakeShaar:
    """Two panes and a panel. "waits" is a build that selects the pane only some time after the drop.

    macOS does not start the drags with the numbers in "lost".
    """

    def __init__(self, waits=False, lost=(), key_ms=100):
        self.waits, self.lost, self.key_ms, self.drags = waits, lost, key_ms, 0
        self.shown, self.selected, self.panel, self.reports = [], None, None, []

    def open_split_view(self, case, file, missing):
        self.shown += missing
        self.selected = self.shown[-1]

    def box(self, case, page, name):
        return {"x": PLACES[page] + (HEADING if name == "heading" else 0), "y": 0, "width": 0, "height": 0}

    def click(self, x, y):
        self.selected = next(page for page, place in PLACES.items() if place + HEADING == x)

    def drop(self, start):
        page, released = next(page for page, place in PLACES.items() if place == start[0]), time.monotonic()
        self.drags += 1
        if self.drags not in self.lost:
            self.reports += [(page, "dragstart", released), (page, "dropped", released + 0.02)]
        return page, released

    def drag_then_key(self, start, target, key, modifiers):
        page, released = self.drop(start)
        if not self.waits:
            self.selected = page
        if key == "w":
            self.shown.remove(self.selected)
            self.selected = self.shown[0]
        else:
            self.panel = f"http://127.0.0.1/panes.html?name={self.selected}"
        return {"released": released, "pressed": released + self.key_ms / 1000}

    def buttons(self, prefix):
        assert prefix == "sidebar-split-pane-"
        return [{"role": "AXButton", "label": f"Page {page}, pane {number}", "selected": self.selected == page}
                for number, page in enumerate(reversed(self.shown), 1)]

    def drag_and_watch(self, start, target, pid, *labels):
        page, released = self.drop(start)
        self.selected = page
        expected = f"Page {page}, pane {3 - PLACES[page]}"
        sample = {"answered": 1001 if self.waits else 250, "found": labels,
                  "selected": [expected] if expected in labels else []}
        return {"released": released, "samples": [sample]}

    def address(self, case):
        return f"http://127.0.0.1/panes.html?name={self.selected}"


class AfterDropsTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.enterContext(mock.patch.object(clicks.time, "sleep"))

    def run_case(self, scenario, shaar):
        site = mock.Mock()
        site.events = lambda page, event=None, since=0: [
            {"received": at} for sender, kind, at in shaar.reports
            if sender == page and event in (None, kind) and at >= since]
        site.wait = lambda page, event, since, timeout: page in shaar.shown or None
        desktop = fake_desktop(click=shaar.click, drag_then_key=shaar.drag_then_key)
        desktop.drag_and_watch.side_effect = shaar.drag_and_watch
        case = Case(mock.Mock(desktop=desktop, site=site, elements=shaar.buttons),
                    Evidence(self.directory), "after a drop")
        with (mock.patch.multiple(clicks, open_split_view=shaar.open_split_view, box_in_pane=shaar.box,
                                  pane_address=lambda _, page: page in shaar.shown, panel_is_open=lambda _: True,
                                  read_and_close_panel=lambda _: shaar.panel, address_in_panel=shaar.address),
              mock.patch.object(case, "look")):
            scenario(case)
        return case.evidence.checks

    def statuses(self, scenario, shaar):
        return {check.status for check in self.run_case(scenario, shaar)}

    def test_a_shortcut_that_reaches_the_old_pane_fails_in_every_round(self):
        for scenario in (clicks.close_after_drop, clicks.address_after_drop):
            with self.subTest(scenario=scenario.__name__):
                self.assertEqual(self.statuses(scenario, FakeShaar()), {PASS})
                self.assertEqual(self.statuses(scenario, FakeShaar(waits=True)), {FAIL})

    def test_the_rounds_go_from_pane_to_pane_and_say_when_the_key_came(self):
        checks = self.run_case(clicks.close_after_drop, FakeShaar())
        self.assertEqual(len(checks), clicks.PANE_ROUNDS)
        self.assertEqual(["pane-two" in check.detail.split('"left"')[0] for check in checks], [True, False] * 3)
        self.assertIn('"key after ms": 100', checks[0].detail)
        self.assertIn('"page saw the drop after ms": 20', checks[0].detail)

    def test_a_round_without_a_drag_or_with_a_late_key_is_not_tested(self):
        for shaar in (FakeShaar(lost=range(100)), FakeShaar(key_ms=clicks.KEY_LIMIT + 1)):
            self.assertEqual(self.statuses(clicks.close_after_drop, shaar), {NOT_TESTED})

    def test_a_drag_that_did_not_start_is_repeated_twice_and_counted(self):
        for scenario in (clicks.close_after_drop, clicks.address_after_drop):
            with self.subTest(scenario=scenario.__name__):
                shaar = FakeShaar(lost=(1, 2, 4, 6, 7, 8))
                checks = self.run_case(scenario, shaar)
                self.assertEqual([check.status for check in checks], [PASS, PASS, NOT_TESTED, PASS, PASS, PASS])
                self.assertEqual([json.loads(check.detail)["drags that did not start"] for check in checks],
                                 [2, 1, 3, 0, 0, 0])
                self.assertEqual(shaar.drags, 11)
                self.assertEqual({path.name for path in self.directory.rglob("*-lost-drag.json")},
                                 {"00-pane-one-lost-drag.json", "00-pane-two-lost-drag.json"})

    def test_a_drag_that_started_is_never_repeated(self):
        for shaar, status in ((FakeShaar(waits=True), FAIL), (FakeShaar(key_ms=clicks.KEY_LIMIT + 1), NOT_TESTED)):
            self.assertEqual(self.statuses(clicks.close_after_drop, shaar), {status})
            self.assertEqual(shaar.drags, clicks.PANE_ROUNDS)

    def test_native_watch_uses_exact_numbered_labels_and_the_one_second_deadline(self):
        for waits, status in ((False, PASS), (True, FAIL)):
            checks = self.run_case(clicks.selection_after_drop, FakeShaar(waits=waits))
            self.assertEqual([check.status for check in checks], [status] * 6)

    def test_the_record_tells_never_selected_from_selected_and_put_back(self):
        def moments(*selected):
            samples = [{"answered": number * 50, "found": ["Page one"], "selected": ["Page one"] * chosen}
                       for number, chosen in enumerate(selected)]
            return clicks.selection_moments(samples, "Page one")

        self.assertEqual(moments(False, False, True, True), (100, None))
        self.assertEqual(moments(False, True, False, True), (50, 100))
        self.assertEqual(moments(False, False), (None, None))

    def test_a_sample_without_the_button_is_no_answer(self):
        samples = [{"answered": 0, "found": ["Page one"], "selected": ["Page one"]},
                   {"answered": 50, "found": [], "selected": []}]
        self.assertEqual(clicks.selection_moments(samples, "Page one"), (0, None))

    def helper(self, script):
        desktop = Desktop.__new__(Desktop)
        desktop.helper = self.directory / "helper"
        desktop.helper.write_text(f"#!/bin/sh\necho \"$@\" >> {self.directory}/calls\n{script}\n", encoding="utf-8")
        desktop.helper.chmod(0o755)
        return desktop

    def test_the_helper_gets_both_places_and_the_key(self):
        times = self.helper("echo '{\"released\": 1, \"pressed\": 1.1}'").drag_then_key((1, 2), (3, 4), "w", "cmd")
        self.assertEqual(times, {"released": 1, "pressed": 1.1})
        self.assertEqual((self.directory / "calls").read_text(encoding="utf-8"), "drag-key 1 2 3 4 13 cmd\n")

    def test_the_button_is_let_go_when_the_helper_fails(self):
        with self.assertRaises(DesktopError):
            self.helper('[ "$1" = release ]').drag_and_watch((1, 2), (3, 4), 7, "Page one")
        self.assertEqual((self.directory / "calls").read_text(encoding="utf-8"),
                         "drag-watch 1 2 3 4 7 Page one\nrelease\n")


if __name__ == "__main__":
    unittest.main()
