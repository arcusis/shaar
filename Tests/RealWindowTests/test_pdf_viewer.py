# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Where the test looks for the colour of a sheet. The app itself runs only in CI."""

from pathlib import Path
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import pdf_viewer


GAP = (40, 41, 43)  # Between two sheets.
FOUND = pdf_viewer.SHEETS[3][0]


class FoundSheetTests(unittest.TestCase):
    def search(self, line, starts, sheet=4):
        """Whether the sheet with the word counts as shown. `line`: the frame of its text. `starts`: where a sheet
        begins on the screen, `sheet`: which one."""
        def colour(y):
            return pdf_viewer.COLOURS[sheet - 1] if y >= starts else GAP

        case, checks = mock.Mock(), {}
        case.browser.window.return_value = {"frame": {"x": 0, "y": 31, "width": 1024, "height": 677}}
        case.browser.element.side_effect = lambda text: line and {"frame": line} if text == FOUND else True
        case.desktop.pixels.side_effect = lambda _, points: [colour(y) for _, y in points]
        case.check.side_effect = lambda name, passed, detail=None: checks.update({name: bool(passed)})
        with mock.patch.multiple(pdf_viewer, open_document=mock.DEFAULT, find_text=mock.Mock(return_value="cormorant"),
                                 field=mock.Mock(return_value="4")), mock.patch.object(pdf_viewer.time, "sleep"):
            pdf_viewer.search(case)
        return checks["the sheet with the word comes on screen"]

    def test_the_colour_is_read_beside_the_word_wherever_the_sheet_is(self):
        for y, starts in ((424, 367), (434, 377)):  # Both were measured in one run.
            with self.subTest(starts=starts):
                self.assertTrue(self.search({"x": 560, "y": y, "width": 233, "height": 17}, starts))

    def test_a_sheet_that_is_not_drawn_or_out_of_sight_is_not_shown(self):
        line = {"x": 560, "y": 424, "width": 233, "height": 17}
        self.assertFalse(self.search(line, 367, sheet=3), "another sheet is drawn there")
        self.assertFalse(self.search(line, 600), "nothing is drawn there")
        self.assertFalse(self.search({**line, "y": 701, "height": 1}, 367), "the word is out of sight")
        self.assertFalse(self.search(None, 367), "the viewer has no such text")


if __name__ == "__main__":
    unittest.main()
