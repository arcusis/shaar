# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Runner dialogs and banners that intercepted input in real-window run 52296267045."""

from pathlib import Path
import subprocess
import sys
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from browser import BrowserError
from desktop import DesktopError
import run as runner
from scenarios import certificate_choice, notifications_refused as refused


class PermissionKeychainTests(unittest.TestCase):
    def setUp(self):
        self.events = []
        self.security = self.enterContext(mock.patch.object(certificate_choice, "security", side_effect=self.command))

    def command(self, command, *args):
        self.events.append((command, *args))
        if command == "list-keychains":
            return '    "/a/login.keychain-db"\n    "/b/other.keychain-db"\n'
        if command == "default-keychain":
            return '    "/a/login.keychain-db"\n'
        return ""

    def run_scenarios(self):
        evidence = mock.Mock()
        with mock.patch.object(certificate_choice, "require_hosted_runner"), \
                mock.patch.object(runner, "run_scenario", lambda name, *_: self.events.append(name)):
            runner.run_all(["notifications", "permissions", "screen_sharing"], mock.Mock(), evidence, mock.MagicMock())
        return evidence

    def assert_restored(self):
        keychain = next(args[-1] for args in self.events if args[0] == "create-keychain")
        self.assertEqual(self.events[-4:], [
            ("default-keychain", "-d", "user", "-s", "/a/login.keychain-db"),
            ("list-keychains", "-d", "user", "-s", "/a/login.keychain-db", "/b/other.keychain-db"),
            ("delete-keychain", keychain),
            "screen_sharing",
        ])
        return keychain

    def test_only_permissions_uses_one_empty_keychain_across_launches(self):
        self.run_scenarios()
        self.assertEqual(self.events[0], "notifications")
        keychain = self.assert_restored()
        self.assertEqual(self.events[-8:-4], [
            ("set-keychain-settings", keychain),
            ("default-keychain", "-d", "user", "-s", keychain),
            ("list-keychains", "-d", "user", "-s", keychain),
            "permissions",
        ])

    def test_a_failed_setup_restores_the_keychains_and_fails_the_scenario(self):
        def fail(command, *args):
            if command == "list-keychains" and "-s" in args and isinstance(args[-1], Path):
                raise subprocess.CalledProcessError(1, command)
            return self.command(command, *args)

        self.security.side_effect = fail
        evidence = self.run_scenarios()
        self.assertNotIn("permissions", self.events)
        self.assertEqual(evidence.check.call_args.args[:3], ("permissions", "the scenario runs to its end", False))
        self.assert_restored()

    def test_no_keychain_access_off_the_runner(self):
        with mock.patch.dict("os.environ", GITHUB_ACTIONS="false"), self.assertRaises(DesktopError):
            with certificate_choice.own_keychain(Path("unused"), isolated=True):
                self.fail("opened a keychain")
        self.security.assert_not_called()


class NotificationToolbarTests(unittest.TestCase):
    banner = {"owner": "Notification Center", "layer": 21, "alpha": 1}
    widget = {"owner": "Notification Center", "layer": -2147483601, "alpha": 1}

    def setUp(self):
        self.case = mock.Mock()
        self.steps = self.enterContext(mock.patch.multiple(
            refused, answer_question=mock.DEFAULT, close_alerts=mock.DEFAULT, allow_site=mock.DEFAULT,
            check_no_yes=mock.DEFAULT, restart=mock.DEFAULT, open_panel=mock.DEFAULT, click_entry=mock.DEFAULT,
            shown_panel=lambda _: {}, system_log=mock.DEFAULT, wait_until=lambda ready, *_: ready(),
            macos_asks=mock.Mock(side_effect=[True, False])))

    def test_a_late_banner_is_cleared_after_checking_for_another_question_and_before_the_click(self):
        self.case.desktop.windows.side_effect = [[self.banner, self.widget], [self.widget]]
        self.case.attach_mock(self.steps["close_alerts"], "close_alerts")
        self.case.attach_mock(self.steps["open_panel"], "open_panel")
        refused.user_says_no(self.case)
        self.steps["open_panel"].assert_called_once_with(self.case)
        self.case.assert_has_calls([
            mock.call.check("macOS does not ask again", True),
            mock.call.desktop.windows(),
            mock.call.shoot("banner-over-toolbar"),
            mock.call.close_alerts(self.case),
            mock.call.desktop.windows(),
            mock.call.browser.bring_to_front(),
            mock.call.open_panel(self.case),
        ])

    def test_a_banner_that_stays_prevents_the_click(self):
        self.case.desktop.windows.return_value = [self.banner]
        with self.assertRaisesRegex(BrowserError, "Notification Center"):
            refused.user_says_no(self.case)
        self.steps["open_panel"].assert_not_called()

    def test_desktop_widgets_and_invisible_banners_need_no_cleanup(self):
        self.case.desktop.windows.return_value = [self.widget, {**self.banner, "alpha": 0}]
        refused.clear_toolbar(self.case)
        self.steps["close_alerts"].assert_not_called()
        self.case.browser.bring_to_front.assert_not_called()


if __name__ == "__main__":
    unittest.main()
