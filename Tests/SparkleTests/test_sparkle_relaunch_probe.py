# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import base64
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest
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
                  installedBuild=str(probe.NEW_BUILD), newPid=42, newAliveAfterLaunch=True,
                  newKeptSession=True, driverEvents=[])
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
        self.assertEqual(info["LSEnvironment"], {"SHAAR_ENGINE_TESTING": "1"})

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

    def test_guarded_tab_page_asks_to_stay_on_unload(self):
        self.assertIn(b"beforeunload", probe.tab_page("/tab-b", True))
        self.assertNotIn(b"beforeunload", probe.tab_page("/tab-b", False))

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


if __name__ == "__main__":
    unittest.main()
