# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The shipping isolation proof finds private markers on disk and gates release uploads."""

import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "shipping_isolation", REPO / "scripts" / "shipping_isolation.py")
isolation = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = isolation
SPEC.loader.exec_module(isolation)

RUN_ID = "6A5985C5-A6AB-49F9-84E5-06F3C9DDA521"
PIN = {"releaseTag": "engine-157.0.8103.51-shaar.63", "sha256": "f" * 64}


def passing_receipt():
    return {
        "schema": 1, "passed": True, "commit": "a" * 40, "crashReports": [],
        "bundle": {"engineReleaseTag": PIN["releaseTag"], "engineSHA256": PIN["sha256"],
                   "version": "0.3.3", "build": "10", "configuration": "release"},
        "signature": {"verifiedDeepStrict": True, "hardenedRuntime": True},
        "unsafeNavigation": {"passed": True},
        "privateWindow": {"passed": True},
        "postExitDiskAudit": {"passed": True},
    }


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
                      "chromiumVersion": "157.0.8103.51"}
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

    def test_scan_roots_cover_new_temporary_entries_but_not_older_ones(self):
        temp = self.base / "T"
        (temp / "older").mkdir(parents=True)
        (temp / "newer").mkdir()
        cache = self.base / "C"

        roots = isolation.scan_roots(self.home, temp, {"older"}, [self.probe], cache, "bundle.id")

        labels = {(root.label, root.path.name) for root in roots}
        self.assertIn(("new user temporary entry", "newer"), labels)
        self.assertNotIn(("new user temporary entry", "older"), labels)
        self.assertIn(("user cache for the verification bundle", "bundle.id"), labels)
        self.assertTrue(next(root for root in roots if root.path == self.probe).probe_root)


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
        debug = passing_receipt()
        debug["bundle"]["configuration"] = "debug"
        self.assertTrue(self.errors(debug))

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
            self.assertEqual(isolation.main(arguments + ["--commit", "a" * 40]), 0)
            self.assertEqual(isolation.main(arguments + ["--commit", "b" * 40]), 1)


if __name__ == "__main__":
    unittest.main()
