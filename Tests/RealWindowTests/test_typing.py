# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Letters that macOS or the app takes late, or never."""

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts" / "real_window"))

import browser
from desktop import Desktop
import evidence

URL = "http://127.0.0.1/engine.html?colour=8ecae6"


class CountedLettersTests(unittest.TestCase):
    def type(self, down, up, ms):
        desktop = Desktop.__new__(Desktop)
        desktop.typing = []
        with mock.patch.object(desktop, "call", return_value={"letters": 3, "down": down, "up": up, "ms": ms}):
            return desktop.type("abc"), desktop.typing

    def test_letters_that_macos_counted_at_once_are_no_note(self):
        self.assertEqual(self.type(3, 3, 0), ("macOS counted 3 of 3 letters, 0 ms after the last was sent", []))

    def test_letters_that_macos_counted_late_or_never_are_noted(self):
        for down, up, ms in ((3, 3, 51), (1, 1, 1000), (3, 2, 1000)):
            said, notes = self.type(down, up, ms)
            self.assertEqual(notes, [f"{said}: 'abc'"])
        self.assertIn("counted 2 of 3", said)


class TypedAddressTests(unittest.TestCase):
    def type(self, *values, lost_addresses=None):
        """Types the address. The field has these values, one for each look; the last one stays."""
        app = browser.Browser.__new__(browser.Browser)
        app.desktop, app.pid, app.lost_addresses = mock.Mock(typing=[]), 7, lost_addresses
        app.desktop.type.return_value = "macOS counted 42 of 42 letters"
        app.desktop.tree.return_value = {"role": "AXTextField", "identifier": "command-search", "focused": True}
        looks = iter(values)
        with mock.patch.object(app, "element", lambda _: {"value": next(looks, values[-1])}), \
                mock.patch("browser.wait_until", lambda condition, timeout: condition()):
            try:
                app.type_address(URL)
            finally:
                self.app = app
        return app.desktop.typing

    def test_an_address_that_is_there_at_once_is_no_note(self):
        self.assertEqual(self.type(URL), [])
        self.app.desktop.key.assert_called_once_with("return")

    def test_letters_that_come_late_are_noted_and_the_test_goes_on(self):
        note, = self.type(URL[:-2], URL[:-2], URL)
        self.assertIn(f"{URL[:-2]!r} after 2 seconds, and {URL!r} later. macOS counted 42 of 42 letters", note)
        self.app.desktop.key.assert_called_once_with("return")

    def test_late_letters_need_no_second_try_where_one_is_allowed(self):
        lost_addresses = []
        self.type(URL[:-2], URL[:-2], URL, lost_addresses=lost_addresses)
        self.assertEqual(lost_addresses, [])
        self.app.desktop.type.assert_called_once_with(URL)

    def test_letters_that_never_come_stop_the_case(self):
        with self.assertRaisesRegex(browser.AddressLost, "never came.*macOS counted 42 of 42.*command-search"):
            self.type(URL[:-2])
        self.assertEqual(self.app.desktop.typing, [])
        self.app.desktop.key.assert_not_called()


class ReportTests(unittest.TestCase):
    def report(self, *notes):
        with tempfile.TemporaryDirectory() as directory:
            text = evidence.write_report(Path(directory), {"name": "candidate"}, [], [], list(notes))
            return text, json.loads((Path(directory) / "results.json").read_text(encoding="utf-8"))["typing"]

    def test_the_report_lists_the_notes(self):
        text, notes = self.report("one", "two")
        self.assertIn("### Letters that came late or never\n\n- one\n- two\n", text)
        self.assertEqual(notes, ["one", "two"])
        self.assertNotIn("Letters", self.report()[0])


if __name__ == "__main__":
    unittest.main()
