# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The history that the real-window test imports, and how it counts what arrived. The app itself runs only in CI."""

from contextlib import closing
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from scenarios import history_import, long_history


class HistoryImportTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder, self.now = Path(directory.name) / "files", 1_800_000_000
        with mock.patch.object(history_import, "remove"):
            history_import.write_history(self.folder, self.now)

    def test_the_history_has_more_pages_and_visits_than_one_request_takes(self):
        once = history_import.stored(self.folder / "History", history_import.ONCE)
        often = history_import.stored(self.folder / "History", history_import.OFTEN)
        self.assertEqual((once, often), ({"pages": 5001, "visits": 5001}, {"pages": 1, "visits": 2500}))

    def test_every_visit_is_young_enough_to_be_kept(self):
        with closing(sqlite3.connect(self.folder / "History")) as database:
            oldest, newest = database.execute("SELECT MIN(visit_time), MAX(visit_time) FROM visits").fetchone()
        self.assertGreater(oldest, long_history.chromium_time(self.now - 30 * long_history.DAY))
        self.assertLess(newest, long_history.chromium_time(self.now))

    def test_a_visit_that_arrived_twice_is_counted(self):
        with closing(sqlite3.connect(self.folder / "History")) as database, database:
            database.execute("INSERT INTO visits SELECT url, visit_time FROM visits WHERE url = 1")
        once = history_import.stored(self.folder / "History", history_import.ONCE)
        self.assertEqual(once, {"pages": 5001, "visits": 5002})


if __name__ == "__main__":
    unittest.main()
