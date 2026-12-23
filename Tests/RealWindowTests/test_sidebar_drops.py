# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the drops in a long sidebar are judged. The app itself runs only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import evidence
from fake_desktop import fake_desktop
from scenarios import sidebar_drops
import steps


class Sidebar:
    """Two Spaces with a list each. While a tab is held, the list stands 20 points lower."""

    def __init__(self, changes_while_held=True, takes_drops=True):
        self.changes, self.takes = changes_while_held, takes_drops
        self.lists = {"Personal": [f"tab-{number:03}" for number in range(1, 12)],
                      "Garden": [f"garden-{number}" for number in range(1, 6)]}
        self.front, self.down, self.held = "Personal", 0, False

    def tree(self, pid):
        rows = [{"identifier": f"sidebar-tab-select-{name}", "label": f"Page {name}, 127.0.0.1",
                 "frame": {"x": 10, "y": 100 + self.down + 38 * place, "width": 200, "height": 34}}
                for place, name in enumerate(self.lists[self.front])]
        return {"children": [{"role": "AXScrollArea", "frame": {"x": 10, "y": 100, "width": 200, "height": 600},
                              "children": rows}]}

    def drag(self, start, target, during):
        name = self.lists[self.front][int((start[1] - 100) // 38)]
        self.held, self.down = True, 20
        during()
        place = (target[1] - 120) / 38
        self.held, self.down = False, 0
        if start != target and self.takes:
            next(names for names in self.lists.values() if name in names).remove(name)
            self.lists[self.front].insert(int(place), name)

    def key(self, name, modifiers=""):
        if self.held and self.changes:
            self.front = "Garden"

    def switch_to(self, case, space):
        self.front = space


class SidebarDropsTests(unittest.TestCase):
    def run_with(self, sidebar):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        desktop = fake_desktop()
        desktop.tree.side_effect, desktop.drag.side_effect = sidebar.tree, sidebar.drag
        desktop.key.side_effect = sidebar.key
        app = mock.Mock(desktop=desktop, pid=7)
        app.window.return_value = {"frame": {"x": 0, "y": 30, "width": 900, "height": 700}}
        case = steps.Case(app, evidence.Evidence(Path(directory.name)), "drops")
        action = sidebar_drops.drop_after_the_space_changed(sidebar_drops.with_the_keyboard)
        with mock.patch("time.sleep"), \
                mock.patch.object(sidebar_drops, "wait_until", lambda found, *_: found()), \
                mock.patch.multiple(sidebar_drops, start_with=mock.DEFAULT, switch_to=sidebar.switch_to), \
                mock.patch.object(case, "look"):
            action(case)
        return [item.status for item in case.evidence.checks]

    def test_a_held_tab_arrives_in_the_far_space(self):
        self.assertEqual(self.run_with(Sidebar()), ["pass"] * 3)

    def test_a_lost_drop_fails(self):
        self.assertEqual(self.run_with(Sidebar(takes_drops=False)), ["pass", "fail", "fail"])

    def test_a_space_that_does_not_change_proves_nothing(self):
        self.assertEqual(self.run_with(Sidebar(changes_while_held=False)), ["pass", evidence.NOT_TESTED])


if __name__ == "__main__":
    unittest.main()
