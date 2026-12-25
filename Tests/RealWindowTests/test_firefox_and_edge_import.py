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
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import firefox_and_edge_import as scenario


def unpacked(data: bytes) -> dict:
    """Reads the one block that `packed` writes."""
    size, place, length = int.from_bytes(data[8:12], "little"), 13, 15
    while True:
        length, place = length + data[place], place + 1
        if data[place - 1] != 255:
            break
    content = data[place:]
    assert length == size == len(content)
    return json.loads(content)


class FirefoxAndEdgeImportTests(unittest.TestCase):
    def setUp(self):
        place = tempfile.TemporaryDirectory()
        self.addCleanup(place.cleanup)
        self.folder = Path(place.name) / "browser"

    def test_the_session_of_firefox_is_packed_as_it_should_be(self):
        for filler in (0, 255 - 40, 255 - 39, 600):
            content = {"windows": [], "filler": "x" * filler}
            self.assertEqual(unpacked(scenario.packed(content)), content)

    def test_firefox_has_a_list_a_session_and_places(self):
        scenario.write_firefox(self.folder, "http://127.0.0.1:1", 1_800_000_000)
        self.assertIn("Path=Profiles/abcd.fox", (self.folder / "profiles.ini").read_text())
        own = self.folder / "Profiles/abcd.fox"
        self.assertEqual(len(unpacked((own / "sessionstore.jsonlz4").read_bytes())["windows"][0]["tabs"]), 4)
        with closing(sqlite3.connect(own / "places.sqlite")) as database:
            self.assertEqual(database.execute("SELECT count(*) FROM moz_bookmarks WHERE type = 1").fetchone(), (2,))

    def test_the_long_history_has_every_visit(self):
        with mock.patch.object(scenario, "MANY", 50):
            scenario.write_long_history(self.folder, "http://127.0.0.1:1", 1_800_000_000)
        with closing(sqlite3.connect(self.folder / "Default/History")) as database:
            self.assertEqual(database.execute("SELECT count(DISTINCT visit_time) FROM visits").fetchone(), (50,))

    def test_a_locked_file_is_counted_in_a_copy(self):
        profiles = [self.folder / "Chromium" / name for name in ("a", "b")]
        for profile, page in zip(profiles, ("other", scenario.OWN)):
            profile.mkdir(parents=True)
            with closing(sqlite3.connect(profile / "History")) as database, database:
                database.execute("CREATE TABLE urls (url TEXT)")
                database.execute("INSERT INTO urls VALUES (?)", (f"http://127.0.0.1/titled.html?name={page}",))
        with closing(sqlite3.connect(profiles[1] / "History")) as engine:
            engine.execute("PRAGMA locking_mode = EXCLUSIVE")
            engine.execute("BEGIN EXCLUSIVE")
            self.assertEqual(scenario.history_in_front(self.folder), profiles[1] / "History")

    def test_data_of_somebody_else_is_never_touched(self):
        self.folder.mkdir()
        with self.assertRaises(Exception):
            scenario.with_files(self.folder, lambda *_: self.fail("wrote"), lambda _: None)(mock.Mock())
        self.assertTrue(self.folder.exists())


if __name__ == "__main__":
    unittest.main()
