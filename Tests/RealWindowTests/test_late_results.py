# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.


import sys
from pathlib import Path
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import late_results_typing as typing


class LateResultsTests(unittest.TestCase):
    def test_missing_letters_even_when_replaced(self):
        self.assertEqual(typing.lost("abcd", "abcd"), 0)
        self.assertEqual(typing.lost("abcd", "acxd"), 1)
        self.assertEqual(typing.lost("aaa", ""), 3)

    def test_only_visits_during_typing_to_this_tab_count(self):
        rows = [(1, "front", "x"), (2, "front", "a"), (3, "front", "a"),
                (3, "back", "b"), (5, "front", "z")]
        self.assertEqual(typing.visits(rows, "front", 2, 4), 1)

    def test_saved_title_matches_the_visit_and_sequence(self):
        rows = [(1, "front", "url&tick=1", "Typing front 1"),
                (2, "front", "url&tick=2", "Typing front 1"),
                (3, "front", "url&tick=3", "Typing front 3")]
        self.assertEqual(typing.saved_titles(rows, "front", 1, 2), 1)

    def test_weak_control_cannot_hide_a_lost_letter(self):
        self.assertEqual(typing.verdict(False, 0, 0), "fail")
        self.assertEqual(typing.verdict(True, 1, 20), "not tested")
        self.assertEqual(typing.verdict(True, 20, 1), "not tested")
        self.assertEqual(typing.verdict(True, 2, 2), "pass")
        self.assertEqual(typing.verdict(True, 2, 2, active=False), "not tested")
        self.assertEqual(typing.verdict(False, 2, 2, active=False), "fail")

    def test_bursts_read_prefixes_and_the_full_address(self):
        address = typing.address("http://127.0.0.1:49168", "target10")
        self.assertTrue(50 <= len(address) <= 60)
        self.assertEqual("".join(typing.chunks(address, "bursts")), address)
        self.assertGreater(len(typing.chunks(address, "bursts")), 2)
