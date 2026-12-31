# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A long scenario is cut into files that run as jobs of their own. Together they run every case exactly once."""

from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import (fullscreen_rounds, fullscreen_rounds_more, webkit_engine_change,
                       webkit_engine_change_more, webkit_page_media, webkit_pages)


class SplitScenarioTests(unittest.TestCase):
    def test_the_two_files_of_the_fullscreen_rounds_cover_every_place(self):
        ran = []

        def rounds(browser, evidence, place):
            ran.append(place.name)
            return mock.Mock()

        with mock.patch.object(fullscreen_rounds, "Rounds", rounds):
            for scenario in (fullscreen_rounds, fullscreen_rounds_more):
                scenario.run(mock.Mock(), mock.Mock())
        self.assertEqual(ran, [place.name for place in fullscreen_rounds.PLACES])

    def test_the_two_files_of_the_web_engine_pages_cover_every_case(self):
        ran = []

        def run_cases(browser, evidence, cases):
            ran.extend(cases)

        with mock.patch.object(webkit_pages, "run_cases", run_cases), \
                mock.patch.object(webkit_pages, "takes_player_sites", return_value=True):
            for scenario in (webkit_pages, webkit_page_media):
                scenario.run(mock.Mock(), mock.Mock())
        first = ["clearing before a page used WebKit", "how long clearing takes without a page"]
        self.assertEqual(sorted(ran), sorted([*first, *webkit_pages.SITE_CASES]))
        self.assertLessEqual(set(webkit_pages.MEDIA), set(webkit_pages.SITE_CASES))


    def test_the_two_files_of_the_web_engine_change_cover_every_case(self):
        ran = []

        def run_cases(browser, evidence, cases):
            ran.extend(cases)

        with mock.patch.object(webkit_engine_change, "run_cases", run_cases), \
                mock.patch.object(webkit_engine_change, "takes_player_sites", return_value=True):
            for scenario in (webkit_engine_change, webkit_engine_change_more):
                scenario.run(mock.Mock(), mock.Mock())
        self.assertEqual(len(ran), len(set(ran)))
        self.assertEqual(sorted(ran), sorted(webkit_engine_change.CASES))
        self.assertLessEqual(set(webkit_engine_change.MORE), set(webkit_engine_change.CASES))


if __name__ == "__main__":
    unittest.main()
