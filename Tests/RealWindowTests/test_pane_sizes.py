# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the size of a page is compared with its pane, without an app."""

import itertools
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import BrowserError
from evidence import Evidence
from fake_desktop import fake_desktop
from scenarios import pane_sizes
from steps import Case


LEFT, RIGHT = ({"x": x, "y": 104, "width": 398, "height": 594} for x in (210, 616))


class FakeWindow:
    """Two panes and a divider. A page is as large as its pane, except in the rounds that are named."""

    def __init__(self, case, wrong=()):
        self.case, self.wrong, self.changes, self.open = case, wrong, 0, set()
        self.panes = {"pane-one": dict(LEFT), "pane-two": dict(RIGHT)}
        self.used = "pane-two"
        case.desktop.tree.side_effect = self.tree
        case.site.state.side_effect = self.state
        case.desktop.click.side_effect = self.click
        case.desktop.key.side_effect = lambda name, modifiers="": self.use(self.other())
        case.desktop.drag.side_effect = self.drag
        case.browser.close_tab.side_effect = self.close

    def tree(self, _):
        areas = [{"role": "AXScrollArea", "frame": frame, "children": [
            # A page that is laid out for the window says so here too, so this frame must not count as the pane.
            {"role": "AXWebArea", "title": f"Page {page}", "frame": {**frame, "width": 1024}}]}
            for page, frame in self.panes.items()]
        return {"role": "AXApplication", "children": [{"role": "AXWindow", "children": areas}]}

    def state(self, page):
        frame = self.panes[page]
        wide = page == self.used and self.changes in self.wrong
        return {"innerWidth": 1024 if wide else frame["width"], "innerHeight": 677 if wide else frame["height"],
                "focused": page == self.used}

    def other(self):
        return next(page for page in pane_sizes.PANES if page != self.used)

    def use(self, page):
        self.used, self.changes = page, self.changes + 1

    def click(self, x, y):
        self.use(next(page for page, frame in self.panes.items() if frame["x"] <= x <= frame["x"] + frame["width"]))

    def drag(self, start, target):
        step = target[0] - start[0]
        self.panes["pane-one"]["width"] += step
        self.panes["pane-two"]["x"] += step
        self.panes["pane-two"]["width"] -= step

    def close(self):
        self.open.discard(self.used)
        del self.panes[self.used]
        self.used = next(iter(self.panes))
        self.panes[self.used] = {"x": 210, "y": 40, "width": 808, "height": 629}

    def split(self, case, file, missing=pane_sizes.PANES):
        """A page that is opened twice gives two panes with the same page, as in the app."""
        if self.open.intersection(missing) or self.open.union(missing) != set(pane_sizes.PANES):
            raise BrowserError("Split View does not show both pages")
        self.open.update(missing)
        self.panes = {"pane-one": dict(LEFT), "pane-two": dict(RIGHT)}
        self.used = missing[-1]


class PaneSizesTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.case = Case(mock.Mock(desktop=fake_desktop()), Evidence(Path(directory.name)), "sizes")
        self.case.look = mock.Mock()
        self.enterContext(mock.patch.object(pane_sizes.time, "sleep"))

    def run_case(self, action, **kind):
        window = FakeWindow(self.case, **kind)
        with mock.patch.object(pane_sizes, "open_split_view", window.split):
            action(self.case)
        return window, [(check.status, json.loads(check.detail)) for check in self.case.evidence.checks]

    def test_every_change_of_the_pane_is_measured(self):
        window, checks = self.run_case(pane_sizes.changes_pane)
        self.assertEqual([status for status, _ in checks], ["pass"] * 3)
        self.assertEqual(window.changes, 2 * pane_sizes.CHANGES)

    def test_a_page_with_the_size_of_the_window_fails_and_the_rounds_go_on(self):
        window, checks = self.run_case(pane_sizes.changes_pane, wrong=(3, 7))
        self.assertEqual([status for status, _ in checks], ["fail", "pass", "pass"])
        self.assertEqual([item["round"] for item in checks[0][1]], [3, 7])
        self.assertEqual(checks[0][1][0]["pane-one"], {"page": [1024, 677], "pane": [398, 594]})
        self.assertEqual(window.changes, 2 * pane_sizes.CHANGES)
        self.assertEqual(self.case.look.call_count, 2)

    def test_the_keyboard_may_come_late_but_has_to_come(self):
        for late, found in ((3, "pane-two"), (10 ** 9, None)):
            window, looks = FakeWindow(self.case), itertools.count()
            self.case.site.state.side_effect = lambda page: {"focused": next(looks) >= late and page == window.used}
            with self.subTest(late=late), mock.patch.object(pane_sizes, "FOCUS_SECONDS", 0.3), \
                    mock.patch("builtins.print"):
                if found:
                    self.assertEqual(pane_sizes.in_use(self.case), found)
                else:
                    self.assertRaisesRegex(BrowserError, "No page has the keyboard", pane_sizes.in_use, self.case)

    def test_control_tab_that_stays_in_its_pane_shows_nothing(self):
        window = FakeWindow(self.case)
        self.case.desktop.key.side_effect = None
        with mock.patch.object(pane_sizes, "open_split_view", window.split):
            pane_sizes.changes_pane(self.case)
        self.assertEqual(self.case.evidence.checks[-1].status, "fail")

    def test_the_divider_moves_there_and_back(self):
        window, checks = self.run_case(pane_sizes.moves_divider)
        self.assertEqual([status for status, _ in checks], ["pass"] * 3)
        self.assertEqual(self.case.desktop.drag.call_count, 2 * pane_sizes.MOVES)
        self.assertEqual(window.panes["pane-one"], LEFT)

    def test_a_divider_that_does_not_move_fails(self):
        window = FakeWindow(self.case)
        self.case.desktop.drag.side_effect = None
        with mock.patch.object(pane_sizes, "open_split_view", window.split):
            pane_sizes.moves_divider(self.case)
        self.assertEqual(self.case.evidence.checks[-1].status, "fail")

    def test_the_page_that_stays_fills_the_window(self):
        _, checks = self.run_case(pane_sizes.closes_split)
        self.assertEqual([status for status, _ in checks], ["pass"])
        self.assertEqual(self.case.browser.close_tab.call_count, pane_sizes.CLOSINGS)

    def test_a_missing_pane_stops_the_case(self):
        window = FakeWindow(self.case)
        window.close()
        with self.assertRaisesRegex(BrowserError, "instead of"):
            pane_sizes.show(self.case)


if __name__ == "__main__":
    unittest.main()
