# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from __future__ import annotations

from contextlib import closing
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import chrome_import


class ChromeImportTests(unittest.TestCase):
    def setUp(self):
        self.place = tempfile.TemporaryDirectory()
        self.addCleanup(self.place.cleanup)
        self.folder = Path(self.place.name) / "Google/Chrome"
        chrome_import.write_chrome(self.folder, "http://127.0.0.1:1", 1_800_000_000)

    def test_both_profiles_have_everything(self):
        listed = json.loads((self.folder / "Local State").read_text())["profile"]["info_cache"]
        self.assertEqual({key: value["name"] for key, value in listed.items()}, chrome_import.PROFILES)
        for profile in chrome_import.PROFILES:
            files = {path.name for path in (self.folder / profile).iterdir()}
            self.assertEqual(files, {"Preferences", "Bookmarks", "History"})

    def test_the_visit_is_an_hour_old(self):
        with closing(sqlite3.connect(self.folder / "Default/History")) as database:
            (time,), = database.execute("SELECT visit_time FROM visits")
        self.assertEqual(time / 1_000_000 - chrome_import.FROM_1601, 1_800_000_000 - 3600)

    def test_no_run_outside_a_hosted_mac(self):
        with self.assertRaises(Exception):
            chrome_import.run(None, None)


if __name__ == "__main__":
    unittest.main()
