# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""What the passkey scenario reads from the window, and what it counts as a failure (#296)."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / "scripts/real_window"), str(ROOT / "scripts")]

import evidence  # noqa: E402
from scenarios import passkey_window  # noqa: E402


PAGE_WINDOW = {"id": 1, "layer": 0, "frame": {"x": 0, "y": 0, "width": 1200, "height": 800}}
QUESTION = {"id": 2, "layer": 0, "frame": {"x": 400, "y": 200, "width": 448, "height": 300}}
KEY_TEXT = "Insert your security key and touch it"
BLUETOOTH_REFUSED = "The browser needs permission to use Bluetooth to connect to your device"


def shown(title="Use your passkey for localhost", *, says=(KEY_TEXT,), buttons=("Cancel",)) -> dict:
    return {"role": "AXWindow", "title": title, "frame": QUESTION["frame"], "children": [
        *({"role": "AXStaticText", "value": text} for text in says),
        *({"role": "AXButton", "title": name, "frame": {"x": 700, "y": 460, "width": 80, "height": 30}}
          for name in buttons)]}


class PasskeyWindowTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.record = evidence.Evidence(Path(folder.name))
        self.case = passkey_window.PromptCase(mock.Mock(), self.record, "passkey")
        self.browser_window = {"role": "AXWindow", "title": "Passkeys", "frame": PAGE_WINDOW["frame"]}
        self.behind = None  # What the first click on a window leads to, if it does not close it.
        self.show(shown())

    def show(self, *windows):
        self.case.browser.windows.return_value = [PAGE_WINDOW, *([QUESTION] if windows else [])]
        self.case.desktop.tree.return_value = {"children": [self.browser_window, *windows]}

    def results(self, action) -> list[str]:
        """Runs a case in which every click and key does what it should, and gives the failed checks."""
        with mock.patch.object(self.case, "click_page", side_effect=self.open_window), \
                mock.patch.object(self.case, "open"), mock.patch.object(self.case, "refuse_system_prompts"), \
                mock.patch.object(passkey_window, "allow_system_prompt"), \
                mock.patch.object(passkey_window, "forget_the_answer", return_value=True), \
                mock.patch.object(passkey_window, "keyboard_reaches", return_value=True), \
                mock.patch.object(passkey_window, "wait_until", lambda condition, *_: condition()), \
                mock.patch.object(passkey_window.time, "sleep"):
            self.case.browser.window.return_value = PAGE_WINDOW
            self.case.desktop.click.side_effect = self.click
            self.case.desktop.key.side_effect = self.close_window
            self.case.site.wait.side_effect = lambda *_, **__: self.told
            self.window, self.told = self.case.desktop.tree.return_value["children"][1], None
            self.show()
            action(self.case)
        return [f"{item.status}: {item.name}" for item in self.record.checks if item.status != "pass"]

    def open_window(self, *_):
        self.told, self.on_first_page = None, bool(self.behind)
        self.show(self.window)
        return 0.0

    def click(self, *_):
        if self.on_first_page:
            self.on_first_page = False
            self.show(self.behind)
        else:
            self.close_window()

    def close_window(self, *_):
        self.told = {"data": {"name": "create", "error": "NotAllowedError"}}
        self.show()

    def test_a_window_that_asks_and_can_be_cancelled_passes(self):
        self.assertEqual(self.results(passkey_window.refused("create")), [])

    def test_a_window_without_the_site_fails(self):
        self.show(shown("Use your passkey"))
        self.assertEqual(len(self.results(passkey_window.refused("create"))), 2)

    def test_a_window_without_a_way_on_fails(self):
        self.show(shown(says=("Something went wrong",)))
        self.assertEqual(len(self.results(passkey_window.refused("create"))), 2)

    def test_the_choices_can_be_behind_a_page_about_bluetooth(self):
        self.show(shown("", says=(BLUETOOTH_REFUSED,), buttons=("Save another way", "Cancel")))
        self.behind = shown()
        self.assertEqual(self.results(passkey_window.refused("create")), [])

    def test_a_page_about_bluetooth_that_stays_fails(self):
        first = shown("", says=(BLUETOOTH_REFUSED,), buttons=("Save another way", "Cancel"))
        self.show(first)
        self.behind = first
        self.assertEqual(len(self.results(passkey_window.refused("create"))), 4)

    def test_a_page_about_bluetooth_without_another_way_ends_the_case(self):
        self.show(shown("", says=(BLUETOOTH_REFUSED,)))
        with self.assertRaisesRegex(passkey_window.BrowserError, "no other way"):
            self.results(passkey_window.refused("create"))

    def test_no_window_ends_the_case_as_a_failure(self):
        with self.assertRaisesRegex(passkey_window.BrowserError, "No window"), \
                mock.patch.object(self, "open_window", return_value=0.0):
            self.results(passkey_window.refused("create"))
        self.assertEqual([item.status for item in self.record.checks], ["fail"])

    def test_the_browser_window_itself_is_never_the_question(self):
        self.case.browser.windows.return_value = [PAGE_WINDOW, QUESTION]
        self.case.desktop.tree.return_value = {"children": [self.browser_window]}
        self.assertIsNone(passkey_window.passkey_window(self.case, {1}))

    def test_a_mac_that_offers_no_phone_is_not_tested(self):
        self.assertEqual([item.split(":")[0] for item in self.results(passkey_window.phone)], ["not tested"])

    def test_without_bluetooth_the_code_is_not_tested(self):
        self.show(shown(says=(), buttons=("Use a phone or tablet", "Cancel")))
        self.behind = shown("Turn on Bluetooth?")
        self.assertEqual([item.split(":")[0] for item in self.results(passkey_window.phone)], ["not tested"])

    def test_the_code_must_appear_after_the_phone_was_chosen(self):
        self.show(shown(says=(), buttons=("Use a phone or tablet", "Cancel")))
        with mock.patch.object(self, "close_window"):  # The click on the phone changes nothing.
            failed = self.results(passkey_window.phone)
        self.assertIn(f"fail: {passkey_window.QR_CHECK}", failed)

    def test_a_release_may_leave_out_only_the_code(self):
        with mock.patch.object(passkey_window, "run_prompt_cases") as run:
            passkey_window.run(mock.Mock(), self.record)
        cases = tuple(f"{name} / " for name in run.call_args.args[2])
        entries = json.loads((ROOT / "Tests/RealWindowTests/not_tested.json").read_text(encoding="utf-8"))
        listed = [check for entry in entries for check in entry["checks"] if check.startswith(cases)]
        self.assertEqual(listed, [f"passkey on a phone / {passkey_window.QR_CHECK}"])


if __name__ == "__main__":
    unittest.main()
