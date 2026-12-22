# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the hidden-page scenario decides from the reports of a page. The app itself runs only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from browser import BrowserError
import evidence
from scenarios import hidden_pages
from steps import Case


class FakeSite:
    """Pages that report four times a second in view and once a second out of view, on a clock of their own."""

    def __init__(self):
        self.now = 0.0
        self.pages = {}

    def show(self, page, hidden, pictures_per_second):
        self.pages[page] = (hidden, pictures_per_second)

    def state(self, page, timeout=5):
        return {"hidden": self.pages[page][0]} if page in self.pages else None

    def events(self, page, event=None, since=0.0):
        if page not in self.pages:
            return []
        hidden, rate = self.pages[page]
        step = 1.0 if hidden else 0.25
        times = [since + step * number for number in range(int((self.now - since) / step) + 1)]
        return [{"state": {"hidden": hidden}, "data": {"pictures": int(at * rate)}} for at in times]


class HiddenPagesTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.site = FakeSite()
        self.evidence = evidence.Evidence(Path(directory.name))
        self.browser = mock.Mock(site=self.site)
        self.case = Case(self.browser, self.evidence, "case")
        for name, replacement in (("time.sleep", self.sleep), ("time.monotonic", lambda: self.site.now),
                                  ("builtins.print", mock.Mock())):
            patcher = mock.patch(name, replacement)
            patcher.start()
            self.addCleanup(patcher.stop)

    def sleep(self, seconds):
        self.site.now += seconds

    def statuses(self):
        return [item.status for item in self.evidence.checks]

    def test_a_page_in_view_draws(self):
        self.site.show("page", hidden=False, pictures_per_second=60)
        hidden_pages.check_draws(self.case, "page", "now")
        self.assertEqual(self.statuses(), [evidence.PASS])

    def test_a_page_in_view_that_stands_still_or_says_hidden_fails(self):
        for hidden, rate in ((False, 0), (True, 60)):
            with self.subTest(hidden=hidden, rate=rate):
                self.site.show("page", hidden, rate)
                hidden_pages.check_draws(self.case, "page", "now")
                self.assertEqual(self.statuses()[-1], evidence.FAIL)

    def test_a_hidden_page_that_stands_still_rests(self):
        self.site.show("page", hidden=True, pictures_per_second=0)
        hidden_pages.check_rests(self.case, "page", "away")
        self.assertEqual(self.statuses(), [evidence.PASS])

    def test_a_hidden_page_that_goes_on_drawing_fails(self):
        self.site.show("page", hidden=True, pictures_per_second=1)
        hidden_pages.check_rests(self.case, "page", "away")
        self.assertEqual(self.statuses(), [evidence.FAIL])

    def test_a_page_out_of_view_that_stays_visible_fails(self):
        self.site.show("page", hidden=False, pictures_per_second=0)
        hidden_pages.check_rests(self.case, "page", "away")
        self.assertEqual(self.statuses(), [evidence.FAIL])

    def test_a_page_that_says_nothing_neither_draws_nor_rests(self):
        hidden_pages.check_draws(self.case, "page", "now")
        hidden_pages.check_rests(self.case, "page", "away")
        self.assertEqual(self.statuses(), [evidence.FAIL, evidence.FAIL])

    def test_the_control_passes_only_while_the_hidden_page_goes_on(self):
        for rate, expected in ((1, evidence.PASS), (0, evidence.FAIL)):
            with self.subTest(rate=rate):
                self.site.show(hidden_pages.PAGE, hidden=True, pictures_per_second=rate)
                hidden_pages.counts_behind_another_tab(self.case)
                self.assertEqual(self.statuses()[-1], expected)

    def run_split_view(self, right, ends=True):
        """Control-Shift-= opens the split, and Separate from Split in the pane menu ends it."""
        shown = {"left": (False, 60), "right": (False, 60)}
        self.site.pages = {**shown, "left": (True, 0)}
        panes = []

        def open_split(*_):
            self.site.pages = shown
            panes.append("Pane options")

        def press(_, name, *_roles):
            if name == "Separate from Split" and ends:
                self.site.pages = {**shown, "right": right}
                panes.clear()

        self.browser.desktop.key.side_effect = open_split
        self.browser.element.side_effect = lambda name: name in panes
        self.case.look = mock.Mock()
        with mock.patch.object(hidden_pages, "press", press):
            hidden_pages.split_view(self.case)

    def test_after_split_view_exactly_one_page_draws(self):
        for right, expected in (((True, 0), evidence.PASS), ((False, 60), evidence.FAIL), ((True, 1), evidence.FAIL)):
            with self.subTest(right=right):
                self.run_split_view(right)
                self.assertEqual(self.statuses()[-1], expected)
                self.assertEqual(self.statuses()[-4:-1], [evidence.PASS] * 3)

    def test_a_split_that_stays_open_fails(self):
        self.run_split_view((True, 0), ends=False)
        self.assertEqual(self.statuses()[-2:], [evidence.FAIL] * 2)

    def test_a_shortcut_that_hides_nothing_stops_the_case(self):
        self.browser.windows.return_value = [{"id": 1}]
        with self.assertRaises(BrowserError), hidden_pages.app_hidden(self.browser):
            self.fail("the case went on")

    def test_only_a_page_inside_the_account_window_counts(self):
        window = {"frame": {"x": 100, "y": 100, "width": 520, "height": 680}}
        text = [{"role": "AXStaticText", "value": "Sign in"}]
        inside = {"role": "AXWebArea", "frame": {"x": 100, "y": 180, "width": 520, "height": 600}, "children": text}
        behind = {"role": "AXWebArea", "frame": {"x": 0, "y": 80, "width": 1024, "height": 700}, "children": text}
        empty = {**inside, "children": []}
        for shown, expected in (([behind, inside], inside), ([behind], None), ([empty], None)):
            with self.subTest(expected=expected), mock.patch.object(hidden_pages, "nodes", return_value=shown):
                self.assertEqual(hidden_pages.web_area(self.case, window), expected)

    def test_every_case_starts_with_a_new_profile(self):
        with mock.patch.object(hidden_pages, "run_cases") as cases:
            hidden_pages.run(self.browser, self.evidence)
        names = cases.call_args.args[2]
        self.assertEqual(len(names), 10)
        self.assertIn("page that goes on behind another tab", names)


if __name__ == "__main__":
    unittest.main()
