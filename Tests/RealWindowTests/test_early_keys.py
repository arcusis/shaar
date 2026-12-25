# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The case for typing right after a shortcut sees lost letters. The app itself runs only in CI."""

import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import evidence
from fake_desktop import fake_desktop
from scenarios import early_keys, early_keys_rounds
import steps


class EarlyKeysTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        app = mock.Mock(desktop=fake_desktop(), pid=7)
        self.case = steps.Case(app, evidence.Evidence(Path(directory.name)), "case")
        self.case.look = mock.Mock()
        self.case.desktop.tree.return_value = {}
        self.case.site.other_origin = "http://localhost:1"

    def typed(self):
        return self.case.desktop.press_and_type.call_args.args[2]

    def failed(self, found, opened, keys):
        """The checks that fail when pages open or not, and the page got `keys`.

        The find field shows `found`, or what was typed if that is None.
        """
        self.case.site.wait.return_value = {"event": "load"} if opened else None
        self.case.site.events.return_value = [{"data": {"key": key}} for key in keys]
        with mock.patch.multiple(early_keys, start_with=mock.DEFAULT, wait_until=mock.DEFAULT,
                                 field_text=mock.Mock(side_effect=lambda *_: found or self.typed())):
            early_keys.with_tabs(1)(self.case)
        return [item.name for item in self.case.evidence.checks if item.status == "fail"]

    def test_nothing_is_lost(self):
        self.assertEqual(self.failed(None, True, []), [])
        self.case.desktop.press_and_type.assert_called_with(
            "t", "cmd", f"http://localhost:1/titled.html?name=early-{early_keys.ROUNDS - 1}\n", 10)

    def test_letters_that_the_page_got_fail_every_check(self):
        self.assertEqual(len(self.failed("ron", False, ["h", "e"])), 6)

    def test_a_panel_that_stays_open_after_escape_is_recorded(self):
        field = {"identifier": "command-search", "focused": True, "value": "http"}
        self.case.desktop.tree.return_value = {"children": [field]}
        with mock.patch.object(early_keys, "wait_until"):
            early_keys.press_escape_after_failure(self.case)
        self.case.desktop.key.assert_called_once_with("escape")
        [check] = self.case.evidence.checks
        self.assertEqual(check.status, "fail")
        self.assertIn("command-search", str(check.detail))

    def test_a_closed_panel_is_recorded_without_a_check(self):
        self.case.desktop.tree.return_value = {"children": [{"role": "AXWebArea", "focused": True}]}
        early_keys.press_escape_after_failure(self.case)
        self.assertEqual(self.case.evidence.checks, [])
        found = json.loads(self.case.path("escape-after-failure.json").read_text())
        self.assertEqual([found[when]["keyboard"][0]["role"] for when in ("before", "after")], ["AXWebArea"] * 2)

    def failed_in_fullscreen(self, entered, opened, keys):
        self.case.site.state.return_value = {"fullscreen": "player" if entered else None}
        self.case.site.wait.return_value = {"event": "load"} if opened else None
        self.case.site.events.return_value = [{"data": {"key": key}} for key in keys]
        with mock.patch.multiple(early_keys, open_player=mock.DEFAULT, time=mock.DEFAULT,
                                 wait_until=mock.Mock(side_effect=lambda look, *_: look())):
            early_keys.in_fullscreen(self.case)
        return [item.name for item in self.case.evidence.checks if item.status == "fail"]

    def test_nothing_is_lost_in_fullscreen(self):
        self.assertEqual(self.failed_in_fullscreen(True, True, []), [])

    def test_letters_that_the_page_in_fullscreen_got_fail(self):
        self.assertEqual(self.failed_in_fullscreen(True, False, ["h"]), [
            "an address typed with Command-T opens", "the page in fullscreen gets no letter of it"])

    def test_a_page_that_never_was_in_fullscreen_proves_nothing(self):
        self.assertEqual(self.failed_in_fullscreen(False, True, []), ["control: the page is in fullscreen"])
        self.case.desktop.press_and_type.assert_not_called()

    def test_every_round_goes_on_after_one_that_lost_letters(self):
        tabs, paces = [1], []

        def address(case, page, name, clicked, milliseconds):
            paces.append(milliseconds)
            lost = name in ("round-3", "round-9")
            tabs.append(1 if name == "round-9" else 2)  # In round 9 nothing opened, so no tab may be closed.
            return not lost, ["h"] if lost else []

        self.case.browser.close_tab.side_effect = lambda: tabs.append(1)
        self.case.save = mock.Mock()
        with mock.patch.multiple(early_keys_rounds, open_player=mock.DEFAULT, time=mock.DEFAULT,
                                 wait_until=mock.DEFAULT, address_at_once=address, tab_count=lambda _: tabs[-1]):
            early_keys_rounds.rounds(early_keys_rounds.like_a_person)(self.case)
        self.assertEqual((paces[0], paces[-1]), (100, 150))
        self.assertEqual([(item.status, item.detail) for item in self.case.evidence.checks], [
            ("fail", '{"lost in rounds": [3, 9]}'), ("fail", '{"3": ["h"], "9": ["h"]}')])
        self.assertEqual(self.case.browser.close_tab.call_count, early_keys_rounds.ROUNDS - 1)


if __name__ == "__main__":
    unittest.main()
