# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the real-window tests read the history, in the panel and on the page. The app itself runs only in CI."""

import json
from pathlib import Path
import re
import sys
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from browser import BrowserError
import history_view
from scenarios import history_page, session

FRAME = {"x": 10, "y": 20, "width": 100, "height": 20}


def button(label):
    return {"role": "AXButton", "label": label, "frame": FRAME}


def panel(*titles, count=None):
    rows = [button(label) for title in titles
            for label in (title, f"Remove {title} at http://127.0.0.1/ from history")]
    count = len(titles) if count is None else count
    return {"role": "AXSheet", "children": [
        *rows, button("Remove 127.0.0.1"), {"role": "AXStaticText", "value": f"{count} recent pages"}]}


def page(*titles):
    rows = [{"role": "AXGroup", "identifier": history_view.ROW, "frame": FRAME, "children": [
        button(f"{title}, 127.0.0.1, 14:06"), button(history_view.DELETE)]} for title in titles]
    empty = [] if titles else [{"role": "AXStaticText", "value": "Pages you visit appear here, day by day."}]
    return {"role": "AXGroup", "identifier": history_view.PAGE, "children": [*rows, *empty]}


def browser(*shown):
    window = {"role": "AXWindow", "children": [button("Page sidebar"), *shown]}
    menu = {"role": "AXMenuBar", "children": [{"role": "AXMenuItem", "title": "Page menu"}]}
    made = mock.MagicMock()
    made.desktop.tree.return_value = {"role": "AXApplication", "children": [menu, window]}
    return made


class HistoryViewTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(mock.patch.object(history_view.time, "sleep"))

    def test_only_the_history_is_read_and_not_the_sidebar_beside_it(self):
        self.assertEqual(history_view.text(browser()), "")
        self.assertEqual(history_view.titles(browser()), [])
        for shown in (panel("Page heron", "Page ibis"), page("Page heron", "Page ibis")):
            with self.subTest(role=shown["role"]):
                text = history_view.text(browser(shown))
                self.assertIn("Page heron", text)
                self.assertNotIn("sidebar", text)
                self.assertNotIn("menu", text)
                self.assertEqual(history_view.titles(browser(shown)), ["Page heron", "Page ibis"])

    def test_a_panel_over_the_page_is_what_counts(self):
        self.assertEqual(history_view.titles(browser(page("Page ibis"), panel("Page heron"))), ["Page heron"])

    def test_a_count_that_ends_in_zero_is_not_an_empty_history(self):
        for shown, expected in ((panel(count=10), False), (panel(), True), (page("Page heron"), False), (page(), True)):
            self.assertEqual(history_view.is_empty(history_view.text(browser(shown))), expected)

    def test_a_page_is_deleted_with_the_button_of_its_row(self):
        for shown in (panel("Page heron"), page("Page heron")):
            made = browser(shown)
            history_view.remove(made, "Page heron")
            made.desktop.click.assert_called_once_with(60, 30)
        with self.assertRaises(BrowserError):
            history_view.remove(browser(page("Page heron")), "Page ibis")

    def test_the_panel_closes_with_escape_and_the_page_like_a_tab(self):
        for shown, keys in ((panel(), ("escape",)), (page(), ("w", "cmd"))):
            made = browser(shown)
            open_tree, closed_tree = made.desktop.tree.return_value, browser().desktop.tree.return_value
            made.desktop.tree.side_effect = [open_tree, closed_tree]
            history_view.close_history(made)
            made.desktop.key.assert_called_once_with(*keys)

    def test_the_names_are_those_of_the_app(self):
        folder = ROOT / "Sources/ArcusisBrowser"
        sources = "".join(path.read_text(encoding="utf-8") for path in folder.glob("*.swift"))
        for identifier in (history_view.PAGE, history_view.ROW, history_page.KEEP, "history.delete-day"):
            self.assertIn(f'"{identifier}"', sources)
        resources = ROOT / "Sources/BrowserCore/Resources"
        texts = {name: json.loads((resources / f"{name}.xcstrings").read_text(encoding="utf-8"))["strings"]
                 for name in ("Panels", "Settings")}
        for text in ("Pages you visit appear here, day by day.", "No pages found", "Go to %@",
                     "Delete All from %@…", "Reopen", history_view.DELETE, history_view.SEARCH):
            self.assertIn(text, texts["Panels"])
        for text in ("Forever", "3 months", "Delete Older History", "Last hour", "Everything", "History cleared."):
            self.assertIn(text, texts["Settings"])


class ClearRangeTests(unittest.TestCase):
    def pressed(self, menu):
        """What is pressed when the question has this menu."""
        browser = mock.Mock()
        browser.element.return_value = menu
        with mock.patch.object(session, "press") as press, \
                mock.patch.object(session, "wait_until", side_effect=lambda probe, *_: probe()):
            session.choose_range(browser, "Last hour")
        return [call.args[1:] for call in press.call_args_list]

    def test_the_range_is_chosen_in_the_menu_of_the_question(self):
        self.assertEqual(self.pressed({"role": "AXPopUpButton"}),
                         [(session.CLEAR_RANGE, "AXPopUpButton"), ("Last hour", "AXMenuItem")])

    def test_a_question_without_a_menu_clears_everything(self):
        self.assertEqual(self.pressed(None), [])


class HistoryPageVisitsTests(unittest.TestCase):
    def test_the_visits_cover_three_years_and_each_day_has_its_pages(self):
        visits = history_page.three_years()
        times = [when for _, _, when in visits]
        self.assertEqual(max(times) - min(times) > 3 * 364 * 86400, True)
        self.assertEqual(sum(bool(re.fullmatch(r"Filler 1 \d+", title)) for _, title, _ in visits),
                         history_page.PAGES_A_DAY)
        self.assertEqual(len({address for address, _, _ in visits}), len(visits))


if __name__ == "__main__":
    unittest.main()
