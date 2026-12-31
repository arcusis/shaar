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
from alert_delivery import helper_rejected
from scenarios import notifications_60s_proof as proof


class AlertTimingTests(unittest.TestCase):
    def test_only_correlated_os_rejection_and_app_delivery_on_ad_hoc_build_count(self):
        lines = [
            "usernoted[1:abc] Failed to find or validate client of identifier "
            "com.arcusis.shaar.helper.aperitif.alerts with audit token <PID: 42;>",
            "Shaar Helper (Aperitif Alerts)[42:abc] [com.arcusis.shaar.helper.aperitif.alerts] "
            "Requested authorization [ didGrant: 0 hasError: 1 hasCompletionHandler: 1 ]",
            'usernoted[1:abc] Added request <NotificationRecord app:"com.arcusis.browser" '
            'ident:"ID" req:"r|Profile 4|n#http://127.0.0.1:1234#ABC">',
        ]
        origin = "http://127.0.0.1:1234"
        self.assertTrue(helper_rejected(lines, origin, "adhoc"))
        for missing in range(len(lines)):
            self.assertFalse(helper_rejected(lines[:missing] + lines[missing + 1:], origin, "adhoc"))
        for signature in ("unknown", "Developer ID Application"):
            self.assertFalse(helper_rejected(lines, origin, signature))
        self.assertFalse(helper_rejected(lines, origin + "5", "adhoc"))
        for old, new in (("42:", "43:"), ("hasError: 1", "hasError: 0"), ("aperitif", "other")):
            self.assertFalse(helper_rejected([lines[0], lines[1].replace(old, new), lines[2]], origin, "adhoc"))
        self.assertFalse(helper_rejected(lines + [lines[-1]], origin, "adhoc"))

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
        with patch.multiple(proof, banner=banner, alert_evidence=Mock(return_value=False), dismiss_tips_banners=Mock(), system_log=Mock(),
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
