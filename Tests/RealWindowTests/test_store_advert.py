# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The Add button in the extension store: an advert can cover it, and it can move while the page loads."""

from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import extensions


ADD = {"frame": {"x": 0, "y": 0, "width": 2, "height": 2}}
REFUSAL = {"frame": {"x": 10, "y": 0, "width": 2, "height": 2}}
MOVED = {"frame": {"x": 0, "y": 20, "width": 2, "height": 2}}
ADD_POINT, REFUSAL_POINT, MOVED_POINT = (1, 1), (11, 1), (1, 21)


class StoreAdvertTests(unittest.TestCase):
    def setUp(self):
        self.steps, self.clicks, self.add = mock.Mock(), [], ADD
        self.adverts, self.consent, self.strays, self.tabs = 0, False, 0, ["store"]
        self.steps.browser.close_tab.side_effect = lambda: self.tabs.pop()
        self.enterContext(mock.patch.object(extensions, "tab_count", lambda _browser: len(self.tabs)))
        self.steps.browser.desktop.click.side_effect = lambda *point: self.click(point)
        self.steps.browser.click_control.side_effect = lambda _name: self.steps.browser.desktop.click(
            *extensions.center(self.add["frame"]))
        self.enterContext(mock.patch.object(extensions, "find", self.find))
        self.enterContext(mock.patch.object(extensions, "wait_until", lambda condition, *_, **__: condition()))
        self.enterContext(mock.patch("time.sleep"))

    def find(self, _browser, name, *_roles, **_more):
        if name == extensions.REFUSALS[1]:
            return REFUSAL if self.adverts and self.tabs[-1] == "store" else None
        if name == extensions.CONSENT:
            return ADD if self.consent else None
        return self.add if name == "Add to Chrome" else None

    def click(self, point):
        self.clicks.append(point)
        if point == REFUSAL_POINT and self.strays:
            self.strays -= 1
            self.tabs.append("advert")
        elif point == REFUSAL_POINT:
            self.adverts -= 1
        elif not self.adverts:
            self.consent = True

    def test_the_advert_is_closed_until_it_is_gone(self):
        for adverts in (0, 1, 2):
            with self.subTest(clicks_that_it_takes=adverts):
                self.adverts, self.clicks = adverts, []
                self.assertEqual(extensions.open_store(self.steps), ADD)
                self.assertEqual(self.clicks, [REFUSAL_POINT] * adverts)

    def test_the_tab_of_a_click_that_hit_the_advert_is_closed_once(self):
        for strays, tabs in ((1, ["store"]), (2, ["store", "advert"])):
            with self.subTest(clicks_that_open_a_tab=strays):
                self.adverts, self.strays, self.tabs = 1, strays, ["store"]
                extensions.open_store(self.steps)
                self.assertEqual(self.tabs, tabs)

    def test_add_is_clicked_again_only_when_the_advert_took_the_click(self):
        self.adverts = 1
        self.assertTrue(extensions.press_add(self.steps))
        self.assertEqual(self.clicks, [ADD_POINT, REFUSAL_POINT, ADD_POINT])

    def test_a_dead_button_without_an_advert_stays_a_failure(self):
        self.steps.browser.desktop.click.side_effect = lambda *point: self.clicks.append(point)
        self.assertIsNone(extensions.press_add(self.steps))
        self.assertEqual(self.clicks, [ADD_POINT])

    def test_add_is_clicked_where_it_is_and_not_where_it_was_found(self):
        self.assertEqual(extensions.open_store(self.steps), ADD)
        self.add = MOVED
        self.assertTrue(extensions.press_add(self.steps))
        self.assertEqual(self.clicks, [MOVED_POINT])


if __name__ == "__main__":
    unittest.main()
