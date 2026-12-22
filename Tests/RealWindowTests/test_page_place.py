# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the checks of a page's place, address and tab read, and when. The app itself runs only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
import evidence
from scenarios import private_windows
from tabs import ROW


ADDRESS = "http://127.0.0.1/titled.html"


class Window:
    """A page that covers the toolbar, until switching tabs puts another tab with another address in its place."""

    def __init__(self, address):
        self.address, self.covered = address, True

    def tree(self, *_, **__):
        frame = {"x": 0, "y": 0, "width": 10, "height": 10}
        return {"children": [
            {"identifier": "browser.chrome.address", "frame": frame, "label": f"Current address: {self.address}"},
            {"identifier": f"{ROW}1", "frame": frame, "label": "Page titled"}]}

    def in_place(self, *_, **__):
        return not self.covered, {}

    def switch_tabs(self, _):
        self.address, self.covered = "about:blank", False
        return "switching tabs with Control-Tab"


class PagePlaceTests(unittest.TestCase):
    def results(self, address):
        window = Window(address)
        with tempfile.TemporaryDirectory() as directory, mock.patch.multiple(
                private_windows, target_window=window.tree, page_is_in_place=window.in_place,
                put_page_in_place=window.switch_tabs):
            browser = mock.Mock(**{"running.return_value": None, "desktop.dismiss_system_prompt.return_value": None})
            steps = private_windows.Steps(browser, evidence.Evidence(Path(directory)), "page")
            private_windows.check_page_place(steps, "page", expected_title="Page titled", expected_url=ADDRESS)
        self.assertFalse(window.covered)
        return [item.status for item in steps.evidence.checks]

    def test_the_address_is_read_before_the_test_switches_tabs(self):
        self.assertEqual(self.results(ADDRESS), [evidence.FAIL, evidence.PASS, evidence.PASS])

    def test_another_address_fails(self):
        self.assertEqual(self.results("about:blank"), [evidence.FAIL, evidence.FAIL, evidence.PASS])


if __name__ == "__main__":
    unittest.main()
