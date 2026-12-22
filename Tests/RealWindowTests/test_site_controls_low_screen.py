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
import evidence
from scenarios import site_controls_low_screen as scenario
import steps

SITE = "localhost:49227"
SCREEN = {"x": 0, "y": 31, "width": 1024, "height": 674}
BUTTON = {"x": 958, "y": 33, "width": 28, "height": 28}
CONTENTS = 775  # From the name of the site to the last entry.


class App:
    """The panel on a hosted Mac. The measured one of 0.3.4 cuts off its contents at both ends."""

    def __init__(self, top, height, name, end, answers=True):
        self.frame = {"x": 612, "y": top, "width": 346, "height": height}
        self.name, self.end, self.answers = name, end, answers
        self.offset, self.opened, self.clicks = 0, False, []

    def tree(self, pid):
        last = self.name + CONTENTS - 16 - self.offset
        texts = [{"role": "AXHeading", "label": SITE, "frame": self.row(self.name)},
                 {"role": "AXButton", "identifier": scenario.LAST_ENTRY, "frame": self.row(last)}]
        return {"children": [{"role": "AXPopover", "frame": self.frame, "children": texts}]}

    @staticmethod
    def row(y):
        return {"x": 641, "y": y, "width": 288, "height": 16}

    def scroll(self, x, y, pixels):
        self.offset = min(self.end, self.offset - pixels)

    def click(self, x, y):
        self.clicks.append((x, y))
        self.opened = self.answers

    def visible_area(self):
        return SCREEN


def old_panel():
    return App(top=31, height=679, name=-16, end=0)


def new_panel(answers=True):
    return App(top=61, height=646, name=90, end=171, answers=answers)


class SiteControlsLowScreenTests(unittest.TestCase):
    def results(self, app):
        browser = mock.Mock(desktop=app, pid=1)
        browser.site.origin = f"http://{SITE}"
        browser.control.return_value = {"frame": BUTTON}
        browser.element.side_effect = lambda text: app.opened
        with tempfile.TemporaryDirectory() as directory, mock.patch("builtins.print"), \
                mock.patch.object(scenario, "time"), mock.patch.object(steps.Case, "look"), \
                mock.patch.object(scenario, "wait_until", lambda condition, *_: condition()):
            record = evidence.Evidence(Path(directory))
            scenario.reach_the_last_entry(steps.Case(browser, record, "case"))
        return {check.name: check.status for check in record.checks}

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

    def test_the_texts_are_those_of_the_app(self):
        def text(table, key, language):
            strings = json.loads((ROOT / f"Sources/BrowserCore/Resources/{table}.xcstrings").read_text())["strings"]
            return strings[key]["localizations"][language]["stringUnit"]["value"]

        self.assertEqual(text("Shell", "Show site controls for this page", "he"), scenario.HEBREW_BUTTON)
        self.assertEqual(text("Shell", scenario.RELOAD, "en"), scenario.RELOAD)
        for language, label in scenario.CLOSE_INSPECTOR.items():
            self.assertEqual(text("Inspector", "Close Inspector", language), label)


if __name__ == "__main__":
    unittest.main()
