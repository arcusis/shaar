# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the real-window tests read a long sidebar. The app itself runs only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import BrowserError
from desktop import Desktop, DesktopError
import evidence
from fake_desktop import fake_desktop
from scenarios import long_sidebar
import steps


def frame(y, height=34):
    return {"x": 10, "y": y, "width": 200, "height": height}


def tree(offset, count=20):
    """A list 300 points high at y 100, whose rows start under New tab."""
    rows = [{"identifier": f"sidebar-tab-select-{number}", "label": f"Page {long_sidebar.name_of(number)}",
             "frame": frame(100 + number * 38 - offset)} for number in range(1, count + 1)]
    new_tab = {"label": "New tab", "frame": frame(100 - offset)}
    return {"children": [{"role": "AXScrollArea", "frame": frame(0, 50), "children": []},
                         {"role": "AXScrollArea", "frame": frame(100, 300), "children": [new_tab, *rows]}]}


class Sidebar:
    """Moves like a list that takes itself for as long as `end` says."""

    def __init__(self, end):
        self.end, self.offset = end, 0

    def tree(self, pid):
        return tree(self.offset)

    def scroll(self, x, y, pixels):
        self.offset = min(self.end, max(0, self.offset - pixels))


class JumpingSidebar:
    """Answers like the helper of the real desktop, for a list of 60 tabs that jumps to its first or last one.

    After a jump the element tree gives the rows a place that is wrong by `told` points.
    """

    def __init__(self, told, picture):
        self.told, self.picture = told, picture
        self.offset, self.selected, self.clicked = 0, None, []

    def answer(self, *command, timeout=60):
        match command:
            case ("key", 18, "cmd"):
                self.offset, self.selected = 18, 1
            case ("key", 25, "cmd"):
                self.offset, self.selected = 60 * 38 + 34 + 20 - 300, 60
            case ("move", 450, 330):
                pass
            case ("click", 110, y, 1):
                self.clicked.append((y - 117 + self.offset) / 38)
                return {"down": 1, "up": 1}
            case ("tree", 7, 40):
                return tree(self.offset + (self.told if self.selected else 0), 60)
            case ("pixels", image, *numbers):
                row = (100 + self.selected * 38 - self.offset, 34, 27)
                return self.picture(row)(image, list(zip(numbers[::2], numbers[1::2], strict=True)))
            case _:
                raise DesktopError(f"The helper does not know {command}")


class LongSidebarTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.directory = Path(directory.name)
        self.enterContext(mock.patch("time.sleep"))

    def case(self, end=494):
        sidebar = Sidebar(end)
        desktop = fake_desktop()
        desktop.tree.side_effect, desktop.scroll.side_effect = sidebar.tree, sidebar.scroll
        app = mock.Mock(desktop=desktop, pid=7)
        app.window.return_value = {"frame": {"x": 0, "y": 30, "width": 900, "height": 600}}
        return steps.Case(app, evidence.Evidence(self.directory), "long sidebar")

    def statuses(self, case):
        return [item.status for item in case.evidence.checks]

    def test_a_row_is_in_full_view_only_inside_the_list(self):
        shown = long_sidebar.List(tree(offset=0), 0)
        self.assertTrue(shown.shows(shown.row(7)))
        self.assertFalse(shown.shows(shown.row(8)))
        self.assertFalse(shown.shows(shown.row(99)))
        self.assertFalse(shown.shows(shown.row(7), margin=long_sidebar.FADE))
        self.assertTrue(shown.shows(shown.new_tab))

    def test_both_ends_are_reached_when_the_list_knows_its_height(self):
        case = self.case()
        long_sidebar.check_both_ends(case, "at rest", 20)
        self.assertEqual(self.statuses(case), ["pass", "pass"])

    def test_a_list_that_stops_early_fails(self):
        case = self.case(end=400)
        long_sidebar.check_both_ends(case, "at rest", 20)
        self.assertEqual(self.statuses(case), ["fail", "pass"])

    def test_the_list_is_read_only_after_the_wheel(self):
        for end, status in ((494, "pass"), (400, "fail")):
            case = self.case(end)
            with mock.patch.multiple(long_sidebar, start_with=mock.DEFAULT, comes_on_screen=mock.DEFAULT):
                long_sidebar.jump_and_turn(20, mixed=False)(case)
            self.assertEqual(self.statuses(case), [status])
            used = [call[0] for call in case.desktop.method_calls if call[0] in ("scroll", "tree")]
            self.assertEqual(used, ["scroll", "tree"])

    def test_only_the_rows_above_a_closed_tab_must_stay(self):
        before, moved = long_sidebar.List(tree(0), 0), long_sidebar.List(tree(38), 0)
        case = self.case()
        long_sidebar.check_unmoved(case, "stays", before, before)
        long_sidebar.check_unmoved(case, "stays", before, moved, "tab-004")
        self.assertEqual(self.statuses(case), ["pass", "fail"])

    def test_the_saved_session_gets_its_tabs_in_the_selected_space(self):
        first = {"id": "A", "url": "http://127.0.0.1:9/titled.html?name=tab-001", "title": "Page tab-001",
                 "isPinned": False}

        def saved():
            return {"selectedSpaceID": "home", "spaces": [
                {"id": "home", "name": "Home", "tabs": [first], "folders": []},
                {"id": "work", "name": "Work", "tabs": [], "folders": []}]}

        home, work = long_sidebar.with_tabs(saved(), 200, 180, mixed=False)["spaces"]
        self.assertEqual(len({tab["id"] for tab in home["tabs"]}), 200)
        self.assertEqual(home["tabs"][179]["id"], home["selectedTabID"])
        self.assertTrue(home["tabs"][179]["url"].endswith("name=tab-180"))
        self.assertEqual(work["tabs"], [])

        home, work, garden = long_sidebar.with_tabs(saved(), 200, 180, mixed=True)["spaces"]
        self.assertEqual([sum(tab["isPinned"] for tab in home["tabs"]), len(home["folders"])], [8, 2])
        self.assertEqual(sum("folderID" in tab for tab in home["tabs"]), 12)
        self.assertEqual([len(work["tabs"]), len(garden["tabs"]), garden["folders"]], [40, 40, []])

    def test_the_list_must_keep_its_place_while_another_space_is_in_front(self):
        for back_at, status in ((494, "pass"), (0, "fail")):
            case = self.case()
            other = {"children": [{"role": "AXScrollArea", "frame": frame(100, 300), "children": [
                {"identifier": "sidebar-tab-select-w", "label": "Page work-1", "frame": frame(138)}]}]}
            views = [tree(0), tree(494), tree(494), other, other, tree(back_at), tree(back_at)]
            case.desktop.tree.side_effect = views
            long_sidebar.check_place_after_swipes(case, [(-30, 0)], [(30, 0)])
            self.assertEqual(self.statuses(case), [status])
            self.assertEqual(case.desktop.trackpad.call_count, 2)

    def test_a_swipe_that_stays_in_its_space_proves_nothing(self):
        with self.assertRaisesRegex(BrowserError, "did not go to another Space"):
            long_sidebar.check_place_after_swipes(self.case(), [(-30, 0)], [(30, 0)])

    def test_the_list_must_keep_its_place_over_a_jump_to_a_far_space(self):
        def with_buttons(shown, *others):
            buttons = [{"label": f"Switch to {name}", "frame": frame(500)} for name in ("Home", "Work", "Garden")]
            return {"children": [*shown["children"], *others, *buttons]}

        rows = [{"identifier": "sidebar-tab-select-g", "label": "Page garden-1", "frame": frame(138)}]
        garden = {"role": "AXScrollArea", "frame": frame(100, 300), "children": rows}
        far = with_buttons({"children": [garden]})
        for back_at, others, statuses in ((494, (), ["pass"] * 3), (0, (garden,), ["fail"] * 3)):
            case, home = self.case(), with_buttons(tree(494), *others)
            back = with_buttons(tree(back_at), *others)
            case.desktop.tree.side_effect = [home] * 4 + [far, back] * 2
            case.desktop.find.return_value = {"frame": frame(500)}
            long_sidebar.check_place_after_far_jump(case)
            self.assertEqual(self.statuses(case), statuses)

    def picture(self, *stretches):
        """What the pixels beside the icons look like: plain, but for these (top, height, darkness)."""
        def pixels(image, points):
            return [next(([245 - much] * 3 for top, height, much in stretches if top <= y < top + height), [245] * 3)
                    for _, y in points]
        return pixels

    def test_the_selected_row_is_found_in_the_picture(self):
        area, case = frame(100, 300), self.case()
        letters, under_the_pointer = (110, 9, 200), (262, 34, 12)
        case.desktop.pixels.side_effect = self.picture(letters, (186, 34, 27), under_the_pointer)
        self.assertEqual(long_sidebar.selected_row(case, Path("shot.png"), area), (186, 220))
        case.desktop.pixels.side_effect = self.picture(letters, under_the_pointer)
        with self.assertRaisesRegex(BrowserError, "no selected tab"):
            long_sidebar.selected_row(case, Path("shot.png"), area)

    def test_clicks_after_a_jump_go_where_the_picture_shows_the_rows(self):
        """Everything of the real desktop runs but its helper and the screenshot, so it can refuse what it does."""
        for told, status in ((0, "pass"), (1700, "fail")):
            case, sidebar = self.case(), JumpingSidebar(told, self.picture)
            case.desktop = case.browser.desktop = desktop = Desktop.__new__(Desktop)
            desktop.call, desktop.screenshot, desktop.lost_clicks = sidebar.answer, mock.Mock(), []
            with mock.patch.multiple(long_sidebar, start_with=mock.DEFAULT, comes_on_screen=mock.DEFAULT,
                                     check_on_screen=mock.DEFAULT) as patched:
                long_sidebar.click_after_jumps(case)
            self.assertEqual(sidebar.clicked, [3, 58])
            self.assertEqual([call.args[2] for call in patched["check_on_screen"].call_args_list],
                             ["tab-003", "tab-058"])
            self.assertEqual(self.statuses(case), [status, status])

    def test_nothing_reads_the_rows_between_a_jump_and_its_click(self):
        case = self.case()
        with mock.patch.multiple(long_sidebar, start_with=mock.DEFAULT, comes_on_screen=mock.DEFAULT,
                                 check_on_screen=mock.DEFAULT, selected_row=mock.Mock(return_value=(120, 154))), \
                mock.patch.object(case, "shoot"):
            long_sidebar.click_after_jumps(case)
        used = [call[0] for call in case.desktop.method_calls if call[0] in ("key", "click", "tree")]
        self.assertEqual(used, ["tree", "key", "key", "click", "key", "click", "key", "tree", "key", "tree"])

    def test_a_gesture_is_measured_by_a_row_that_both_pictures_show(self):
        before = long_sidebar.List(tree(0), 0)
        self.assertEqual(long_sidebar.moved(before, long_sidebar.List(tree(120), 0)), 120)
        self.assertEqual(long_sidebar.moved(before, before), 0)


if __name__ == "__main__":
    unittest.main()
