# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The invented Arc sidebar and how the scenario reads what was saved. The app itself runs only in CI."""

from pathlib import Path
import sys
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from browser import BrowserError
from desktop import DesktopError
from scenarios import arc_import


class SidebarTests(unittest.TestCase):
    def test_every_listed_child_is_in_the_file(self):
        main = arc_import.sidebar("http://127.0.0.1:9")["sidebar"]["containers"][1]
        items = {item["id"]: item for item in main["items"] if isinstance(item, dict)}
        listed = [child for item in items.values() for child in item.get("childrenIds", [])]
        self.assertEqual(len(listed), len(set(listed)))
        self.assertLessEqual(set(listed), set(items))
        spaces = [item for item in main["spaces"] if isinstance(item, dict)]
        self.assertEqual([item["title"] for item in spaces], list(arc_import.SPACES))
        self.assertLessEqual({item["containerIDs"][1] for item in spaces}, set(items))

    def test_a_saved_tab_is_named_with_its_folders(self):
        folders = [{"id": "A", "name": "Outside"}, {"id": "B", "name": "Raised", "parentID": "A"}]
        tabs = [{"title": "Page plan"}, {"title": "Page beds", "folderID": "B"}]
        self.assertEqual(arc_import.tree_of({"folders": folders, "tabs": tabs}),
                         {"Page plan": "", "Page beds": "Outside / Raised"})


class PlaceTests(unittest.TestCase):
    def test_it_runs_only_on_a_mac_of_github(self):
        with mock.patch.dict("os.environ", {"GITHUB_ACTIONS": ""}), self.assertRaises(DesktopError):
            arc_import.run(mock.Mock(), mock.Mock())

    def test_an_arc_folder_that_is_there_is_never_touched(self):
        place = mock.Mock(**{"exists.return_value": True})
        with mock.patch.dict("os.environ", {"GITHUB_ACTIONS": "true"}), \
                mock.patch.object(arc_import, "ARC", place), self.assertRaises(BrowserError):
            arc_import.run(mock.Mock(), mock.Mock())
        place.mkdir.assert_not_called()


if __name__ == "__main__":
    unittest.main()
