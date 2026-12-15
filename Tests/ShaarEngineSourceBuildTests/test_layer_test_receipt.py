# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The source builder records shaar_layer_unittests results in its receipt."""

from __future__ import annotations

import importlib.util
import json
import os
from pathlib import Path
import stat
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


def load_builder():
    spec = importlib.util.spec_from_file_location(
        "build_chromium_157_source_layer_tests", ROOT / "scripts/build-chromium-157-source.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


BUILDER = load_builder()


def gtest_report(tests=90, failures=0, errors=0, disabled=0, skipped=0):
    cases = [{"name": f"Case{index}", "result": "COMPLETED"} for index in range(tests - skipped)]
    cases += [{"name": f"Skipped{index}", "result": "SKIPPED"} for index in range(skipped)]
    return {"tests": tests, "failures": failures, "errors": errors, "disabled": disabled,
            "time": "1.5s", "testsuites": [{"name": "Suite", "testsuite": cases}]}


class LayerTestRecordTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.root = Path(self.directory.name)
        self.binary = self.root / "shaar_layer_unittests"
        self.binary.write_bytes(b"binary")
        self.report = self.root / "report.json"

    def tearDown(self):
        self.directory.cleanup()

    def record(self, report, exit_code=0, timed_out=False):
        if report is not None:
            self.report.write_text(json.dumps(report))
        return BUILDER.layer_test_record(exit_code, self.report, self.binary, timed_out)

    def test_summary_counts_skipped_and_disabled_tests_out_of_the_passes(self):
        summary = BUILDER.gtest_summary(gtest_report(tests=90, disabled=2, skipped=3))
        self.assertEqual(summary["passed"], 85)
        self.assertEqual((summary["tests"], summary["skipped"], summary["disabled"]), (90, 3, 2))

    def test_a_complete_green_run_passes_and_pins_the_binary(self):
        record = self.record(gtest_report())
        self.assertEqual(record["status"], "passed")
        self.assertEqual(record["tests"], 90)
        self.assertEqual(record["binarySha256"], BUILDER.sha256(self.binary))
        self.assertNotIn("reason", record)

    def test_every_kind_of_bad_run_fails_with_a_reason(self):
        cases = {
            "failures": self.record(gtest_report(failures=1), exit_code=1),
            "exit": self.record(gtest_report(), exit_code=139),
            "errors": self.record(gtest_report(errors=2), exit_code=0),
            "too few": self.record(gtest_report(tests=BUILDER.MINIMUM_LAYER_TESTS - 1)),
            "timeout": self.record(gtest_report(), exit_code=None, timed_out=True),
        }
        for name, record in cases.items():
            with self.subTest(case=name):
                self.assertEqual(record["status"], "failed")
                self.assertTrue(record["reason"])

    def test_a_missing_or_malformed_report_fails(self):
        self.report.unlink(missing_ok=True)
        missing = BUILDER.layer_test_record(0, self.report, self.binary)
        self.report.write_text("not json")
        malformed = BUILDER.layer_test_record(0, self.report, self.binary)
        for record in (missing, malformed):
            self.assertEqual(record["status"], "failed")
            self.assertIn("gtest report", record["reason"])

    def test_record_is_written_beside_and_inside_the_patch_receipt(self):
        (self.root / "applied-patches.json").write_text(json.dumps({"schemaVersion": 1}))
        record = self.record(gtest_report())
        BUILDER.record_layer_tests(self.root, record)
        stored = json.loads((self.root / BUILDER.LAYER_TESTS_RECEIPT).read_text())
        receipt = json.loads((self.root / "applied-patches.json").read_text())
        self.assertEqual(stored, record)
        self.assertEqual(receipt["layerTests"], record)
        self.assertEqual(receipt["schemaVersion"], 1)

    def test_record_is_written_without_a_patch_receipt(self):
        BUILDER.record_layer_tests(self.root, self.record(gtest_report()))
        self.assertTrue((self.root / BUILDER.LAYER_TESTS_RECEIPT).is_file())
        self.assertFalse((self.root / "applied-patches.json").exists())


class RunLayerTestsTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.root = Path(self.directory.name)
        self.output = self.root / "out"
        self.output.mkdir()
        self.source = self.root / "src"
        self.source.mkdir()

    def tearDown(self):
        self.directory.cleanup()

    def fake_binary(self, report, exit_code=0):
        body = json.dumps(report)
        script = self.output / BUILDER.SPEC["build"]["layerTestBinary"]
        script.write_text(
            "#!/bin/sh\n"
            "for argument in \"$@\"; do case \"$argument\" in\n"
            "  --gtest_output=json:*) path=${argument#--gtest_output=json:} ;;\n"
            "esac; done\n"
            f"printf '%s' '{body}' > \"$path\"\n"
            f"exit {exit_code}\n")
        script.chmod(script.stat().st_mode | stat.S_IXUSR)

    def test_a_passing_run_is_recorded(self):
        self.fake_binary(gtest_report())
        BUILDER.run_layer_tests(self.source, self.root, self.output, [])
        stored = json.loads((self.root / BUILDER.LAYER_TESTS_RECEIPT).read_text())
        self.assertEqual(stored["status"], "passed")
        self.assertEqual(stored["tests"], 90)

    def test_a_failing_run_is_recorded_before_the_build_stops(self):
        self.fake_binary(gtest_report(failures=2), exit_code=1)
        with self.assertRaisesRegex(RuntimeError, "Layer unit tests failed"):
            BUILDER.run_layer_tests(self.source, self.root, self.output, [])
        stored = json.loads((self.root / BUILDER.LAYER_TESTS_RECEIPT).read_text())
        self.assertEqual(stored["status"], "failed")
        self.assertEqual(stored["failures"], 2)

    def test_a_stale_report_from_an_earlier_run_is_never_reused(self):
        (self.root / BUILDER.LAYER_TESTS_GTEST_REPORT).write_text(json.dumps(gtest_report()))
        script = self.output / BUILDER.SPEC["build"]["layerTestBinary"]
        script.write_text("#!/bin/sh\nexit 0\n")
        script.chmod(script.stat().st_mode | stat.S_IXUSR)
        with self.assertRaisesRegex(RuntimeError, "gtest report"):
            BUILDER.run_layer_tests(self.source, self.root, self.output, [])

    def test_the_manifest_names_the_binary_and_a_timeout(self):
        build = BUILDER.SPEC["build"]
        self.assertEqual(build["layerTestBinary"], "shaar_layer_unittests")
        self.assertGreater(build["timeoutsSeconds"]["layerTests"], 0)


if __name__ == "__main__":
    unittest.main()
