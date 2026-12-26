# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The Add button in the extension store: an advert can cover it, and it can move while the page loads."""

from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import extensions, install_notice, large_upgrade, website_pictures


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
        for adverts in (0, 1, 2, extensions.MAX_REFUSALS):
            with self.subTest(clicks_that_it_takes=adverts):
                self.adverts, self.clicks = adverts, []
                self.assertEqual(extensions.open_store(self.steps), ADD)
                self.assertEqual(self.clicks, [REFUSAL_POINT] * adverts)

    def test_after_a_miss_the_store_is_checked_again(self):
        self.adverts, self.strays = 2, 1
        self.assertEqual(extensions.open_store(self.steps), ADD)
        self.assertEqual(self.tabs, ["store"])
        self.assertEqual(self.clicks, [REFUSAL_POINT] * 3)

    def test_a_second_stray_tab_stops_the_case_without_closing_more_tabs(self):
        self.adverts, self.strays = 1, 2
        self.assertFalse(extensions.install(self.steps))
        self.assertEqual(self.tabs, ["store", "advert"])
        self.steps.browser.close_tab.assert_called_once()
        self.assertIn("opened another tab", self.steps.not_tested.call_args.args[1])

    def test_a_persistent_advert_is_reported_instead_of_clicking_through_it(self):
        self.adverts = extensions.MAX_REFUSALS + 1
        self.assertFalse(extensions.install(self.steps))
        self.assertEqual(self.clicks, [REFUSAL_POINT] * extensions.MAX_REFUSALS)
        self.steps.not_tested.assert_called_once_with(
            "install", f"the store's advert is still visible after {extensions.MAX_REFUSALS} clicks")
        self.steps.check.assert_not_called()

    def test_an_advert_that_appears_on_add_must_also_go_away_before_retrying(self):
        self.adverts = extensions.MAX_REFUSALS + 1
        with self.assertRaisesRegex(extensions.StoreUnavailable, "advert is still visible"):
            extensions.press_add(self.steps)
        self.assertEqual(self.clicks, [ADD_POINT] + [REFUSAL_POINT] * extensions.MAX_REFUSALS)

    def test_add_is_clicked_again_only_when_the_advert_took_the_click(self):
        self.adverts = 2
        self.assertTrue(extensions.press_add(self.steps))
        self.assertEqual(self.clicks, [ADD_POINT, REFUSAL_POINT, REFUSAL_POINT, ADD_POINT])

    def test_a_dead_button_without_an_advert_stays_a_failure(self):
        self.steps.browser.desktop.click.side_effect = lambda *point: self.clicks.append(point)
        self.assertIsNone(extensions.press_add(self.steps))
        self.assertEqual(self.clicks, [ADD_POINT])

    def test_an_advert_on_both_add_clicks_is_reported_without_a_third_click(self):
        def intercept(point):
            self.adverts = int(point == ADD_POINT)
            self.clicks.append(point)

        self.click = intercept
        self.assertFalse(extensions.install(self.steps))
        self.assertEqual(self.clicks, [ADD_POINT, REFUSAL_POINT] * 2)
        self.assertIn("advert returned", self.steps.not_tested.call_args.args[1])

    def test_other_store_scenarios_report_the_obstruction(self):
        self.adverts = 100
        self.assertFalse(install_notice.store_is_ready(self.steps, "approval"))
        with mock.patch.object(large_upgrade, "open_white_page", return_value={"background": extensions.WHITE}):
            self.assertFalse(large_upgrade.add_extension(self.steps))
        with mock.patch.object(website_pictures, "EXTENSIONS", {"one": extensions.STORE}):
            website_pictures.install_extensions(self.steps)
        reasons = [item.args[1] for item in self.steps.not_tested.call_args_list]
        self.assertEqual(len(reasons), 3)
        for reason in reasons:
            self.assertIn("advert is still visible", reason)

    def test_add_is_clicked_where_it_is_and_not_where_it_was_found(self):
        self.assertEqual(extensions.open_store(self.steps), ADD)
        self.add = MOVED
        self.assertTrue(extensions.press_add(self.steps))
        self.assertEqual(self.clicks, [MOVED_POINT])


if __name__ == "__main__":
    unittest.main()
