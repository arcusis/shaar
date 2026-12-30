# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The shipping isolation proof finds private markers on disk and gates release uploads."""

import contextlib
import importlib.util
import io
import json
import plistlib
import struct
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest.mock import patch


REPO = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "shipping_isolation", REPO / "scripts" / "shipping_isolation.py")
isolation = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = isolation
SPEC.loader.exec_module(isolation)

def write_macho(path, uuid_bytes, magic=0xfeedfacf):
    """A minimal thin 64-bit Mach-O header with a segment command and then LC_UUID."""
    segment = struct.pack("<II", 0x19, 72) + bytes(64)
    uuid_command = struct.pack("<II", 0x1b, 24) + uuid_bytes
    commands = segment + uuid_command
    header = struct.pack("<IiiIIIII", magic, 0x0100000C, 0, 6, 2, len(commands), 0, 0)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(header + commands + bytes(16))


RUN_ID = "6A5985C5-A6AB-49F9-84E5-06F3C9DDA521"
PIN = {"releaseTag": "engine-157.0.8103.51-shaar.63", "sha256": "f" * 64}


def passing_receipt():
    return {
        "schema": 2, "passed": True, "commit": "a" * 40, "crashReports": [],
        "bundle": {"engineReleaseTag": PIN["releaseTag"], "engineSHA256": PIN["sha256"],
                   "version": "0.3.3", "build": "10"},
        "engine": {"matchesPin": True},
        "signature": {"verifiedDeepStrict": True, "hardenedRuntime": True, "adHoc": True,
                      "libraryValidationDisabled": True},
        "unsafeNavigation": {"passed": True},
        "privateWindow": {"passed": True},
        "postExitDiskAudit": {"passed": True},
    }


class CrashReportTests(unittest.TestCase):
    def test_a_report_that_macos_writes_late_is_found(self):
        reports = {"crash": {"Shaar-old.ips"}, "fault": set()}

        def names(prefixes=None):
            return set(reports["fault" if prefixes else "crash"])

        def write_late(seconds):
            if seconds >= 25:
                reports["crash"].add("Shaar-new.ips")
                reports["fault"].add("ExcUserFault_Shaar-new.ips")

        with patch.object(isolation, "crash_names", names), \
                patch.object(isolation.time, "sleep", write_late):
            found = isolation.reports_since({"Shaar-old.ips"}, set())
        self.assertEqual(found, (["Shaar-new.ips"], ["ExcUserFault_Shaar-new.ips"]))


class PrivateWindowEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="isolation-tests-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def write_phase(self, phase, marker, run_id=RUN_ID, leaves_no_data=True):
        evidence = {
            "runID": run_id,
            "checks": {"productPrivateWindowCloseLeavesNoData": leaves_no_data},
            "privateDiskArtifactAudit": {"passed": True, "privateUUIDMarker": marker},
        }
        (self.root / f"{phase}-private-window.json").write_text(json.dumps(evidence))

    def test_passing_run_yields_both_storage_markers_and_private_page_paths(self):
        (self.root / "private-window-summary.json").write_text(json.dumps({"passed": True}))
        self.write_phase("initial", "1111")
        self.write_phase("restart", "2222")

        result, markers = isolation.private_window_result(0, self.root)

        self.assertTrue(result["passed"])
        self.assertEqual(result["runID"], RUN_ID)
        texts = {marker.text for marker in markers}
        self.assertEqual(texts, {"1111", "2222", f"private-window-{RUN_ID.lower()}-",
                                 f"private-product-{RUN_ID.lower()}"})
        # The normal control page shares the run id but must never count as a private marker.
        self.assertFalse(any(text in f"/private-window-normal-{RUN_ID.lower()}" for text in texts))

    def test_failed_close_check_exit_code_or_missing_summary_fails(self):
        self.write_phase("initial", "1111")
        self.write_phase("restart", "2222", leaves_no_data=False)
        (self.root / "private-window-summary.json").write_text(json.dumps({"passed": True}))
        self.assertFalse(isolation.private_window_result(0, self.root)[0]["passed"])
        self.write_phase("restart", "2222")
        self.assertFalse(isolation.private_window_result(1, self.root)[0]["passed"])
        (self.root / "private-window-summary.json").unlink()
        self.assertFalse(isolation.private_window_result(0, self.root)[0]["passed"])
        self.assertFalse(isolation.private_window_result(0, None)[0]["passed"])

    def test_mismatched_run_ids_yield_no_page_markers(self):
        (self.root / "private-window-summary.json").write_text(json.dumps({"passed": True}))
        self.write_phase("initial", "1111")
        self.write_phase("restart", "2222", run_id="00000000-0000-0000-0000-000000000000")

        result, markers = isolation.private_window_result(0, self.root)

        self.assertFalse(result["passed"])
        self.assertEqual(len(markers), 2)


class UnsafeNavigationEvidenceTests(unittest.TestCase):
    def test_requires_exit_zero_passed_report_and_the_unsafe_scheme_check(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            report = {"passed": True, "checks": [isolation.UNSAFE_NAVIGATION_CHECK],
                      "chromiumVersion": "159.0.8154.113"}
            (root / "initial.json").write_text(json.dumps(report))
            self.assertTrue(isolation.unsafe_navigation_result(0, root)["passed"])
            self.assertFalse(isolation.unsafe_navigation_result(1, root)["passed"])
            (root / "initial.json").write_text(json.dumps(report | {"checks": ["other"]}))
            self.assertFalse(isolation.unsafe_navigation_result(0, root)["passed"])
        self.assertFalse(isolation.unsafe_navigation_result(0, None)["passed"])


class DiskAuditTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="isolation-tests-")
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.probe = self.base / "probe"
        self.home = self.base / "home"
        (self.probe / "Chromium/Default").mkdir(parents=True)
        (self.home / "Library/Caches").mkdir(parents=True)
        (self.probe / "Chromium/Default/History").write_bytes(b"normal history")
        self.markers = [isolation.Marker("a", "secret-one"), isolation.Marker("b", "secret-two"),
                        isolation.Marker("c", "secret-three"), isolation.Marker("d", "secret-four")]
        self.roots = [isolation.ScanRoot("probe data root", self.probe, probe_root=True),
                      isolation.ScanRoot("disposable HOME", self.home)]

    def test_clean_roots_pass_and_count_scanned_files(self):
        audit = isolation.disk_audit(self.roots, self.markers)

        self.assertTrue(audit["passed"])
        self.assertEqual(audit["filesScanned"], 1)
        self.assertEqual(audit["matches"], [])

    def test_utf8_and_utf16_markers_anywhere_in_app_data_fail(self):
        (self.probe / "Chromium/Default/Cookies").write_bytes(b"\0secret-two\0")
        (self.home / "Library/Caches/state").write_bytes("x secret-four".encode("utf-16-le"))

        audit = isolation.disk_audit(self.roots, self.markers)

        self.assertFalse(audit["passed"])
        self.assertEqual(
            sorted((match["location"], match["marker"], match["path"]) for match in audit["matches"]),
            [("disposable HOME", "d", "Library/Caches/state"),
             ("probe data root", "b", "Chromium/Default/Cookies")])

    def test_markers_split_across_read_chunks_are_found(self):
        path = self.home / "Library/Caches/large"
        path.write_bytes(b"x" * 9 + b"secret-three" + b"y" * 9)
        original = isolation.READ_CHUNK_BYTES
        isolation.READ_CHUNK_BYTES = 8
        self.addCleanup(setattr, isolation, "READ_CHUNK_BYTES", original)

        found = isolation.markers_in_file(path, self.markers)

        self.assertEqual([marker.name for marker in found], ["c"])

    def test_harness_reports_at_the_probe_root_top_level_are_not_app_data(self):
        for name in ("initial.json", "restart-private-window.json", "initial.log",
                     "private-window-summary.json", "engine-phase-state.json"):
            (self.probe / name).write_text("secret-one")
        (self.probe / "workspace.json").write_text("secret-one")
        (self.probe / "Chromium/initial.json").write_text("secret-one")
        (self.home / "initial.json").write_text("secret-one")

        matches = isolation.disk_audit(self.roots, self.markers)["matches"]

        self.assertEqual(sorted(match["path"] for match in matches),
                         ["Chromium/initial.json", "initial.json", "workspace.json"])

    def test_missing_markers_or_no_scanned_files_never_pass(self):
        self.assertFalse(isolation.disk_audit(self.roots, self.markers[:2])["passed"])
        empty = [isolation.ScanRoot("disposable HOME", self.base / "missing")]
        self.assertFalse(isolation.disk_audit(empty, self.markers)["passed"])

    def temp_roots(self):
        """A user temp directory holding the probe root and HOME, as on the probe host."""
        temp = self.base / "T"
        probe, home = temp / "probe", temp / "home"
        (probe / "Chromium").mkdir(parents=True)
        home.mkdir()
        (temp / "com.arcusis.browser.verification").mkdir()
        return temp, probe, home

    def test_temporary_files_changed_during_the_run_are_searched_wherever_they_are(self):
        temp, probe, home = self.temp_roots()
        older = temp / "com.arcusis.browser.verification" / "older"
        older.write_text("secret-one from an earlier run")
        time.sleep(0.05)
        started = time.time()
        # A new top-level file such as Chromium's scoped temp files, and a new file in a directory
        # that existed before the run.
        (temp / ".org.chromium.Chromium.abc123").write_bytes(b"secret-two")
        (temp / "com.arcusis.browser.verification" / "page").write_bytes(b"secret-three")
        (probe / "initial.json").write_text("secret-four")

        roots = isolation.scan_roots(home, temp, started, [probe], self.base / "C", "bundle.id")
        audit = isolation.disk_audit(roots, self.markers)

        found = sorted((match["location"], match["marker"], match["path"])
                       for match in audit["matches"])
        temp_label = "user temporary directory, changed during the run"
        self.assertEqual(found, [
            (temp_label, "b", ".org.chromium.Chromium.abc123"),
            (temp_label, "c", "com.arcusis.browser.verification/page"),
        ])

    def test_known_roots_inside_temp_are_searched_once_under_their_own_rules(self):
        temp, probe, home = self.temp_roots()
        (probe / "Chromium/Cookies").write_bytes(b"secret-one")
        (home / "state").write_bytes(b"secret-two")

        roots = isolation.scan_roots(home, temp, time.time() - 60, [probe], self.base / "C",
                                     "bundle.id")
        matches = isolation.disk_audit(roots, self.markers)["matches"]

        self.assertEqual(sorted((match["location"], match["path"]) for match in matches),
                         [("disposable HOME", "state"), ("probe data root", "Chromium/Cookies")])
        labels = {root.label for root in roots}
        self.assertIn("user cache for the verification bundle", labels)
        self.assertTrue(next(root for root in roots if root.path == probe).probe_root)


class EngineIdentityTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="isolation-tests-")
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.app = self.base / "Shaar Verification.app"
        self.embedded = self.app / "Contents/Frameworks/Chromium Framework.framework"
        self.pinned = self.base / "Chromium Framework.framework"

    def test_reads_the_linker_uuid(self):
        path = self.base / "binary"
        write_macho(path, bytes(range(16)))
        self.assertEqual(isolation.macho_uuid(path), "00010203-0405-0607-0809-0A0B0C0D0E0F")
        write_macho(path, bytes(range(16)), magic=0xcafebabe)
        self.assertIsNone(isolation.macho_uuid(path))
        path.write_bytes(b"short")
        self.assertIsNone(isolation.macho_uuid(path))
        self.assertIsNone(isolation.macho_uuid(self.base / "missing"))

    def test_embedded_engine_must_be_the_pinned_build(self):
        write_macho(self.embedded / isolation.ENGINE_BINARY, b"\x01" * 16)
        write_macho(self.pinned / isolation.ENGINE_BINARY, b"\x01" * 16)
        self.assertTrue(isolation.engine_evidence(self.app, self.pinned)["matchesPin"])
        write_macho(self.pinned / isolation.ENGINE_BINARY, b"\x02" * 16)
        self.assertFalse(isolation.engine_evidence(self.app, self.pinned)["matchesPin"])
        self.assertFalse(isolation.engine_evidence(self.base / "missing.app", self.base)["matchesPin"])


class BundleEvidenceTests(unittest.TestCase):
    def test_reads_version_and_keychain_from_the_bundle_and_the_engine_from_the_pin(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / "Shaar Verification.app"
            (app / "Contents").mkdir(parents=True)
            info = {"CFBundleIdentifier": "com.arcusis.browser.verification",
                    "CFBundleShortVersionString": "0.3.3", "CFBundleVersion": "10",
                    "ShaarUseMockKeychain": True}
            (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))

            bundle = isolation.bundle_evidence(app, PIN)

        self.assertEqual(bundle, {
            "identifier": "com.arcusis.browser.verification", "version": "0.3.3", "build": "10",
            "mockKeychain": True, "engineReleaseTag": PIN["releaseTag"],
            "engineSHA256": PIN["sha256"]})
        signature = {"adHoc": True, "libraryValidationDisabled": True}
        scope = isolation.proof_scope(signature, bundle)
        self.assertIn("mock keychain", scope)
        self.assertIn("ad hoc signature, hardened runtime, library validation off", scope)
        self.assertIn("login keychain", isolation.proof_scope(signature, {}))


class ReceiptCheckTests(unittest.TestCase):
    def errors(self, receipt, **overrides):
        expected = dict(commit="a" * 40, pin=PIN, version="0.3.3", build="10") | overrides
        return isolation.receipt_errors(receipt, **expected)

    def test_matching_passing_receipt_proves_the_release(self):
        self.assertEqual(self.errors(passing_receipt()), [])

    def test_receipt_for_other_source_engine_or_version_is_rejected(self):
        self.assertTrue(self.errors(passing_receipt(), commit="b" * 40))
        self.assertTrue(self.errors(passing_receipt(), pin=PIN | {"sha256": "0" * 64}))
        self.assertTrue(self.errors(passing_receipt(), version="0.3.4"))
        self.assertTrue(self.errors(passing_receipt(), build="11"))
        other_engine = passing_receipt()
        other_engine["engine"]["matchesPin"] = False
        self.assertTrue(self.errors(other_engine))
        self.assertTrue(self.errors(passing_receipt() | {"engine": {}}))

    def test_signing_mode_must_be_recorded_and_only_ad_hoc_may_drop_library_validation(self):
        team = passing_receipt()
        team["signature"] |= {"adHoc": False, "teamIdentifier": "F9Z784RA6D"}
        self.assertEqual(self.errors(team), ["library validation is off on a Team ID signature"])
        team["signature"]["libraryValidationDisabled"] = False
        self.assertEqual(self.errors(team), [])
        unrecorded = passing_receipt()
        del unrecorded["signature"]["libraryValidationDisabled"]
        self.assertEqual(self.errors(unrecorded), ["signing mode is not recorded"])

    def test_any_failed_part_or_crash_is_rejected(self):
        for key, field in (("signature", "hardenedRuntime"), ("signature", "verifiedDeepStrict"),
                           ("unsafeNavigation", "passed"), ("privateWindow", "passed"),
                           ("postExitDiskAudit", "passed")):
            with self.subTest(part=key, field=field):
                receipt = passing_receipt()
                receipt[key][field] = False
                self.assertTrue(self.errors(receipt))
        crashed = passing_receipt() | {"crashReports": ["ShaarVerification-1.ips"]}
        self.assertTrue(self.errors(crashed))
        self.assertTrue(self.errors(passing_receipt() | {"passed": False}))
        self.assertTrue(self.errors(None))
        self.assertTrue(self.errors({"schema": 2}))

    def test_check_command_reads_files_and_exits_nonzero_on_mismatch(self):
        with tempfile.TemporaryDirectory() as directory:
            receipt = Path(directory) / "receipt.json"
            pin = Path(directory) / "pin.json"
            receipt.write_text(json.dumps(passing_receipt()))
            pin.write_text(json.dumps(PIN))
            arguments = ["check", "--receipt", str(receipt), "--pin", str(pin),
                         "--bundle-version", "0.3.3", "--build-version", "10"]
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(isolation.main(arguments + ["--commit", "a" * 40]), 0)
            self.assertIn("ad hoc signature, hardened runtime, library validation off",
                          output.getvalue())
            with contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(isolation.main(arguments + ["--commit", "b" * 40]), 1)


if __name__ == "__main__":
    unittest.main()
