# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the real-window test judges the panel of the site controls. The app itself runs only in CI."""

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from browser import BrowserError
import evidence
from scenarios import clear_site_data, site_controls_low_screen as scenario
import site_controls
import steps

SITE = "localhost:49227"
RESTART = "Reload this page in a new renderer process"
SCREEN = {"x": 0, "y": 31, "width": 1024, "height": 674}
BUTTON = {"x": 958, "y": 33, "width": 28, "height": 28}
CONTENTS = 775  # From the name of the site to the last entry.


class App:
    """The panel on a hosted Mac. The measured one of 0.3.4 cuts off its contents at both ends."""

    def __init__(self, top, height, name, end, answers=True, scrolls=False):
        self.frame = {"x": 612, "y": top, "width": 346, "height": height}
        self.name, self.end, self.answers, self.scrolls = name, end, answers, scrolls
        self.offset, self.opened, self.clicks = 0, False, []

    def tree(self, pid):
        last = self.name + CONTENTS - 16 - self.offset
        title = {"role": "AXHeading", "label": SITE, "frame": self.row(self.name)}
        entries = [{"role": "AXButton", "identifier": scenario.LAST_ENTRY, "frame": self.row(last)},
                   {"role": "AXButton", "label": scenario.RELOAD, "frame": self.row(last - 212)},
                   {"role": "AXButton", "label": clear_site_data.CLEAR_ALL_SITE_DATA, "frame": self.row(last - 91)},
                   {"role": "AXButton", "label": RESTART, "frame": self.row(last - 60)}]
        if self.scrolls:
            top = self.name + 40
            area = {"x": 625, "y": top, "width": 320, "height": self.frame["y"] + self.frame["height"] - 13 - top}
            entries = [{"role": "AXScrollArea", "frame": area, "children": entries}]
        return {"children": [{"role": "AXPopover", "frame": self.frame, "children": [title, *entries]}]}

    @staticmethod
    def row(y):
        return {"x": 641, "y": y, "width": 288, "height": 16}

    def scroll(self, x, y, pixels):
        self.offset = min(self.end, max(0, self.offset - pixels))

    def click(self, x, y):
        self.clicks.append((x, y))
        self.opened = self.answers

    def visible_area(self):
        return SCREEN


def old_panel():
    return App(top=31, height=679, name=-16, end=0)


def new_panel(answers=True):
    return App(top=61, height=646, name=90, end=190, answers=answers, scrolls=True)


class KeyApp(App):
    """The panel above a page that notes its keys. The faulty one leaves the panel open and lets the key through."""

    def __init__(self, closes=True, swallows=True, stays_deaf=False):
        super().__init__(top=61, height=646, name=90, end=190, scrolls=True)
        self.closes, self.swallows, self.stays_deaf = closes, swallows, stays_deaf
        self.shown, self.was_shown, self.events = False, False, []

    def tree(self, pid):
        return super().tree(pid) if self.shown else {"children": []}

    def show(self, *_):
        self.shown = self.was_shown = True

    def key(self, name, modifiers=""):
        if modifiers == "cmd":
            self.events.append("load")
        elif not (self.shown and self.swallows) and not (self.was_shown and self.stays_deaf):
            self.events.append("keydown")
        self.shown = self.shown and not self.closes


class SiteControlsLowScreenTests(unittest.TestCase):
    def setUp(self):
        for module in (scenario, site_controls):
            for name, value in {"time": mock.Mock(), "wait_until": lambda condition, *_: condition()}.items():
                self.replace(module, name, value)
        self.replace(steps.Case, "look", mock.Mock())

    def replace(self, target, name, value):
        patch = mock.patch.object(target, name, value)
        patch.start()
        self.addCleanup(patch.stop)

    def results(self, app):
        browser = mock.Mock(desktop=app, pid=1)
        browser.site.origin = f"http://{SITE}"
        browser.control.return_value = {"frame": BUTTON}
        browser.element.side_effect = lambda text: app.opened
        with tempfile.TemporaryDirectory() as directory, mock.patch("builtins.print"):
            record = evidence.Evidence(Path(directory))
            scenario.reach_the_last_entry(steps.Case(browser, record, "case"))
        return {check.name: check.status for check in record.checks}

    def key_results(self, app, action):
        def new_events(page, kind, since):
            found, app.events = [{"data": {"key": "Escape"}} for event in app.events if event == kind], []
            return found

        self.replace(scenario, "open_page", mock.Mock())
        browser = mock.Mock(desktop=app, pid=1)
        browser.click_control.side_effect = app.show
        browser.site.origin = f"http://{SITE}"
        browser.site.events.side_effect = new_events
        browser.site.wait.side_effect = lambda page, kind, since, timeout: new_events(page, kind, since)
        browser.keyboard_state.return_value = {}
        with tempfile.TemporaryDirectory() as directory, mock.patch("builtins.print"):
            record = evidence.Evidence(Path(directory))
            action(steps.Case(browser, record, "case"))
        return [check.status == evidence.PASS for check in record.checks]

    def test_escape_has_to_close_the_panel_and_only_the_next_one_is_for_the_page(self):
        for action in (scenario.escape_from_the_page, scenario.escape_from_the_panel):
            for app, expected in ((KeyApp(), [True, True, True]),
                                  (KeyApp(closes=False, swallows=False), [False, False, True]),
                                  (KeyApp(swallows=False), [True, False, True]),
                                  (KeyApp(stays_deaf=True), [True, True, False])):
                with self.subTest(action=action.__name__, app=vars(app)):
                    self.assertEqual(self.key_results(app, action), expected)

    def test_a_reload_has_to_close_the_panel(self):
        for app, expected in ((KeyApp(), [True, True]), (KeyApp(closes=False), [True, False])):
            with self.subTest(expected=expected):
                self.assertEqual(self.key_results(app, scenario.reload_from_the_keyboard), expected)

    def test_a_page_that_never_notes_escape_proves_nothing(self):
        app = KeyApp()
        app.was_shown = app.stays_deaf = True
        with self.assertRaises(BrowserError):
            self.key_results(app, scenario.escape_from_the_page)

    def test_the_panel_of_0_3_4_loses_both_ends(self):
        app = old_panel()
        self.assertEqual(self.results(app), {
            "the whole panel is on the screen": evidence.PASS,
            "the name of the site is in the panel": evidence.FAIL,
            "the name of the site stays in its place": evidence.PASS,
            "the wheel brings the last entry into the panel": evidence.FAIL,
        })
        self.assertEqual(app.clicks, [], "The Dock lies there")

    def test_a_panel_that_scrolls_passes(self):
        results = self.results(new_panel())
        self.assertEqual(len(results), 5)
        self.assertEqual(set(results.values()), {evidence.PASS})

    def reload_results(self, app):
        """Reload is 212 points above the last entry, in all versions."""
        self.replace(scenario, "open_page", mock.Mock())
        browser = mock.Mock(desktop=app, pid=1)
        browser.site.wait.side_effect = lambda *_, **__: app.opened
        with tempfile.TemporaryDirectory() as directory, mock.patch("builtins.print"):
            record = evidence.Evidence(Path(directory))
            scenario.reload_works(steps.Case(browser, record, "case"))
        return [check.status == evidence.PASS for check in record.checks]

    def test_reload_may_need_the_wheel_but_has_to_come_into_view(self):
        # As with engine 72, where Reload is at 723.
        longer = {"top": 61, "height": 646, "name": 176, "end": 276, "scrolls": True}
        for app, turned, expected in ((old_panel(), False, [True, True]), (new_panel(), False, [True, True]),
                                      (App(**longer), True, [True, True]),
                                      (App(**longer, answers=False), True, [True, False]),
                                      (App(**{**longer, "end": 0}), False, [False])):
            with self.subTest(app=vars(app)):
                self.assertEqual(self.reload_results(app), expected)
                self.assertEqual(app.offset > 0, turned)

    def test_a_click_without_an_effect_fails(self):
        results = self.results(new_panel(answers=False))
        self.assertEqual(results["a click on the last entry opens the inspector"], evidence.FAIL)

    def test_a_panel_that_reaches_over_the_screen_fails(self):
        app = new_panel()
        app.frame["height"] = 700
        self.assertEqual(self.results(app)["the whole panel is on the screen"], evidence.FAIL)

    def test_a_high_screen_is_no_pass(self):
        app = App(top=61, height=900, name=90, end=0)
        self.assertEqual(self.results(app), {"the panel is lower than its contents": evidence.NOT_TESTED})

    def click(self, app, text):
        site_controls.click_entry(steps.Case(mock.Mock(desktop=app, pid=1), mock.Mock(), "case"), text)

    def test_an_entry_out_of_view_is_scrolled_to_before_the_click(self):
        for text in (clear_site_data.CLEAR_ALL_SITE_DATA, RESTART, scenario.LAST_ENTRY):
            with self.subTest(text=text):
                app = new_panel()
                self.click(app, text)
                (place,) = app.clicks
                self.assertGreater(app.offset, 0)
                self.assertTrue(130 < place[1] < 694, place)

    def test_an_entry_above_the_view_is_reached_too(self):
        app = App(top=561, height=140, name=580, end=660, scrolls=True)
        app.offset = 660
        self.click(app, clear_site_data.CLEAR_ALL_SITE_DATA)
        self.assertTrue(620 < app.clicks[0][1] < 688, app.clicks)

    def test_an_entry_that_0_3_4_cuts_off_in_part_is_clicked_where_it_shows(self):
        app = old_panel()
        self.click(app, RESTART)
        self.assertEqual(app.clicks, [(785, 690)])

    def test_an_entry_that_never_comes_into_view_is_not_clicked(self):
        app = old_panel()
        with self.assertRaises(BrowserError):
            self.click(app, scenario.LAST_ENTRY)
        self.assertEqual(app.clicks, [])

    def test_role_filter_selects_permission_switch_instead_of_static_label(self):
        label_frame = {"x": 700, "y": 200, "width": 100, "height": 18}
        switch_frame = {"x": 860, "y": 200, "width": 32, "height": 18}
        popover = {
            "role": "AXPopover",
            "frame": {"x": 680, "y": 100, "width": 240, "height": 300},
            "children": [
                {"role": "AXStaticText", "value": "Notifications", "frame": label_frame},
                {"role": "AXCheckBox", "identifier": "site-permission-notifications",
                 "label": "Notifications", "frame": switch_frame},
            ],
        }
        self.assertEqual(site_controls.entry(popover, "Notifications", "AXCheckBox", "AXSwitch")[0], switch_frame)
        self.assertEqual(
            site_controls.entry(popover, "site-permission-notifications", "AXCheckBox", "AXSwitch")[0], switch_frame)

    def test_the_texts_are_those_of_the_app(self):
        def text(table, key, language):
            strings = json.loads((ROOT / f"Sources/BrowserCore/Resources/{table}.xcstrings").read_text())["strings"]
            return strings[key]["localizations"][language]["stringUnit"]["value"]

        self.assertEqual(text("Shell", "Show site controls for this page", "he"), scenario.HEBREW_BUTTON)
        self.assertEqual(text("Shell", scenario.RELOAD, "en"), scenario.RELOAD)
        for label in (clear_site_data.CLEAR_COOKIES, clear_site_data.CLEAR_ALL_SITE_DATA):
            self.assertEqual(text("Shell", label, "en"), label)
        for language, label in scenario.CLOSE_INSPECTOR.items():
            self.assertEqual(text("Inspector", "Close Inspector", language), label)


if __name__ == "__main__":
    unittest.main()
