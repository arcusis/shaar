# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the real-window tests read the overview of Spaces. The app itself runs only in CI."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import BrowserError
from desktop import Desktop
import evidence
from fake_desktop import fake_desktop
from scenarios import spaces_overview
from scenarios.spaces_overview import FOLDER, HARBOUR, HEBREW, MEADOW, OFFICE


WINDOW = {"x": 0, "y": 31, "width": 1024, "height": 700}
STEP = 304  # From one card to the next.


class Cards:
    """An app whose overview takes a dropped tab, group or Space. `works` False is one that ignores every drag."""

    def __init__(self, works=True, hebrew=False, scrolls=0):
        self.works, self.hebrew, self.scrolls = works, hebrew, scrolls
        self.spaces = {HARBOUR: ["tab-001", "tab-002", "tab-003", "tab-004", "tab-005", FOLDER, "tab-006", "tab-007"],
                       MEADOW: ["meadow-1"], OFFICE: ["office-1"]}
        self.marked, self.offset, self.line, self.notice = [], 0, None, False

    def card(self, name):
        place = list(self.spaces).index(name) * STEP
        return 720 - place if self.hebrew else 112 + place - self.offset

    def nodes(self):
        title = (HEBREW if self.hebrew else spaces_overview.ENGLISH)["title"]
        for name, rows in self.spaces.items():
            x = self.card(name)
            if not -900 < x < 1900:  # The real tree also has some cards that are out of sight.
                continue
            start = x + 46 if self.hebrew else x + 16
            shown = f"\u2068{name}\u2069" if self.hebrew else name
            yield self.button(title.format(shown) + "Personal", start, 100, 218)
            for number, row in enumerate(rows):
                label = f"Folder: {row}" if row == FOLDER else f"Page {row}, http://127.0.0.1/"
                yield self.button(label, x + 9, 140 + number * 37, 262) | {"selected": row in (*self.marked, "tab-005")}
        if self.notice:
            yield {"role": "AXStaticText", "value": spaces_overview.REFUSED, "frame": dict(WINDOW)}

    def button(self, label, x, y, width):
        return {"role": "AXButton", "label": label, "frame": {"x": x, "y": y, "width": width, "height": 34}}

    def tree(self, *_):
        return {"children": [{"role": "AXWindow", "children": list(self.nodes())}]}

    def at(self, x):
        return next((name for name in self.spaces if self.card(name) <= x <= self.card(name) + 280), None)

    def row_at(self, x, y):
        return next((name for name in self.spaces[self.at(x)][int((y - 140) // 37):][:1]), None) if y > 140 else None

    def command_click(self, x, y):
        self.marked = [self.row_at(x, y)]

    def shift_click(self, x, y):
        rows = self.spaces[self.at(x)]
        self.marked = rows[rows.index(self.marked[0]):rows.index(self.row_at(x, y)) + 1]

    def drag(self, start, target, during):
        return self.drag_on(start, target, lambda go: during())

    def drag_on(self, start, target, during):
        source, row = self.at(start[0]), self.row_at(*start)
        place = [*target]
        if self.works:
            self.line = self.at(target[0]), "all" if row else "left" if self.half(target[0]) else "right"
        if target[0] > 980:
            self.offset += self.scrolls
        during(lambda x, y: place.__setitem__(slice(None), (x, y)))
        self.line = None
        counted = {"down": 1, "up": 1, "lost at first": []}
        if not self.works:
            return counted
        to = self.at(place[0])
        if row is None:
            order = [name for name in self.spaces if name != source]
            order.insert(order.index(to) + (self.half(place[0]) == self.hebrew), source)
            self.spaces = {name: self.spaces[name] for name in order}
        elif to == OFFICE:
            self.notice = True
        else:
            rows = self.spaces[source]
            moving = self.marked if row in self.marked else rows[rows.index(FOLDER):] if row == FOLDER else [row]
            self.spaces[to] = self.spaces[to] + moving
            self.spaces[source] = [name for name in rows if name not in moving]
        return counted

    def half(self, x):
        return x < self.card(self.at(x)) + 140

    def pixels(self, picture, points):
        """A line in the accent colour on the edges that the drag marks."""
        card, side = self.line or (None, None)
        return [[0, 100, 250] if card and self.at(x) == card and side in ("all", "left" if self.half(x) else "right")
                else [220, 225, 240] for x, _ in points]


REAL_OPEN = spaces_overview.Cards.open_overview
HAND = """import sys
print("held", flush=True)
for line in sys.stdin:
    open(sys.argv[-1], "a").write(line)
    print("there", flush=True)
print('{"down": 1, "up": 1}')
"""


class HeldDragTests(unittest.TestCase):
    def test_a_held_drag_goes_on_to_each_place_before_it_lets_go(self):
        with tempfile.TemporaryDirectory() as directory:
            desktop, places = Desktop.__new__(Desktop), Path(directory) / "places"
            started = subprocess.Popen

            def hand(command, **options):
                self.assertEqual(command[1:], ["drag", "1", "2", "3", "4", "hold"])
                return started([sys.executable, "-c", HAND, places], **options)

            desktop.helper, desktop.lost_clicks = "helper", []
            with mock.patch("desktop.subprocess.Popen", hand):
                desktop.drag_on((1, 2), (3, 4), lambda go: (go(5, 6), go(7.5, 8)))
                self.assertEqual(places.read_text(), "5 6\n7.5 8\n")
                during = mock.Mock(return_value="ignored")
                desktop.drag((1, 2), (3, 4), during)
                during.assert_called_once_with()


class SpacesOverviewTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.enterContext(mock.patch("time.sleep"))
        self.enterContext(mock.patch.object(spaces_overview, "start_saved"))
        self.enterContext(mock.patch.object(spaces_overview.Cards, "open_overview"))
        self.enterContext(mock.patch.object(spaces_overview, "SCROLL_SECONDS", 0))

    def run_case(self, action, app):
        desktop = fake_desktop(**{"windows.return_value": []})
        for name in ("tree", "drag", "drag_on", "pixels", "command_click", "shift_click"):
            getattr(desktop, name).side_effect = getattr(app, name)
        browser = mock.Mock(desktop=desktop, pid=7)
        browser.window.return_value = {"frame": WINDOW}
        browser.element.side_effect = lambda text: app.notice and text == spaces_overview.REFUSED
        browser.control.side_effect = lambda text: {
            "frame": {"x": app.card(text.removeprefix("Space options for ")) + 240, "y": 660,
                      "width": 20, "height": 20}}
        case = spaces_overview.Cards(browser, evidence.Evidence(self.directory), "overview")
        case.texts = HEBREW if app.hebrew else spaces_overview.ENGLISH
        action(case)
        return {item.name: item.status for item in case.evidence.checks}

    def test_an_app_that_moves_what_is_dropped_passes(self):
        for action in (spaces_overview.tabs_and_folder, spaces_overview.refused, spaces_overview.spaces):
            with self.subTest(action=action.__name__):
                self.assertEqual(set(self.run_case(action, Cards()).values()), {"pass"})

    def test_an_app_that_ignores_drags_fails_every_move(self):
        moved = self.run_case(spaces_overview.tabs_and_folder, Cards(works=False))
        self.assertEqual([name for name, status in moved.items() if status == "pass"],
                         ["control: the overview shows the three Spaces with their tabs",
                          "Command-click marks a tab and leaves the overview open",
                          "Shift-click marks the tabs up to this one"])
        order = self.run_case(spaces_overview.spaces, Cards(works=False))
        self.assertEqual(order["the Space goes where it is dropped (by its title)"], "fail")
        self.assertEqual(order["the line is only on that side of the card (by its title)"], "fail")

    def test_the_cards_are_read_from_right_to_left_in_hebrew(self):
        with mock.patch.object(spaces_overview, "in_language"):
            self.assertEqual(set(self.run_case(spaces_overview.hebrew, Cards(hebrew=True)).values()), {"pass"})

    def test_the_control_in_english_makes_the_same_drags_after_a_new_start(self):
        with mock.patch.object(spaces_overview, "in_language") as start:
            found = self.run_case(spaces_overview.new_start, Cards())
        self.assertEqual(list(found.values()), ["pass"] * 3)
        self.assertEqual(start.call_args.args[1:], ("en", spaces_overview.ENGLISH))

    def test_a_strip_that_does_not_scroll_is_a_failure_and_no_drop_is_judged(self):
        for scrolls, statuses in ((0, ["fail", "not tested"]), (8 * STEP, ["pass", "pass"])):
            app = Cards(scrolls=scrolls)
            app.spaces = {spaces_overview.numbered(number): [f"s{number:02}-1", f"s{number:02}-2"]
                          for number in range(1, 31)}
            found = self.run_case(lambda case: spaces_overview.drag_past_edge(
                case, spaces_overview.numbered(1), "s01-1", "right", spaces_overview.numbered(9)), app)
            self.assertEqual(list(found.values()), statuses)

    def test_the_way_back_starts_at_a_card_that_is_in_sight(self):
        app = Cards()
        app.spaces = {spaces_overview.numbered(number): [f"s{number:02}-1"] for number in range(1, 31)}
        app.offset = 30 * STEP - 584
        with mock.patch.object(spaces_overview, "drag_past_edge") as drag:
            self.run_case(spaces_overview.long_strip, app)
        self.assertEqual(drag.call_args_list[1].args[1:], ("Space 29", "s29-1", "left", "Space 01"))

    def test_the_sidebar_gets_more_time_with_many_tabs(self):
        self.enterContext(mock.patch.object(spaces_overview, "wait_until", return_value=None))
        case = spaces_overview.Cards(mock.Mock(desktop=fake_desktop()), evidence.Evidence(self.directory), "overview")
        case.patience = 90
        with self.assertRaisesRegex(BrowserError, "no button for the Library"):
            REAL_OPEN(case)
        self.assertEqual(spaces_overview.wait_until.call_args.args[1], 90)
        case.browser.elements.side_effect = subprocess.TimeoutExpired("tree", 60)
        self.assertIsNone(case.library_button())

    def test_the_saved_sessions(self):
        def session():
            tab = {"id": "A", "url": "http://127.0.0.1:9/titled.html?name=tab-001", "title": "Page tab-001"}
            return {"selectedSpaceID": "home", "spaces": [
                {"id": "home", "name": "Home", "profileID": "one", "tabs": [tab], "folders": []},
                {"id": "work", "name": "Work", "profileID": "two", "tabs": [], "folders": []}]}

        harbour, meadow, office = spaces_overview.three_spaces(session())["spaces"]
        self.assertEqual([harbour["profileID"], meadow["profileID"], office["profileID"]], ["one", "one", "two"])
        self.assertEqual(harbour["selectedTabID"], harbour["tabs"][4]["id"])
        self.assertEqual(sum("folderID" in tab for tab in harbour["tabs"]), 2)
        many = spaces_overview.many_spaces(100)(session())
        self.assertEqual([len(many["spaces"]), sum(len(space["tabs"]) for space in many["spaces"])], [30, 3000])
        self.assertEqual(len({tab["id"] for space in many["spaces"] for tab in space["tabs"]}), 3000)
        self.assertEqual(many["selectedSpaceID"], many["spaces"][0]["id"])

    def test_the_summary_counts_the_slow_answers(self):
        self.assertEqual(spaces_overview.summary([1.0] * 95 + [40.0] * 5),
                         {"answers": 100, "median ms": 1.0, "95% ms": 40.0, "longest ms": 40.0, "over 16 ms": 5})


if __name__ == "__main__":
    unittest.main()
