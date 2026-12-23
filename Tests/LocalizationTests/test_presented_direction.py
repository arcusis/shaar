# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A sheet or popover has a window of its own, which does not take over the app's direction."""

import re
import unittest
from pathlib import Path

SOURCES = Path(__file__).resolve().parents[2] / "Sources" / "ArcusisBrowser"
PRESENTED = re.compile(r"\.(?:sheet|popover)\(")
SETS_DIRECTION = re.compile(r"\.(?:shell|settings|inspector)Localization\(\)")
# SheetDirectionTests draws these sheets.
DRAWN = "presented(sheet)"


def end_of_group(text, start):
    """The place after the bracket that closes the one at start."""
    depth = 0
    for place in range(start, len(text)):
        depth += (text[place] in "({") - (text[place] in ")}")
        if depth == 0:
            return place + 1
    raise ValueError("a bracket is not closed")


def presented_views(text):
    for match in PRESENTED.finditer(text):
        closure = text.index("{", end_of_group(text, match.end() - 1))
        yield text[closure:end_of_group(text, closure)]


class PresentedDirectionTests(unittest.TestCase):
    def test_every_sheet_and_popover_sets_its_direction(self):
        views = [(path.name, view) for path in sorted(SOURCES.glob("*.swift"))
                 for view in presented_views(path.read_text(encoding="utf-8"))]
        self.assertGreaterEqual(len(views), 9)
        without = [name for name, view in views if DRAWN not in view and not SETS_DIRECTION.search(view)]
        self.assertEqual(without, [])


if __name__ == "__main__":
    unittest.main()
