# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import base64
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import plistlib
import re
import sqlite3
import tempfile
import time
import unittest
from unittest import mock
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "probe_sparkle_relaunch", ROOT / "scripts/probe-sparkle-relaunch.py")
probe = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(probe)

# RFC 8032 section 7.1, tests 1 and 2.
SEED_1 = bytes.fromhex("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60")
PUBLIC_1 = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
SIGNATURE_1 = ("e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e3970"
               "1cf9b46bd25bf5f0595bbe24655141438e7a100b")
SEED_2 = bytes.fromhex("4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb")
SIGNATURE_2 = ("92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613"
               "d0f11d8c387b2eaeb4302aeeb00d291612bb0c00")


def passing_result(**changes) -> dict:
    result = dict(exitBoundSeconds=10.0, beforeUnloadPage=False, installAndRelaunchAt=1.0,
                  oldExitedWithoutKill=True, markerAfterOldExit=False, oldQuitKeptSession=True,
                  installedBuild=str(probe.NEW_BUILD), newPid=42, newStartedAfterOldExit=True,
                  newAliveAfterLaunch=True, newKeptSession=True, cookieSetAt=2.0,
                  profileAfterNewQuit={"cookie": True, "history": True}, driverEvents=[])
    result.update(changes)
    return result


class SparkleRelaunchProbeTests(unittest.TestCase):
    def test_ed25519_matches_rfc_8032_vectors(self):
        self.assertEqual(probe.ed25519_public_key(SEED_1).hex(), PUBLIC_1)
        self.assertEqual(probe.ed25519_sign(SEED_1).hex(), SIGNATURE_1)
        self.assertEqual(probe.ed25519_sign(SEED_2, b"\x72").hex(), SIGNATURE_2)

    def test_ed25519_streams_a_file_like_the_in_memory_message(self):
        with tempfile.TemporaryDirectory() as temporary:
            archive = Path(temporary) / "update.zip"
            archive.write_bytes(b"\x72")
            self.assertEqual(probe.ed25519_sign(SEED_2, path=archive).hex(), SIGNATURE_2)

    def test_fixture_info_isolates_identity_data_and_keychain(self):
        info = probe.fixture_info({"CFBundleExecutable": "ArcusisBrowser", "SUFeedURL": "https://x"},
                                  build=1, public_key="key", data_folder="Probe data")
        self.assertEqual(info["CFBundleExecutable"], "ArcusisBrowser")
        self.assertEqual(info["CFBundleIdentifier"], probe.FIXTURE_IDENTIFIER)
        self.assertEqual((info["CFBundleVersion"], info["CFBundleShortVersionString"]), ("1", "0.0.1"))
        self.assertEqual((info["ShaarDataFolderName"], info["ShaarCacheFolderName"]),
                         ("Probe data", "Probe data"))
        self.assertTrue(info["SUFeedURL"].startswith("https://"))
        self.assertEqual(info["SUPublicEDKey"], "key")
        self.assertIs(info["ShaarUseMockKeychain"], True)
        self.assertNotIn("LSEnvironment", info)

    def engine_app(self, folder: Path, program: bytes) -> Path:
        app = folder / "Shaar.app"
        (app / "Contents/Frameworks/Chromium Framework.framework").mkdir(parents=True)
        (app / "Contents/MacOS").mkdir()
        (app / "Contents/MacOS/Browser").write_bytes(program)
        (app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleExecutable": "Browser"}))
        return app

    def test_an_app_without_the_mock_keychain_is_refused_before_anything_starts(self):
        names = b"\0".join(probe.TEST_BUILD_NAMES)
        refused = (b"", *probe.TEST_BUILD_NAMES)
        for option in ("--app", "--new-app"):
            for program in refused:
                with self.subTest(option=option, program=program), \
                        tempfile.TemporaryDirectory() as first, \
                        tempfile.TemporaryDirectory() as second:
                    apps = {"--app": self.engine_app(Path(first), names),
                            "--new-app": self.engine_app(Path(second), names)}
                    self.assertTrue(probe.uses_mock_keychain(apps[option]))
                    probe.executable_path(apps[option]).write_bytes(program)
                    arguments = ["probe", *(str(part) for pair in apps.items() for part in pair)]
                    errors = io.StringIO()
                    with mock.patch("sys.argv", arguments), \
                            mock.patch.object(probe.subprocess, "run") as run, \
                            mock.patch.object(probe, "RunJournal") as journal, \
                            contextlib.redirect_stderr(errors), \
                            self.assertRaises(SystemExit) as stopped:
                        probe.main()
                    self.assertEqual(stopped.exception.code, 2)
                    self.assertIn("this app would use the login keychain", errors.getvalue())
                    run.assert_not_called()
                    journal.assert_not_called()

    def test_the_names_mark_only_code_of_the_verification_setting(self):
        bridge = (ROOT / "Sources/ChromiumBridge/ChromiumShaarBackend.mm").read_text()
        test_code = "".join(re.findall(
            r"^#if defined\(SHAAR_VERIFICATION\)\n(.*?)^#endif", bridge, re.DOTALL | re.MULTILINE))
        for name in probe.TEST_BUILD_NAMES:
            quoted = f'"{name.decode()}"'
            self.assertIn(quoted, test_code)
            self.assertEqual(bridge.count(quoted), test_code.count(quoted))

    def test_appcast_offers_the_new_build_with_its_signature(self):
        signature = base64.b64encode(b"s" * 64).decode()
        root = ET.fromstring(probe.appcast("http://127.0.0.1:1/update.zip", 9, signature))
        namespace = {"sparkle": probe.SPARKLE_NAMESPACE}
        item = root.find("channel/item")
        self.assertEqual(item.find("sparkle:version", namespace).text, str(probe.NEW_BUILD))
        enclosure = item.find("enclosure")
        self.assertEqual(enclosure.get("length"), "9")
        self.assertEqual(enclosure.get(f"{{{probe.SPARKLE_NAMESPACE}}}edSignature"), signature)

    def test_seeded_session_points_every_tab_at_the_loopback_fixture(self):
        session = probe.seeded_session(4321)
        urls = [tab["url"] for space in session["spaces"] for tab in space["tabs"]]
        self.assertEqual(urls, [f"http://127.0.0.1:4321{path}" for path in probe.TAB_PATHS])
        self.assertEqual(len(probe.seeded_tab_ids(session)), len(probe.TAB_PATHS))

    def test_seeded_tab_sets_the_cookie_then_visits_its_guarded_page(self):
        seeded = probe.tab_page("/tab-b", True)
        self.assertIn(b"fetch('/cookie')", seeded)
        self.assertIn(b"location.assign('/visited/tab-b')", seeded)
        self.assertNotIn(b"beforeunload", seeded)
        self.assertIn(b"beforeunload", probe.tab_page("/visited/tab-b", True))
        self.assertNotIn(b"beforeunload", probe.tab_page("/visited/tab-b", False))
        self.assertTrue(probe.is_tab_path("/visited/tab-a"))
        self.assertFalse(probe.is_tab_path("/visited/other"))

    def test_journal_undo_removes_only_the_run_folders(self):
        library = Path.home() / "Library"
        temporary = Path(tempfile.gettempdir()).resolve()
        paths = [library / "Application Support/Shaar Relaunch Probe 0123",
                 library / "Caches/Shaar Relaunch Probe 0123",
                 library / "Caches" / probe.FIXTURE_IDENTIFIER,
                 temporary / "shaar-relaunch-abc",
                 library / "Application Support/Arcusis Browser",
                 library / "Preferences" / probe.FIXTURE_IDENTIFIER,
                 temporary / "other"]
        self.assertEqual(probe.removable_paths([str(path) for path in paths]), paths[:4])
        with tempfile.TemporaryDirectory() as directory:
            journal = probe.RunJournal(Path(directory) / "journal.json")
            self.assertFalse(journal.undo())
            snapshot = b"<plist/>"
            journal.path.write_text(json.dumps({
                "preferences": base64.b64encode(snapshot).decode(), "paths": [str(paths[4])]}))
            with mock.patch.object(probe.subprocess, "run") as run, \
                    mock.patch.object(probe.shutil, "rmtree") as rmtree:
                self.assertTrue(journal.undo())
            domain = probe.FIXTURE_IDENTIFIER
            self.assertEqual([call.args[0] for call in run.call_args_list], [
                ["defaults", "delete", domain], ["defaults", "import", domain, "-"]])
            self.assertEqual(run.call_args_list[1].kwargs["input"], snapshot)
            rmtree.assert_not_called()
            self.assertFalse(journal.path.exists())
            journal.path.write_text(json.dumps({"preferences": None, "paths": []}))
            with mock.patch.object(probe.subprocess, "run") as run:
                journal.undo()
            self.assertEqual([call.args[0] for call in run.call_args_list],
                             [["defaults", "delete", domain]])

    def test_profile_rows_read_cookie_and_history_copies(self):
        with tempfile.TemporaryDirectory() as directory:
            chromium = Path(directory) / "Chromium"
            self.assertEqual(probe.profile_keeps_probe_data(chromium),
                             {"cookie": False, "history": False})
            profile = chromium / "Default"
            (profile / "Network").mkdir(parents=True)
            with sqlite3.connect(profile / "Network/Cookies") as cookies:
                cookies.execute("CREATE TABLE cookies (host_key TEXT, name TEXT)")
                cookies.execute("INSERT INTO cookies VALUES ('127.0.0.1', ?)",
                                (probe.PROBE_COOKIE,))
            with sqlite3.connect(profile / "History") as history:
                history.execute("CREATE TABLE urls (url TEXT)")
                history.execute("INSERT INTO urls VALUES ('http://127.0.0.1:9/tab-a')")
            self.assertEqual(probe.profile_keeps_probe_data(chromium),
                             {"cookie": True, "history": False})
            with sqlite3.connect(profile / "History") as history:
                history.execute("INSERT INTO urls VALUES ('http://127.0.0.1:9/visited/tab-a')")
            self.assertEqual(probe.profile_keeps_probe_data(chromium),
                             {"cookie": True, "history": True})

    def test_process_start_reads_this_process(self):
        pid, started = probe.process_start(os.getpid())
        self.assertEqual(pid, os.getpid())
        self.assertLess(started, time.time())
        self.assertGreater(started, time.time() - 24 * 3600)

    def test_old_exit_time_prefers_the_earliest_known_end(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "driver.log"
            self.assertIsNone(probe.old_exit_time(log, None))
            self.assertEqual(probe.old_exit_time(log, 9.0), 9.0)
            log.write_text("8.5 pid=1 process exit\n")
            self.assertEqual(probe.old_exit_time(log, 9.0), 8.5)

    def test_deadline_caps_each_wait(self):
        deadline = probe.Deadline(5)
        self.assertLessEqual(deadline.remaining(), 5)
        self.assertEqual(deadline.remaining(1), 1)
        self.assertEqual(probe.Deadline(-1).remaining(10), 0)

    def test_session_marker_pid_names_the_process_that_wrote_it(self):
        with tempfile.TemporaryDirectory() as temporary:
            data = Path(temporary)
            self.assertIsNone(probe.session_marker_pid(data))
            (data / ".session-active").write_text("4321\n")
            self.assertEqual(probe.session_marker_pid(data), 4321)
            (data / ".session-active").write_text("")
            self.assertIsNone(probe.session_marker_pid(data))

    def test_saved_tab_ids_reads_nested_tabs_and_ignores_other_ids(self):
        with tempfile.TemporaryDirectory() as temporary:
            data = Path(temporary)
            self.assertEqual(probe.saved_tab_ids(data), set())
            document = {"windows": [{"id": "W", "session": {"spaces": [
                {"id": "S", "tabs": [{"id": "AA"}, {"id": "bb"}]}]}}]}
            (data / "workspace.json").write_text(json.dumps(document))
            self.assertEqual(probe.saved_tab_ids(data), {"aa", "bb"})

    def test_event_time_reads_the_first_matching_driver_event(self):
        with tempfile.TemporaryDirectory() as temporary:
            log = Path(temporary) / "driver.log"
            self.assertIsNone(probe.event_time(log, "driver install-and-relaunch"))
            log.write_text("10.5 pid=1 driver checking\n12.25 pid=1 driver install-and-relaunch\n")
            self.assertEqual(probe.event_time(log, "driver install-and-relaunch"), 12.25)

    def test_evaluate_accepts_a_complete_relaunch(self):
        self.assertEqual(probe.evaluate(passing_result()), [])

    def test_evaluate_reports_an_old_app_that_never_quits(self):
        failures = probe.evaluate(passing_result(oldExitedWithoutKill=False))
        self.assertEqual(failures, ["the old app did not quit within 10 s of Install and Relaunch"])

    def test_evaluate_requires_the_click_in_the_before_unload_case(self):
        result = passing_result(beforeUnloadPage=True)
        self.assertEqual(probe.evaluate(result), ["the beforeunload page never received its click"])
        result["driverEvents"] = ["1.0 pid=1 driver activate-page view=RenderWidgetHostViewCocoa"]
        self.assertEqual(probe.evaluate(result), [])

    def test_evaluate_requires_shaars_update_sheet_for_the_asking_page(self):
        clicked = ["1.0 pid=1 driver activate-page view=RenderWidgetHostViewCocoa"]
        result = passing_result(beforeUnloadPage=True, updateSheetAnswer="install",
                                driverEvents=clicked, updateSheetPressedAt=None,
                                pagePromptInstead=True, oldExitedWithoutKill=False)
        self.assertEqual(probe.evaluate(result), [
            "Shaar's update sheet never asked about the beforeunload page (the page's own "
            "prompt was shown instead)",
            "the old app did not quit within 10 s of Install and Relaunch",
        ])
        result.update(updateSheetPressedAt=3.0, oldExitedWithoutKill=True)
        self.assertEqual(probe.evaluate(result), [
            "Install and Relaunch in the update sheet did not quit without the page prompts"])
        result["driverEvents"] = clicked + [
            "3.1 pid=1 app runtime-quit-without-beforeunload started=1"]
        self.assertEqual(probe.evaluate(result), [])

    def test_evaluate_not_now_keeps_the_app_until_a_later_quit_installs(self):
        clicked = ["1.0 pid=1 driver activate-page view=RenderWidgetHostViewCocoa"]
        held = dict(beforeUnloadPage=True, updateSheetAnswer="not-now", driverEvents=clicked,
                    interface="standard", updateSheetPressedAt=3.0, oldAliveAfterNotNow=True,
                    quitCancelledAfterNotNow=True,
                    afterNotNow="driver after-not-now alive sparkle-windows=0", laterQuitAt=14.0)
        self.assertEqual(probe.evaluate(passing_result(**held)), [])
        failures = probe.evaluate(passing_result(**{
            **held, "oldAliveAfterNotNow": False, "quitCancelledAfterNotNow": False,
            "afterNotNow": "driver after-not-now alive sparkle-windows=1", "laterQuitAt": None,
            "oldExitedWithoutKill": False}))
        self.assertEqual(failures, [
            "the old app did not keep running for 10 s after Not Now",
            "Not Now did not cancel the quit",
            "a Sparkle window was still shown after Not Now "
            "(driver after-not-now alive sparkle-windows=1)",
            "the later quit was never sent",
            "the old app did not quit within 10 s of the later quit",
        ])
        self.assertIn("the old app's main thread did not answer after Not Now",
                      probe.evaluate(passing_result(**{**held, "afterNotNow": None})))

    def test_evaluate_checks_sparkle_windows_only_in_the_standard_interface(self):
        clicked = ["1.0 pid=1 driver activate-page view=RenderWidgetHostViewCocoa"]
        held = dict(beforeUnloadPage=True, updateSheetAnswer="not-now", driverEvents=clicked,
                    interface="headless", updateSheetPressedAt=3.0, oldAliveAfterNotNow=True,
                    quitCancelledAfterNotNow=True, laterQuitAt=14.0,
                    afterNotNow="driver after-not-now alive sparkle-windows=1")
        self.assertEqual(probe.evaluate(passing_result(**held)), [])

    def test_report_only_still_fails_on_a_blocking_case(self):
        results = [{"case": "plain", "passed": True}, {"case": "before-unload", "passed": False},
                   {"case": "not-now", "passed": False}]
        self.assertEqual(probe.exit_status(results, False, []), 1)
        self.assertEqual(probe.exit_status(results, True, []), 0)
        self.assertEqual(probe.exit_status(results, True, ["plain", "not-now"]), 1)
        self.assertEqual(probe.exit_status(results[:1], True, ["plain"]), 0)

    def test_event_time_can_start_after_a_moment(self):
        with tempfile.TemporaryDirectory() as temporary:
            log = Path(temporary) / "driver.log"
            log.write_text("5.0 pid=1 engine engine.quitCancelled\n"
                           "9.0 pid=1 engine engine.quitCancelled\n"
                           "9.5 pid=1 driver after-not-now alive sparkle-windows=0\n")
            self.assertEqual(probe.event_time(log, "engine engine.quitCancelled", after=6), 9.0)
            self.assertIsNone(probe.event_time(log, "engine engine.quitCancelled", after=10))
            self.assertEqual(probe.event_line(log, "driver after-not-now"),
                             "driver after-not-now alive sparkle-windows=0")

    def test_evaluate_reports_session_marker_and_new_version_failures(self):
        failures = probe.evaluate(passing_result(
            markerAfterOldExit=True, oldQuitKeptSession=False, installedBuild="1", newPid=None))
        self.assertEqual(failures, [
            "the old app's quit left the clean-shutdown marker",
            "the old app's quit did not persist the seeded session",
            "the installed bundle is not the new build",
            "the new version did not launch",
        ])
        self.assertEqual(probe.evaluate(passing_result(newAliveAfterLaunch=False)),
                         ["the new version did not stay running"])
        self.assertEqual(probe.evaluate(passing_result(newKeptSession=False)),
                         ["the new version did not keep the seeded session"])

    def test_evaluate_requires_ordered_relaunch_and_saved_profile_data(self):
        self.assertEqual(probe.evaluate(passing_result(newStartedAfterOldExit=False)),
                         ["the new version started before the old process ended"])
        failures = probe.evaluate(passing_result(cookieSetAt=None, profileAfterNewQuit={}))
        self.assertEqual(failures, [
            "the fixture page never set its cookie",
            "the cookie set before the update did not survive into the new version",
            "the history visit before the update did not survive into the new version",
        ])


if __name__ == "__main__":
    unittest.main()
