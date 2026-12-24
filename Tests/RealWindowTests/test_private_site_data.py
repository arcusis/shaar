# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How the test of private site data searches the profile folder. The app itself runs only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from scenarios.private_site_data import PRIVATE, files_with


class FilesWithTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)

    def write(self, name, content=b""):
        path = self.folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(content)
        return path

    def search(self, *more):
        return list(files_with(PRIVATE, [self.folder, *more]))

    def test_finds_the_word_in_both_encodings_and_in_a_name(self):
        expected = [self.write("Default/Cookies", b"\x00kept-" + PRIVATE.encode() + b"\x01"),
                    self.write("Default/Local Storage/000003.log", b"\x00" + PRIVATE.encode("utf-16-le")),
                    self.write(f"Default/{PRIVATE}.txt")]
        self.write("Default/History", b"harbourheron41907")
        self.assertEqual(self.search(), sorted(expected))

    def test_searches_every_folder_and_skips_one_that_is_missing(self):
        with tempfile.TemporaryDirectory() as other:
            found = Path(other) / "cache"
            found.write_text(PRIVATE, encoding="utf-8")
            self.assertEqual(self.search(self.folder / "missing", Path(other)), [found])

    def test_a_file_that_goes_away_meanwhile_is_no_failure(self):
        self.write("temporary", PRIVATE.encode())
        with mock.patch.object(Path, "read_bytes", side_effect=FileNotFoundError):
            self.assertEqual(self.search(), [])


if __name__ == "__main__":
    unittest.main()
