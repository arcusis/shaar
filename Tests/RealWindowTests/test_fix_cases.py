# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The cases for links, Mini windows, page shortcuts and setup see the faults that they were written for."""

from __future__ import annotations

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts" / "real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))

from browser import BrowserError
import evidence
from fake_desktop import fake_desktop
from scenarios import links_and_mini_windows, open_from_other_apps, page_keyboard, setup_clicks, tab_order
import steps


FRAME = {"x": 0, "y": 0, "width": 300, "height": 200}


class FixCaseTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.enterContext(mock.patch("time.sleep"))
        app = mock.Mock(desktop=fake_desktop(), pid=7)
        self.case = steps.Case(app, evidence.Evidence(Path(directory.name)), "case")
        self.case.look = self.case.shoot = mock.Mock(return_value=Path("picture.png"))

    def results(self):
        return {item.name: item.status for item in self.case.evidence.checks}

    def front(self, *titles):
        self.case.browser.ordinary_windows.return_value = [{"title": title} for title in titles]
        self.case.desktop.session.return_value = {"frontmostPID": 7}
        links_and_mini_windows.check_in_front(self.case, "in front", "link", 0)
        return self.results()["in front"]

    def test_a_link_behind_the_browser_window_fails(self):
        with mock.patch.object(links_and_mini_windows, "SETTLE", 0):
            self.assertEqual(self.front("Mini window", "Shaar"), "pass")
            self.assertEqual(self.front("Shaar", "Mini window"), "fail")

    def test_a_page_that_still_reports_has_not_ended(self):
        with mock.patch.object(links_and_mini_windows, "PATIENCE", 0):
            self.case.site.wait.return_value = {"event": "state"}
            self.assertFalse(links_and_mini_windows.page_ends(self.case, "gull"))
            self.case.site.wait.return_value = None
            self.assertTrue(links_and_mini_windows.page_ends(self.case, "gull"))

    def test_settings_at_another_section_is_not_privacy(self):
        for selected, expected in ((None, False), (True, True)):
            self.case.browser.element.return_value = {"identifier": page_keyboard.PRIVACY, "selected": selected}
            with mock.patch.multiple(page_keyboard, cancel_question=mock.DEFAULT, close_settings=mock.DEFAULT), \
                    mock.patch.object(page_keyboard, "wait_until", side_effect=lambda probe, *_: probe()):
                self.assertEqual(page_keyboard.opens_privacy(self.case), expected)

    def close_privacy(self, question, cancel_works=True):
        """Settings with the question about the history in front. Command-W works only without the question."""
        shown = {page_keyboard.PRIVACY, question}

        def click(name):
            self.assertEqual(name, "Cancel")
            if cancel_works:
                shown.discard(question)

        def close_settings(_):
            self.assertNotIn(question, shown)
            shown.clear()

        self.case.browser.element.side_effect = lambda text: {"selected": True} if text in shown else None
        self.case.browser.click_control.side_effect = click
        with mock.patch.multiple(page_keyboard, close_settings=close_settings, wait_until=lambda probe, *_: probe()):
            self.assertTrue(page_keyboard.opens_privacy(self.case))
        return shown

    def test_the_question_about_the_history_is_answered_before_settings_close(self):
        for question in page_keyboard.QUESTIONS:
            with self.subTest(question=question):
                self.assertEqual(self.close_privacy(question), set())

    def test_a_question_that_stays_open_stops_the_case(self):
        with self.assertRaises(BrowserError):
            self.close_privacy(page_keyboard.QUESTIONS[0], cancel_works=False)

    def test_each_keyboard_case_starts_with_a_new_profile(self):
        with mock.patch.object(page_keyboard, "run_cases") as run_cases:
            page_keyboard.run(self.case.browser, self.case.evidence)
        cases = run_cases.call_args.args[2]
        self.assertEqual(len(cases), 3)
        for action in cases.values():
            self.case.browser.start_clean.side_effect = BrowserError("started")
            with self.assertRaisesRegex(BrowserError, "started"):
                action(self.case)

    def test_a_paste_that_keeps_the_style_or_does_nothing_fails(self):
        plain, bold = ({"text": page_keyboard.WORD, "bold": value} for value in (False, True))
        with mock.patch.object(page_keyboard, "pasted", side_effect=[bold, bold, None]):
            page_keyboard.paste(self.case)
        self.assertEqual(list(self.results().values()), ["pass", "fail", "fail"])
        self.case.evidence.checks.clear()
        with mock.patch.object(page_keyboard, "pasted", side_effect=[bold, plain, plain]):
            page_keyboard.paste(self.case)
        self.assertEqual(list(self.results().values()), ["pass"] * 3)

    def test_an_error_beside_default_fails(self):
        for shown, expected in (({"Default"}, "pass"), ({"Default", open_from_other_apps.DEFAULT_ERROR}, "fail"),
                                (set(), "fail")):
            self.case.browser.element.side_effect = lambda text, shown=shown: {"value": text} if text in shown else None
            with mock.patch.multiple(open_from_other_apps, open_settings=mock.DEFAULT, close_settings=mock.DEFAULT,
                                     answer_default_browser=mock.DEFAULT, dismiss_app_alerts=mock.DEFAULT,
                                     wait_until=lambda probe, *_: probe()):
                open_from_other_apps.make_default(self.case)
            self.assertEqual(self.results()["Settings shows no error after Shaar became the default browser"], expected)

    def test_only_the_green_of_the_panel_counts_as_green(self):
        self.assertTrue(all(map(setup_clicks.is_green, ([19, 68, 51], [7, 55, 39]))))
        self.assertFalse(any(map(setup_clicks.is_green, ([255, 255, 255], [40, 40, 40], [0, 0, 0]))))

    def test_control_tab_without_a_floating_document_fails(self):
        self.case.browser.floating_windows.return_value = []
        self.case.browser.keyboard_window.return_value = {"frame": FRAME}
        with mock.patch.multiple(tab_order, click_tabs=mock.DEFAULT, back_to=mock.DEFAULT,
                                 on_screen=mock.Mock(return_value=None),
                                 comes_on_screen=mock.Mock(return_value=True), wait_until=lambda probe, *_: probe()):
            tab_order.floating_document(self.case)
        self.assertEqual(set(self.results().values()), {"fail"})


if __name__ == "__main__":
    unittest.main()
