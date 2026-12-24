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
from browser import BrowserError
from fake_desktop import fake_desktop
from scenarios import sidebar_drops
import steps


class Sidebar:
    """Two Spaces with a list each."""

    def __init__(self, changes_while_held=True, takes_drops=True):
        self.changes, self.takes = changes_while_held, takes_drops
        self.lists = {"Personal": [f"tab-{number:03}" for number in range(1, 12)],
                      "Garden": [f"garden-{number}" for number in range(1, 6)]}
        self.front, self.held = "Personal", False

    def tree(self, pid):
        rows = [{"identifier": f"sidebar-tab-select-{name}", "label": f"Page {name}, 127.0.0.1",
                 "frame": {"x": 10, "y": 100 + 38 * place, "width": 200, "height": 34}}
                for place, name in enumerate(self.lists[self.front])]
        return {"children": [{"role": "AXScrollArea", "frame": {"x": 10, "y": 100, "width": 200, "height": 600},
                              "children": rows}]}

    def drag(self, start, target, during):
        self.drag_on(start, target, lambda go: during())

    def drag_on(self, start, target, during):
        name = self.lists[self.front][int((start[1] - 100) // 38)]
        self.held = True
        places = [target]
        during(lambda *place: places.append(place))
        place = (places[-1][1] - 100) / 38
        self.held = False
        if self.takes and name != dict(enumerate(self.lists[self.front])).get(int(place)):
            next(names for names in self.lists.values() if name in names).remove(name)
            self.lists[self.front].insert(int(place), name)

    def trackpad(self, x, y, moves):
        if self.held and self.changes:
            self.front = "Garden"

    def switch_to(self, case, space):
        self.front = space


class MixedSidebar:
    """The first Space as a hosted Mac showed it: pinned tabs, loose ones, and a folder under the loose ones.

    While a tab is held, the list can stand lower.
    """

    def __init__(self, height, falls):
        self.height, self.offset, self.down, self.falls = height, 0, 0, falls
        self.pinned, self.folder = [*range(1, 9)], [*range(20, 28)]
        self.loose, self.splits, self.pointers = [*range(9, 20), 28, 29, 30], [], []

    def places(self):
        """Points from the start of the list to the upper edge of each tab."""
        above = {number: 46 + 38 * number - 38 + 36 * (number > 4) for number in self.pinned}
        loose = {number: 468 + 38 * place for place, number in enumerate(self.loose)}
        return above | loose | {number: 1036 + 38 * place for place, number in enumerate(self.folder)}

    def tree(self, pid):
        rows = [{"identifier": f"sidebar-tab-select-{number}", "label": f"Page tab-{number:03}",
                 "frame": {"x": 10, "y": 107 + self.down + place - self.offset, "width": 180, "height": 34}}
                for number, place in self.places().items()]
        rows += [{"label": "Split View, 2 tabs", "children": [{"label": f"Page tab-{number:03}"} for number in split]}
                 for split in self.splits]
        return {"children": [{"role": "AXScrollArea", "children": rows,
                              "frame": {"x": 10, "y": 107, "width": 180, "height": self.height}}]}

    def scroll(self, x, y, pixels):
        self.offset = min(1372 - self.height, max(0, self.offset - pixels))

    def at(self, y):
        """The tab at this height of the screen, and how far below its upper edge that is."""
        return next(((number, below) for number, place in self.places().items()
                     if 0 <= (below := y - 107 - self.down - place + self.offset) < 34), (None, 0))

    def drag_on(self, start, target, during):
        """The release counts where the pointer is then, and the list has moved under it."""
        held, _ = self.at(start[1])
        self.down = self.falls
        places = [target]
        during(lambda *place: places.append(place))
        number, below = self.at(places[-1][1])
        self.down = 0
        if number in (None, held):
            return
        if below < 10:
            self.loose.remove(held)
            self.loose.insert(self.loose.index(number), held)
        else:
            self.splits.append([number, held])

    def move(self, x, y):
        self.pointers.append(self.at(y)[0])


class SidebarDropsTests(unittest.TestCase):
    def mixed(self, height, falls=0):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.enterContext(mock.patch("time.sleep"))
        self.enterContext(mock.patch.object(sidebar_drops, "start_with"))
        sidebar, desktop = MixedSidebar(height, falls), fake_desktop()
        for name in ("tree", "scroll", "drag_on", "move"):
            getattr(desktop, name).side_effect = getattr(sidebar, name)
        app = mock.Mock(desktop=desktop, pid=7)
        app.window.return_value = {"frame": {"x": 0, "y": 30, "width": 1024, "height": 678}}
        case = steps.Case(app, evidence.Evidence(Path(directory.name)), "drops")
        self.enterContext(mock.patch.object(case, "look"))
        return sidebar, case

    def test_the_rows_come_from_what_the_screen_shows(self):
        for height in (400, 534, 900):
            sidebar, case = self.mixed(height)
            sidebar_drops.drops_on_loose_tabs(case)
            self.assertEqual([item.status for item in case.evidence.checks], ["pass"] * 4, height)
            self.assertEqual(len(sidebar.splits), 1)

    def test_a_list_that_moves_is_named_and_the_drops_still_find_their_rows(self):
        sidebar, case = self.mixed(534, falls=36)
        sidebar_drops.drops_on_loose_tabs(case)
        self.assertEqual([item.name for item in case.evidence.checks if item.status == "fail"],
                         ["the list stays in place when a drag begins"])
        self.assertEqual(len(sidebar.splits), 1)

    def test_a_tab_let_go_where_it_was_taken_makes_a_split_with_the_row_that_stands_there_now(self):
        sidebar, case = self.mixed(534, falls=36)
        first = sidebar_drops.bring_loose(case)[2]
        with mock.patch.object(sidebar_drops, "aim"):
            sidebar_drops.push(case, lambda shown: shown.row(first))
        self.assertEqual(sidebar.splits, [[first - 1, first]])

    def test_another_split_does_not_count(self):
        sidebar, case = self.mixed(534)
        sidebar.splits.append([1, 2])
        with mock.patch.object(sidebar_drops, "drop_on_row"):
            sidebar_drops.drops_on_loose_tabs(case)
        self.assertEqual(case.evidence.checks[-1].status, "fail")

    def test_a_row_out_of_view_is_never_a_target(self):
        _, case = self.mixed(534)
        with self.assertRaisesRegex(BrowserError, "does not show"):
            sidebar_drops.place(case, 20)

    def test_the_pointer_goes_between_the_ends_of_what_is_in_view(self):
        sidebar, case = self.mixed(534)
        with mock.patch.object(sidebar_drops, "pointed", return_value=["row"]):
            sidebar_drops.pointer_over_moving_lists(case)
        row, other = sidebar.pointers[:2]
        self.assertGreaterEqual(sidebar.loose.index(row) - sidebar.loose.index(other), 3)

    def test_a_list_that_is_too_low_stops_the_case(self):
        _, case = self.mixed(200)
        with self.assertRaisesRegex(BrowserError, "shows only"):
            sidebar_drops.bring_loose(case)

    def run_with(self, sidebar):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        desktop = fake_desktop()
        desktop.tree.side_effect, desktop.drag.side_effect = sidebar.tree, sidebar.drag
        desktop.drag_on.side_effect = sidebar.drag_on
        desktop.trackpad.side_effect = sidebar.trackpad
        app = mock.Mock(desktop=desktop, pid=7)
        app.window.return_value = {"frame": {"x": 0, "y": 30, "width": 900, "height": 700}}
        case = steps.Case(app, evidence.Evidence(Path(directory.name)), "drops")
        with mock.patch("time.sleep"), \
                mock.patch.object(sidebar_drops, "wait_until", lambda found, *_: found()), \
                mock.patch.multiple(sidebar_drops, start_with=mock.DEFAULT, switch_to=sidebar.switch_to), \
                mock.patch.object(case, "look"):
            sidebar_drops.drop_after_the_space_changed(case)
        return [item.status for item in case.evidence.checks]

    def test_a_held_tab_arrives_in_the_far_space(self):
        self.assertEqual(self.run_with(Sidebar()), ["pass"] * 4)

    def test_a_lost_drop_fails(self):
        self.assertEqual(self.run_with(Sidebar(takes_drops=False)), ["pass", "pass", "fail", "fail"])

    def test_a_space_that_does_not_change_proves_nothing(self):
        self.assertEqual(self.run_with(Sidebar(changes_while_held=False)),
                         ["pass", "pass", evidence.NOT_TESTED])


if __name__ == "__main__":
    unittest.main()
