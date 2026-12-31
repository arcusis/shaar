# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Timing of the persistent notification check, without opening an app."""

from pathlib import Path
import sys
from threading import Event
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import notifications_60s_proof as proof


class AlertTimingTests(unittest.TestCase):
    def test_short_banner_during_tab_switch_fails_persistence_only(self):
        case = Mock()
        sent, observed = Event(), Event()
        case.click_page.side_effect = lambda *_: sent.set() or 100
        case.site.state.return_value = {"hidden": True}

        def open_tab(_, name):
            if name == "other":
                self.assertTrue(observed.wait(2), "banner was not observed during the switch")

        def banner(_, title):
            self.assertEqual(title, proof.ALERT_TITLE)
            if sent.is_set() and not observed.is_set():
                observed.set()
                return {"title": title}
            return None

        case.browser.open.side_effect = open_tab
        with patch.multiple(proof, banner=banner, dismiss_tips_banners=Mock(), system_log=Mock(),
                            check_shown_once=Mock(), PERSISTENT_WAIT_SECONDS=0):
            proof.persistent_alert_stays_60s(case)
        checks = {call.args[0]: bool(call.args[1]) for call in case.check.call_args_list}
        self.assertTrue(checks["the persistent alert appears on screen"])
        self.assertFalse(checks["the persistent alert is still on screen after 60 seconds"])
        case.desktop.click.assert_not_called()

    def test_previous_banner_cannot_count_as_new_delivery(self):
        case = Mock()
        with patch.multiple(proof, banner=Mock(return_value={"title": proof.ALERT_TITLE}),
                            dismiss_tips_banners=Mock(), wait_until=lambda condition, _: condition()):
            with self.assertRaisesRegex(proof.BrowserError, "previous persistent alert"):
                proof.persistent_alert_stays_60s(case)
        case.click_page.assert_not_called()
