# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Every popup must have both document focus and the complete first input."""

from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import signin_popup_rounds as scenario


class SignInRoundsTests(unittest.TestCase):
    def run_rounds(self, *, focused=True, field="code", typed=True):
        case = mock.Mock()
        case.site.wait.return_value = {"data": {"origin": case.site.other_origin}}
        case.site.state.return_value = {"focused": focused, "focus": field}
        case.popup.return_value = {"id": 17}
        case.typed.return_value = typed
        with mock.patch.multiple(scenario, ROUNDS=2, time=mock.DEFAULT, wait_until=mock.DEFAULT):
            scenario.repeat_sign_in(case)
        case.check.assert_called_once()
        case.save.assert_called_once()
        return case.check.call_args.args[1], case.typed.call_count, case.desktop.key.call_count

    def test_every_window_takes_the_first_typing(self):
        self.assertEqual(self.run_rounds(), (True, 2, 2))

    def test_a_single_miss_fails_without_retrying(self):
        for fault in ({"focused": False}, {"field": "body"}, {"typed": False}):
            with self.subTest(fault=fault):
                self.assertEqual(self.run_rounds(**fault), (False, 1, 0))
