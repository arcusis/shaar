# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the scenario says about apps that close a window in different ways. The app itself runs only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import BrowserError
import evidence
from fake_desktop import fake_desktop
from scenarios import close_window_question as scenario

WINDOW = 7
FRAME = {"x": 0, "y": 0, "width": 10, "height": 10}


class App:
    """An app with one window. What it does wrong is given by name."""

    def __init__(self, *faults):
        self.faults = faults
        self.pages, self.asks, self.open, self.runs, self.opens_tabs = [], [], True, True, True
        self.text = "" if "loses text" in faults else scenario.TEXT

    def show(self, _, layout, *, delay_ms=0):
        self.pages, self.layout = list(scenario.LAYOUTS[layout]), layout
        return WINDOW

    def close(self, *_):
        if "crashes" in self.faults:
            self.runs = self.open = False
            self.pages = []
        elif "closes at once" in self.faults:
            self.open = False
        elif "warns" in self.faults:
            self.asks = [scenario.HANGS]
        elif "waits" in self.faults:
            pass
        elif "stops working" in self.faults:
            self.opens_tabs = False
        else:
            self.asks = [page for page in self.pages if scenario.LAYOUTS[self.layout][page]]
            self.end_when_answered()

    def press(self, button):
        if "warns" in self.faults:
            self.open = button != "Close window"
            return
        self.asks = self.asks[1:] if button == scenario.LEAVE else []
        if button == scenario.LEAVE:
            self.end_when_answered()

    def end_when_answered(self):
        if not self.asks:
            self.open, self.pages = False, []


class CloseWindowTests(unittest.TestCase):
    def failed(self, name, *faults):
        """Runs this case of the scenario, and names the checks that fail."""
        app, results = App(*faults), {}

        def works(case):
            case.check("a new tab opens in the window", app.opens_tabs)

        with tempfile.TemporaryDirectory() as directory:
            browser = mock.Mock(desktop=fake_desktop())
            browser.windows.side_effect = lambda: [{"id": WINDOW}] if app.open else []
            browser.running.side_effect = lambda: 1 if app.runs else 0
            browser.window.return_value = {"id": WINDOW, "frame": FRAME}
            browser.site.state.side_effect = lambda page, timeout: {"hidden": True} if page in app.pages else None
            case = scenario.PromptCase(browser, evidence.Evidence(Path(directory)), name)
            case.check = lambda check, passed, detail="": results.setdefault(check, bool(passed)) and bool(passed)
            case.wait_sheet = lambda *_: {"role": "AXSheet"} if app.asks else None
            case.press, case.look, case.save = app.press, mock.Mock(), mock.Mock()
            case.click_page = mock.Mock()
            with mock.patch.multiple(
                    scenario, open_window=app.show, open_mini_window=app.show, close=app.close, check_works=works,
                    titles=lambda _: app.pages, click_tabs=mock.Mock(), open_page=mock.Mock(), time=mock.Mock(),
                    has_text=lambda *_, **__: app.text, click_from_corner=mock.Mock(),
                    wait_until=lambda condition, *_: condition()), \
                    mock.patch.object(scenario.open_from_other_apps, "press_red_button", app.close):
                scenario.cases()[name](case)
        self.assertTrue(results)
        return [check for check, passed in results.items() if not passed]

    def test_nothing_fails_when_every_page_asks_and_the_answer_counts(self):
        for name in scenario.cases():
            if not name.startswith(scenario.LAST_TAB):  # There the first Command-W closes only the tab.
                with self.subTest(case=name):
                    self.assertEqual(self.failed(name), [])

    def test_a_window_that_closes_without_a_question_fails_and_its_page_runs_on(self):
        self.assertEqual(self.failed("red button, one page, Stay", "closes at once"),
                         ["question 1 is on screen", "the window stays", "no page runs on without its window"])
        self.assertEqual(self.failed("red button, one page, Leave", "closes at once"),
                         ["question 1 is on screen", "no page runs on without its window"])

    def test_the_late_question_and_the_original_text_are_both_required(self):
        name = "red button, late question"
        self.assertEqual(self.failed(name, "closes at once"), ["question 1 after four seconds is on screen"])
        self.assertEqual(self.failed(name, "loses text"), ["the page that stays has its text"])

    def test_a_window_that_stays_without_a_question_must_still_work(self):
        failed = self.failed("Shift-Command-W, one page, Stay", "stops working")
        self.assertLess({"question 1 is on screen", "a new tab opens in the window", "the window closes"}, set(failed))
        self.assertNotIn("the page that stays has its text", failed)

    def test_an_app_that_ended_closed_no_window(self):
        self.assertIn("the window closes", self.failed("red button, no text", "crashes"))

    def test_every_way_has_a_control_and_both_answers(self):
        names = set(scenario.cases())
        for way in (scenario.SHORTCUT, scenario.RED_BUTTON):
            self.assertIn(f"{way}, no text", names)
            for layout in ("one page", "page behind", "two pages"):
                self.assertLessEqual({f"{way}, {layout}, Stay", f"{way}, {layout}, Leave"}, names)
        self.assertIn("red button, late question", names)
        self.assertEqual(len(names), 23)

    def test_a_window_that_waits_for_a_page_that_hangs_fails(self):
        for name in ("red button, a page that hangs", "red button, a page that hangs with developer tools"):
            self.assertEqual(self.failed(name, "waits"), ["the window closes"])
            self.assertEqual(self.failed(name, "warns"), [])

    def test_a_mini_window_asks_and_ends_its_page(self):
        stay, control = "red button of a Mini window, Stay and then Leave", "red button of a Mini window, no text"
        self.assertEqual(self.failed(stay, "closes at once"),
                         ["question 1 for Cancel is on screen", "the window stays",
                          "no page runs on without its window"])
        self.assertEqual(self.failed(control, "closes at once"), ["no page runs on without its window"])
        self.assertEqual(self.failed(stay, "loses text"), ["the page that stays has its text"])
        self.assertIn("the window closes", self.failed(stay, "stops working"))


class StepTests(unittest.TestCase):
    def test_the_red_button_is_that_of_the_window_with_the_pages(self):
        button = {"subrole": "AXCloseButton", "frame": FRAME}
        case = mock.Mock(desktop=fake_desktop())
        with mock.patch.object(scenario, "window_of_tab", return_value={"children": [{"role": "AXButton"}, button]}):
            scenario.press_red_button(case)
        case.desktop.click.assert_called_once_with(5, 5)
        with (mock.patch.object(scenario, "window_of_tab", return_value={}), self.assertRaises(BrowserError)):
            scenario.press_red_button(case)

    def test_the_click_lands_on_a_page_that_got_narrower(self):
        """The numbers are those of a real run, with the developer tools from x = 462."""
        case = mock.Mock(desktop=fake_desktop())
        case.site.state.return_value = {"boxes": {"hang": {"x": 24, "y": 147.6, "width": 300, "height": 40}}}
        scenario.click_from_corner(case, scenario.HANGS, "hang", (208, 71))
        x, y = case.desktop.click.call_args.args
        self.assertTrue(232 < x < 462 and 218.6 < y < 258.6, (x, y))
        with self.assertRaises(BrowserError):
            scenario.click_from_corner(case, scenario.HANGS, "hang", None)

    def test_nothing_is_pressed_while_another_window_is_in_front(self):
        case = mock.Mock(desktop=fake_desktop())
        case.browser.bring_window_forward.return_value = False
        with self.assertRaises(BrowserError):
            scenario.close(case, scenario.SHORTCUT, WINDOW)
        case.desktop.key.assert_not_called()

    def test_the_page_says_what_its_field_holds(self):
        page = (Path(__file__).parent / "pages/leave.html").read_text(encoding="utf-8")
        self.assertIn("draft.addEventListener('click', () => report('text', { value: draft.value }))", page)
        self.assertIn("get('title')", page)
        case = mock.Mock()
        case.site.wait.return_value = {"data": {"value": scenario.TEXT}}
        with mock.patch.object(scenario, "click_tabs"):
            self.assertEqual(scenario.has_text(case, "first"), scenario.TEXT)
        with mock.patch.object(scenario, "click_tabs", side_effect=BrowserError("no tab")):
            self.assertEqual(scenario.has_text(case, "first"), "no tab")


if __name__ == "__main__":
    unittest.main()
