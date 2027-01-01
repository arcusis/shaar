# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""How often the control app sends its notification. The apps themselves run only in CI."""

from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
from scenarios import notifications


class NotificationControlTests(unittest.TestCase):
    def run_control(self, shown_after):
        """Runs the control on a Mac that draws only this banner, counted from one. Nothing is built or started."""
        case, folder = mock.Mock(), Path(self.enterContext(tempfile.TemporaryDirectory()))
        sent = []

        def run(command, **_):
            if command[0] == "open":
                sent.append(command)
                (folder / "control.log").touch()

        fakes = {"require_hosted_runner": mock.Mock(), "start_notification_center": mock.Mock(),
                 "allow_questions": lambda *_: ["Control"], "alerts": lambda _: [], "system_log": mock.Mock(),
                 "banner": lambda *_: len(sent) == shown_after, "remove": mock.Mock(),
                 "wait_until": lambda condition, *_: condition(),
                 "Path": lambda path: folder / "Control.app" if path.startswith("/Applications") else Path(path)}
        with mock.patch.multiple(notifications, **fakes), mock.patch.object(notifications.subprocess, "run", run), \
                mock.patch.object(notifications.tempfile, "mkdtemp", lambda: str(folder)), \
                mock.patch.object(notifications.shutil, "rmtree"):
            notifications.control(case)
        return sent, case

    def test_it_sends_again_only_until_a_banner_is_there(self):
        for shown_after, sent, is_tested in ((1, 1, True), (2, 2, True), (3, 3, True), (0, 3, False)):
            with self.subTest(shown_after=shown_after):
                commands, case = self.run_control(shown_after)
                self.assertEqual(len(commands), sent)
                self.assertTrue(all("-n" in command for command in commands[1:]))
                self.assertEqual(case.not_tested.called, not is_tested)
                self.assertEqual(case.save.call_args.args[1]["sent"], sent)



class FirstPersistentAlertTests(unittest.TestCase):
    def make_case(self, shown_events=None):
        case = mock.Mock()
        case.click_page.return_value = 10.0
        case.site.state.side_effect = [{"hidden": True}, {"hidden": False}]
        case.site.wait.return_value = {"event": "note-click"}
        shown = [{"event": "note-show"}] if shown_events is None else shown_events
        case.site.events.side_effect = lambda page, event, since=0: shown if event == "note-show" else []
        return case

    def test_helper_asked_person_allows(self):
        case = self.make_case()
        banner_node = {"frame": {"x": 1000, "y": 40, "width": 320, "height": 80}, "title": notifications.ALERT_TITLE}
        sleep_calls = []
        fakes = {
            "wait_for_first_alert": lambda *_: ("helper", "Shaar"),
            "answer_question": mock.Mock(),
            "banner": lambda *_: banner_node,
            "wait_until": lambda condition, *_: condition(),
            "keyboard_after_click": lambda *_: {"banner gone": True},
            "system_log": mock.Mock(),
            "chromium_log": mock.Mock(),
        }
        with mock.patch.multiple(notifications, **fakes), mock.patch.object(notifications.time, "sleep", sleep_calls.append):
            notifications.notify(case, "first-alert", "alert", notifications.ALERT_TITLE,
                                 "note-show", ("first-alert", "note-click"))
        fakes["answer_question"].assert_called_once_with(case, "Shaar")
        self.assertNotIn(8, sleep_calls)
        case.desktop.click.assert_called_once_with(1160.0, 80.0)
        case.check.assert_any_call("first persistent alert outcome", True, notifications.OUTCOME_HELPER_ALLOWED)
        case.check.assert_any_call("the site is told that the notification is shown", True, {"shown": 1, "errors": []})
        fakes["chromium_log"].assert_called_once_with(case, "first-alert")

    def test_helper_rejected_fallback_clicks_immediately_without_sleep(self):
        case = self.make_case()
        banner_node = {"frame": {"x": 1000, "y": 40, "width": 320, "height": 80}, "title": notifications.ALERT_TITLE}
        sleep_calls = []
        fakes = {
            "wait_for_first_alert": lambda *_: ("banner", banner_node),
            "answer_question": mock.Mock(),
            "keyboard_after_click": lambda *_: {"banner gone": True},
            "system_log": mock.Mock(),
            "chromium_log": mock.Mock(),
        }
        with mock.patch.multiple(notifications, **fakes), mock.patch.object(notifications.time, "sleep", sleep_calls.append):
            notifications.notify(case, "first-alert", "alert", notifications.ALERT_TITLE,
                                 "note-show", ("first-alert", "note-click"))
        fakes["answer_question"].assert_not_called()
        self.assertNotIn(8, sleep_calls)
        case.desktop.click.assert_called_once_with(1160.0, 80.0)
        case.check.assert_any_call("first persistent alert outcome", True, notifications.OUTCOME_HELPER_FALLBACK)
        case.check.assert_any_call("fresh install requested helper permission", False, notifications.OUTCOME_HELPER_FALLBACK)
        case.check.assert_any_call("the site is told that the notification is shown", True, {"shown": 1, "errors": []})
        fakes["chromium_log"].assert_called_once_with(case, "first-alert")

    def test_neither_helper_nor_banner_fails(self):
        case = self.make_case()
        fakes = {
            "wait_for_first_alert": lambda *_: None,
            "system_log": mock.Mock(),
            "chromium_log": mock.Mock(),
        }
        with mock.patch.multiple(notifications, **fakes), self.assertRaises(notifications.BrowserError):
            notifications.notify(case, "first-alert", "alert", notifications.ALERT_TITLE,
                                 "note-show", ("first-alert", "note-click"))
        case.check.assert_any_call("first persistent alert outcome", False,
                                   "neither helper prompt nor fallback banner appeared")
        fakes["chromium_log"].assert_called_once_with(case, "first-alert")

    def test_double_shown_event_fails(self):
        case = self.make_case(shown_events=[{"event": "note-show"}, {"event": "note-show"}])
        banner_node = {"frame": {"x": 1000, "y": 40, "width": 320, "height": 80}, "title": notifications.ALERT_TITLE}
        fakes = {
            "wait_for_first_alert": lambda *_: ("banner", banner_node),
            "keyboard_after_click": lambda *_: {"banner gone": True},
            "system_log": mock.Mock(),
            "chromium_log": mock.Mock(),
        }
        with mock.patch.multiple(notifications, **fakes), mock.patch.object(notifications.time, "sleep"):
            notifications.notify(case, "first-alert", "alert", notifications.ALERT_TITLE,
                                 "note-show", ("first-alert", "note-click"))
        case.check.assert_any_call("the site is told that the notification is shown", False,
                                   {"shown": 2, "errors": []})

    def test_second_alert_clicks_proven_temporary_banner_and_records_proof_only_once(self):
        case = self.make_case()
        shown = {"frame": {"x": 0, "y": 0, "width": 100, "height": 80}}
        proof = {"signing": "adhoc", "case": "second persistent alert"}
        with mock.patch.multiple(notifications, alert_evidence=mock.Mock(return_value=proof),
                                 banner=lambda *_: shown, wait_until=lambda condition, *_: condition(),
                                 dismiss_tips_banners=mock.Mock(), system_log=mock.Mock(), chromium_log=mock.Mock(),
                                 keyboard_after_click=lambda *_: {"banner gone": True}), mock.patch("time.sleep"):
            notifications.second_persistent_alert(case)
        case.desktop.click.assert_called_once()
        case.not_tested.assert_called_once_with("the second alert stays on screen until clicked", {**proof, "shown": 1})
        case.check.assert_any_call("the tab has the keyboard once the banner is gone", True, {"banner gone": True})

    def test_second_persistent_alert_checks_stays_on_screen_after_allow(self):
        case = self.make_case()
        banner_node = {"frame": {"x": 1000, "y": 40, "width": 320, "height": 80},
                       "subrole": "AXNotificationCenterAlert", "title": notifications.ALERT_TITLE}
        sleep_calls = []
        fakes = {
            "dismiss_tips_banners": mock.Mock(return_value=0),
            "banner": lambda *_: banner_node,
            "wait_until": lambda condition, *_: condition(),
            "alert_evidence": mock.Mock(return_value=None),
            "keyboard_after_click": lambda *_: {"banner gone": True},
            "system_log": mock.Mock(),
            "chromium_log": mock.Mock(),
        }
        with mock.patch.multiple(notifications, **fakes), mock.patch.object(notifications.time, "sleep", sleep_calls.append):
            notifications.second_persistent_alert(case)
        self.assertIn(8, sleep_calls)
        case.check.assert_any_call("the second alert stays on screen until clicked", banner_node,
                                   {"subrole": "AXNotificationCenterAlert"})
        fakes["chromium_log"].assert_called_once_with(case, "second-alert")

    def test_second_persistent_alert_checks_banner_for_same_duration_as_alert(self):
        case = self.make_case()
        banner_node = {"frame": {"x": 1000, "y": 40, "width": 320, "height": 80},
                       "subrole": "AXNotificationCenterBanner", "title": notifications.ALERT_TITLE}
        sleep_calls = []
        fakes = {
            "dismiss_tips_banners": mock.Mock(return_value=0),
            "banner": lambda *_: banner_node,
            "wait_until": lambda condition, *_: condition(),
            "alert_evidence": mock.Mock(return_value=None),
            "keyboard_after_click": lambda *_: {"banner gone": True},
            "system_log": mock.Mock(),
            "chromium_log": mock.Mock(),
        }
        with mock.patch.multiple(notifications, **fakes), mock.patch.object(notifications.time, "sleep", sleep_calls.append):
            notifications.second_persistent_alert(case)
        self.assertIn(8, sleep_calls)
        case.desktop.click.assert_called_once_with(1160.0, 80.0)
        fakes["chromium_log"].assert_called_once_with(case, "second-alert")

    def test_second_persistent_alert_disappearing_after_8s_records_failure_without_crashing(self):
        case = self.make_case()
        banner_node = {"frame": {"x": 1000, "y": 40, "width": 320, "height": 80},
                       "subrole": "AXNotificationCenterBanner", "title": notifications.ALERT_TITLE}
        sleep_calls = []
        fakes = {
            "dismiss_tips_banners": mock.Mock(return_value=0),
            "alert_evidence": mock.Mock(return_value=None),
            "banner": mock.Mock(side_effect=[banner_node, None]),
            "wait_until": lambda condition, *_: condition(),
            "system_log": mock.Mock(),
            "chromium_log": mock.Mock(),
        }
        with mock.patch.multiple(notifications, **fakes), mock.patch.object(notifications.time, "sleep", sleep_calls.append):
            notifications.second_persistent_alert(case)
        self.assertIn(8, sleep_calls)
        case.check.assert_any_call("the second alert stays on screen until clicked", None,
                                   {"subrole": "AXNotificationCenterBanner"})
        case.desktop.click.assert_not_called()
        fakes["chromium_log"].assert_called_once_with(case, "second-alert")


class TipsAndLogCaptureTests(unittest.TestCase):
    def test_dismiss_tips_banners_closes_tips_and_keeps_shaar_prompt(self):
        tips = {"frame": {"x": 1000, "y": 30, "width": 340, "height": 70}, "title": "Tips", "label": "Welcome to macOS"}
        shaar = {"frame": {"x": 1000, "y": 110, "width": 340, "height": 70}, "title": "“Shaar” Notifications"}
        case = mock.Mock()
        with mock.patch.object(notifications, "alerts", side_effect=[[tips, shaar], [shaar]]),                 mock.patch.object(notifications, "menu_item", return_value=None),                 mock.patch.object(notifications.time, "sleep"):
            dismissed = notifications.dismiss_tips_banners(case)
        self.assertEqual(dismissed, 1)
        case.desktop.click.assert_called_once_with(1003, 35)

    def test_chromium_log_extracts_status_before_and_after(self):
        folder = Path(self.enterContext(tempfile.TemporaryDirectory()))
        stderr_file = folder / "shaar-stderr.log"
        line = ("WARNING:mac_notification_service_un.mm(895)] "
                "UNUserNotificationCenter requestAuthorization failed: "
                "status_before=0 status_after=0 domain=UNErrorDomain code=1")
        stderr_file.write_text(f"startup ok\n{line}\n", encoding="utf-8")
        case = mock.Mock()
        case.browser.stderr_log = stderr_file
        case.browser.data_directories.return_value = [folder]
        notifications.chromium_log(case, "first-alert")
        saved_name, payload = case.save.call_args.args
        self.assertEqual(saved_name, "first-alert-chromium-log.json")
        self.assertEqual(payload["notification_lines"], [line])
        self.assertEqual(payload["stderr_tail"], ["startup ok", line])

    def test_refused_alert_helper_clicks_dont_allow_and_second_alert_is_silent(self):
        from scenarios import notifications_refused as refused
        case = mock.Mock()
        case.site.origin = "http://127.0.0.1:8000"
        case.click_page.side_effect = [10.0, 30.0]
        case.site.events.return_value = []
        case.desktop.windows.return_value = []
        fakes = {
            "wait_for_unwanted_alert_activity": mock.Mock(side_effect=[("helper", "Shaar"), None, None]),
            "answer_question": mock.Mock(),
            "close_alerts": mock.Mock(),
            "banner": mock.Mock(return_value=None),
            "helper_question": mock.Mock(return_value=None),
            "system_log": mock.Mock(),
            "chromium_log": mock.Mock(),
        }
        with mock.patch.multiple(refused, **fakes):
            refused.refused_alerts_open_no_settings(case)
        fakes["answer_question"].assert_called_once_with(case, "Shaar", "Don’t Allow")
        case.check.assert_any_call("first refused alert outcome", True, notifications.OUTCOME_HELPER_REFUSED)
        case.check.assert_any_call("first refused alert shows no banner", True)
        case.check.assert_any_call("first refused alert does not tell the site it was shown", True, [])
        case.check.assert_any_call("second refused alert asks macOS no more", True, None)
        case.check.assert_any_call("second refused alert shows no banner", True)
        case.check.assert_any_call("second refused alert does not tell the site it was shown", True, [])
        case.check.assert_any_call("System Settings stays closed when a refused site sends alerts twice", True)
        fakes["chromium_log"].assert_called_once_with(case, "refused-alerts")

if __name__ == "__main__":
    unittest.main()
