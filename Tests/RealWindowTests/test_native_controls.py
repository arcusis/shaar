# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Where the fullscreen case clicks Chromium's own video controls (#4291), without an app."""

from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
from scenarios.fullscreen import native_fullscreen_button


class NativeFullscreenButton(unittest.TestCase):
    def test_in_the_page(self):
        clip = {"x": 208, "y": 71, "width": 480, "height": 270}
        self.assertEqual(native_fullscreen_button(clip), (616, 293))

    def test_fullscreen_on_a_small_screen(self):
        clip = {"x": 0, "y": 0, "width": 1024, "height": 768}
        self.assertEqual(native_fullscreen_button(clip), (952, 720))

    def test_fullscreen_on_a_large_screen(self):
        """The middle of the button as a picture of a 1920x1080 screen shows it."""
        clip = {"x": 0, "y": 0, "width": 1920, "height": 1080}
        self.assertEqual(native_fullscreen_button(clip), (1808, 1024))


if __name__ == "__main__":
    unittest.main()
