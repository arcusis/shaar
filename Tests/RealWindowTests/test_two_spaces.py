# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The second Space that some cases need is added to what Shaar saved. The app itself runs only in CI."""

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
import two_spaces


def new_user() -> dict:
    return {"version": 4, "profiles": [{"id": "P1", "name": "Personal", "tint": "lavender"}],
            "spaces": [{"id": "S1", "profileID": "P1", "name": "Personal", "symbol": "house", "tint": "lavender",
                        "tabs": [{"id": "T1"}], "selectedTabID": "T1", "folders": [{"id": "F1"}], "splits": []}],
            "selectedSpaceID": "S1"}


class TwoSpacesTests(unittest.TestCase):
    def setUp(self):
        self.folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        (self.folder / "workspace.json").write_text(json.dumps({"windows": [{"session": new_user()}]}))
        self.quit = self.enterContext(mock.patch.object(two_spaces, "quit_app"))

    def case(self, old: bool) -> mock.Mock:
        return mock.Mock(**{"browser.has_old_setup": old, "browser.data_directories.return_value": [self.folder]})

    def test_the_second_space_is_empty_and_has_a_profile_of_its_own(self):
        session = two_spaces.add_second(new_user())
        first, second = session["spaces"]
        self.assertEqual(first, new_user()["spaces"][0])
        self.assertEqual((second["name"], second["tabs"], second["folders"], second["selectedTabID"]),
                         ("Work", [], [], None))
        self.assertEqual([profile["name"] for profile in session["profiles"]], ["Personal", "Work"])
        self.assertEqual(second["profileID"], session["profiles"][1]["id"])
        self.assertEqual(session["selectedSpaceID"], "S1")
        self.assertEqual(len({"P1", "S1", second["id"], second["profileID"]}), 4)

    def test_a_session_with_both_stays_as_it_is(self):
        session = two_spaces.add_second(new_user())
        self.assertEqual(two_spaces.add_second(session), session)

    def test_the_app_starts_again_with_both(self):
        case, action = self.case(old=False), mock.Mock()
        two_spaces.with_two_spaces(action)(case)
        self.assertEqual([call[0] for call in case.browser.method_calls],
                         ["start_clean", "data_directories", "launch"])
        self.quit.assert_called_once_with(case)
        action.assert_called_once_with(case)
        self.assertFalse((self.folder / "workspace.json").exists())
        saved = json.loads((self.folder / "session.json").read_text())
        self.assertEqual([space["name"] for space in saved["spaces"]], ["Personal", "Work"])

    def test_the_last_release_has_both_and_is_not_restarted(self):
        case, action = self.case(old=True), mock.Mock()
        two_spaces.with_two_spaces(action)(case)
        self.assertEqual([call[0] for call in case.browser.method_calls], ["start_clean"])
        self.quit.assert_not_called()
        action.assert_called_once_with(case)


if __name__ == "__main__":
    unittest.main()
