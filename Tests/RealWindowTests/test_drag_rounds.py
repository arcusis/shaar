# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the measurement of drags that do not start records, without an app."""

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from evidence import Evidence
from fake_desktop import fake_desktop
from scenarios import drag_rounds
from steps import Case


PLACES = {"pane-one": 1, "pane-two": 2}


class DragRoundsTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.case = Case(mock.Mock(desktop=fake_desktop()), Evidence(Path(directory.name)), "drags")
        self.drags = []
        self.enterContext(mock.patch.object(drag_rounds.time, "sleep"))
        self.enterContext(mock.patch.multiple(
            drag_rounds, open_split_view=mock.Mock(), open_page=mock.Mock(), drag_ends=lambda _, page: page,
            box_in_pane=lambda _, page, name: {"x": PLACES[page], "y": 0, "width": 0, "height": 0}))

    def run_case(self, action, lost=()):
        def drag(case, page, ends):
            self.drags.append(page)
            return {"started once": len(self.drags) not in lost}, {"down": 1}

        with mock.patch.object(drag_rounds, "drag_card", drag):
            action(self.case)
        check = self.case.evidence.checks[-1]
        return check.status, json.loads(check.detail)

    def clicked(self):
        return [next(page for page, place in PLACES.items() if place == call.args[0])
                for call in self.case.desktop.click.call_args_list]

    def test_it_names_the_rounds_without_a_drag_and_goes_on(self):
        self.assertEqual(self.run_case(drag_rounds.in_panes("here", click_other=False), lost=(2, 5)),
                         ("fail", {"lost in rounds": [2, 5]}))
        rounds = json.loads(self.case.path("rounds.json").read_text(encoding="utf-8"))
        self.assertEqual(len(rounds), drag_rounds.ROUNDS)
        self.assertEqual(rounds[1]["macOS"], {"down": 1})

    def test_it_drags_in_the_pane_in_use_or_in_the_other_one(self):
        self.run_case(drag_rounds.in_panes("here", click_other=False))
        self.assertEqual(self.clicked(), self.drags)
        self.case.desktop.click.reset_mock()
        self.drags.clear()
        self.run_case(drag_rounds.in_panes("there", click_other=True))
        self.assertTrue(all(clicked != dragged for clicked, dragged in zip(self.clicked(), self.drags, strict=True)))
        self.assertEqual(set(self.drags), set(PLACES))

    def test_one_page_is_dragged_without_split_view(self):
        self.case.browser.box.return_value = {"x": 0, "y": 0, "width": 2, "height": 2}
        self.assertEqual(self.run_case(drag_rounds.in_one_page), ("pass", {"lost in rounds": []}))
        drag_rounds.open_split_view.assert_not_called()


if __name__ == "__main__":
    unittest.main()
