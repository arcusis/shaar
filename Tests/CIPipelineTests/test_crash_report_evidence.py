# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""New crash reports become shard evidence without machine or user details (#3953)."""

from contextlib import redirect_stdout
from datetime import datetime, timezone
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import ci_crash_reports as CRASHES

spec = importlib.util.spec_from_file_location("ci_stage_crash_evidence", ROOT / "scripts/ci-stage.py")
STAGES = importlib.util.module_from_spec(spec)
spec.loader.exec_module(STAGES)

HELPER = "Chromium Helper-2026-01-02-030405.ips"
# Two commands with a one-second gap between them.
COMMANDS = [
    {"name": "verification-signature", "startedAt": 900.0, "seconds": 10.0},
    {"name": "private-multitab-1", "startedAt": 1000.0, "seconds": 20.0},
    {"name": "runner-save-page", "startedAt": 1021.0, "seconds": 40.0},
]
# Everything in a report that names the machine, its user or a page.
IDENTIFYING = {
    "crashReporterKey": "key-5f1d", "bootSessionUUID": "boot-77aa", "sleepWakeUUID": "wake-88bb",
    "incident": "incident-99cc", "userID": 501, "modelCode": "ModelName7,1",
    "procPath": "/Users/someone/Shaar Verification.app/Contents/Chromium Helper",
    "storeInfo": {"deviceIdentifierForVendor": "vendor-11dd"},
    "responsibleProc": "someones-terminal", "coalitionName": "com.example.coalition",
    "trialInfo": {"rollouts": [{"rolloutId": "rollout-22ee"}]},
    "instructionByteStream": {"atPC": "c2VjcmV0"}, "vmRegionInfo": "region-33ff",
    "fieldAddedByALaterMacOS": "future-44gg",
}
SECRETS = ("key-5f1d", "boot-77aa", "wake-88bb", "incident-99cc", "ModelName7,1", "someone", "/Users",
           "vendor-11dd", "com.example.coalition", "rollout-22ee", "c2VjcmV0", "region-33ff",
           "future-44gg", "header-55hh", "accounts.example", "person@example.com", "register-66ii")


def stamp(moment: float) -> str:
    return datetime.fromtimestamp(moment, timezone.utc).strftime("%Y-%m-%d %H:%M:%S.%f")[:-2] + " +0000"


def report_body(launched: float = 1005.0, crashed: float = 1019.5) -> dict:
    return {
        **IDENTIFYING,
        "procName": "Chromium Helper", "pid": 42, "parentProc": "ShaarVerification", "parentPid": 41,
        "procLaunch": stamp(launched), "captureTime": stamp(crashed),
        "osVersion": {"train": "macOS 26.1", "build": "25B1", "releaseType": "User"},
        "exception": {"type": "EXC_BAD_ACCESS", "signal": "SIGSEGV",
                      "subtype": "KERN_INVALID_ADDRESS at 0x0000000000000010"},
        "termination": {"namespace": "DYLD", "code": 1, "indicator": "Library missing",
                        "reasons": ["Library not loaded: @rpath/Example.framework/Example",
                                    "tried: '/Users/someone/My Folder/Example' (no such file)"]},
        "asi": {"libsystem_c.dylib": [
            "abort() called", "page https://accounts.example/path?q=1 for person@example.com"]},
        "faultingThread": 0,
        "threads": [{
            "triggered": True, "name": "CrUtilityMain", "queue": "com.apple.main-thread",
            "threadState": {"x": [{"value": 1, "description": "register-66ii"}],
                            "lr": {"value": 70_000, "description": "register-66ii"}},
            "frames": [{"imageOffset": 4096, "symbol": "ChromeMain", "symbolLocation": 8, "imageIndex": 1},
                       {"imageOffset": 12, "imageIndex": 9}],
        }],
        "usedImages": [
            {"name": "unused.dylib", "path": "/usr/lib/unused.dylib", "uuid": "0"},
            {"name": "Chromium Framework", "uuid": "abc", "base": 65_536, "size": 8192,
             "path": "/Users/someone/Chromium Framework.framework/Chromium Framework"}],
    }


class CrashReportEvidenceTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        root = Path(self.temporary.name)
        self.reports, self.evidence = root / "DiagnosticReports", root / "evidence"
        (self.reports / "Retired").mkdir(parents=True)
        self.evidence.mkdir()

    def write_report(self, name: str = HELPER, written: float = 1030.0, **times) -> Path:
        path = self.reports / name
        path.write_text(json.dumps({"incident_id": "header-55hh", "name": "Chromium Helper"}) + "\n"
                        + json.dumps(report_body(**times), indent=1))
        os.utime(path, (written, written))
        return path

    def collector(self) -> CRASHES.CrashReportCollector:
        return CRASHES.CrashReportCollector(self.evidence, self.reports)

    def collect(self, collector, **options) -> str:
        output = io.StringIO()
        with redirect_stdout(output):
            collector.collect(COMMANDS, **options)
        return output.getvalue()

    def index(self) -> list[dict]:
        return json.loads((self.evidence / CRASHES.INDEX_NAME).read_text())

    def test_saves_only_reports_that_appear_after_the_shard_started(self):
        self.write_report("Chromium Helper-2026-01-01-000000.ips")
        collector = self.collector()
        self.collect(collector)
        self.assertEqual(list(self.evidence.iterdir()), [])
        self.write_report()
        self.write_report("Retired/Shaar-2026-01-02-030406.ips")
        self.write_report("OtherApp-2026-01-02-030407.ips")
        self.collect(collector)
        self.collect(collector)
        self.assertEqual([entry["report"] for entry in self.index()],
                         [HELPER, "Shaar-2026-01-02-030406.ips"])

    def test_published_report_keeps_the_crash_and_drops_machine_and_user_details(self):
        collector = self.collector()
        self.write_report()
        log = self.collect(collector)
        self.assert_no_secrets(log)
        report = json.loads((self.evidence / self.index()[0]["evidence"]).read_text())
        self.assertEqual((report["procName"], report["parentProc"]), ("Chromium Helper", "ShaarVerification"))
        self.assertEqual(report["exception"]["type"], "EXC_BAD_ACCESS")
        self.assertEqual(report["threads"][0]["name"], "CrUtilityMain")
        self.assertEqual(report["threads"][0]["frames"][0],
                         {"imageOffset": 4096, "symbol": "ChromeMain", "symbolLocation": 8,
                          "image": "Chromium Framework"})
        self.assertEqual([image["uuid"] for image in report["images"]], ["abc"])
        self.assertIn("Library not loaded: @rpath/Example.framework/Example", report["termination"]["reasons"])
        self.assertIn("abort() called", report["applicationSpecificInformation"]["libsystem_c.dylib"])

    def test_the_crashed_thread_keeps_its_return_address_as_a_place_in_an_image(self):
        body = report_body()
        thread = CRASHES.public_report(body)["threads"][0]
        self.assertEqual(thread["returnAddress"], {"imageOffset": 4464, "image": "Chromium Framework"})
        self.assertNotIn("threadState", thread)
        for state in ({"lr": {"value": 5}}, {"lr": {"value": "70000"}}, {"lr": 70_000}, [], None):
            with self.subTest(state=state):
                body["threads"][0]["threadState"] = state
                self.assertNotIn("returnAddress", CRASHES.public_report(body)["threads"][0])

    def test_a_shutdown_crash_is_charged_to_the_probe_that_launched_the_process(self):
        collector = self.collector()
        self.write_report(launched=1005.0, crashed=1020.5, written=1030.0)
        log = self.collect(collector)
        entry = self.index()[0]
        self.assertEqual(entry["launchedDuring"], "private-multitab-1")
        self.assertEqual(entry["crashedDuring"], "after private-multitab-1")
        self.assertEqual(entry["writtenDuring"], "runner-save-page")
        self.assertIn("process launched during private-multitab-1", log)
        self.assertIn("report written during runner-save-page", log)

    def test_probe_lookup_outside_every_command(self):
        self.assertEqual(CRASHES.probe_at(COMMANDS, 1.0), "before the first command")
        self.assertEqual(CRASHES.probe_at(COMMANDS, 5000.0), "after runner-save-page")
        self.assertIsNone(CRASHES.probe_at(COMMANDS, None))

    def test_a_report_still_being_written_is_retried_then_recorded_by_name(self):
        collector = self.collector()
        path = self.reports / HELPER
        path.write_text('{"name": "Chromium Helper"}\n{"procName": "/Users/someone')
        os.utime(path, (1030.0, 1030.0))
        self.collect(collector)
        self.assertEqual(list(self.evidence.iterdir()), [])
        self.collect(collector, final=True)
        entry = self.index()[0]
        self.assertFalse(entry["readable"])
        self.assertIsNone(entry["evidence"])
        self.assertEqual(entry["writtenDuring"], "runner-save-page")
        self.assertEqual([item.name for item in self.evidence.iterdir()], [CRASHES.INDEX_NAME])

    def test_unexpected_field_types_do_not_stop_the_shard(self):
        for body in ({"threads": "x", "usedImages": {"a": 1}, "asi": [1], "exception": None},
                     {"threads": [{"frames": [{"imageIndex": True}, None]}], "usedImages": [None],
                      "procLaunch": 5, "captureTime": "yesterday"}):
            with self.subTest(body=body):
                self.assertIsNone(CRASHES.public_report(body)["crashedAt"])

    def test_symlinked_reports_are_not_followed(self):
        collector = self.collector()
        outside = self.write_report("OtherApp.ips")
        (self.reports / HELPER).symlink_to(outside)
        self.collect(collector, final=True)
        self.assertFalse(self.index()[0]["readable"])

    def test_settle_waits_for_a_late_report_from_the_last_probe(self):
        collector = self.collector()
        with (patch.object(CRASHES.time, "sleep", side_effect=lambda _: self.write_report()) as sleep,
              redirect_stdout(io.StringIO())):
            collector.settle(COMMANDS)
        sleep.assert_called_once()
        self.assertEqual(self.index()[0]["report"], HELPER)

    def assert_no_secrets(self, log: str = "") -> None:
        published = log + "".join(path.read_text() for path in self.evidence.iterdir())
        for secret in SECRETS:
            self.assertNotIn(secret, published)

    def test_late_collection_takes_only_reports_written_since_the_command_started(self):
        self.write_report("Shaar-2026-01-01-000000.ips", written=999.0)
        self.write_report(written=1030.0)
        with redirect_stdout(io.StringIO()):
            CRASHES.CrashReportCollector(self.evidence, self.reports, since=1000.0).settle([])
        self.assertEqual([entry["report"] for entry in self.index()], [HELPER])

    def test_first_tab_step_publishes_filtered_reports_only(self):
        self.write_report()
        arguments = ["ci_crash_reports.py", "--directory", str(self.evidence), "--since", "1000", "--seconds", "0"]
        output = io.StringIO()
        with (patch.object(CRASHES.CrashReportCollector.__init__, "__defaults__", (self.reports,)),
              patch.object(sys, "argv", arguments), redirect_stdout(output)):
            self.assertEqual(CRASHES.main(), 0)
        self.assertIn("Crash reports captured: 1", output.getvalue())
        self.assertEqual(self.index()[0]["report"], HELPER)
        self.assert_no_secrets(output.getvalue())

    def test_swift_test_crashes_are_filtered_and_passes_do_not_overwrite_each_other(self):
        self.write_report("swiftpm-testing-helper-2026-01-02-030405.ips")
        self.write_report("ArcusisBrowserPackageTests-2026-01-02-030405.ips")
        self.write_report("Shaar-2026-01-02-030405.ips")
        outside = self.write_report("OtherApp.ips")
        (self.reports / "swiftpm-testing-helper-link.ips").symlink_to(outside)
        output = io.StringIO()
        with (patch.object(CRASHES.CrashReportCollector.__init__, "__defaults__", (self.reports,)),
              patch.object(STAGES, "SWIFT_TEST_CRASH_SETTLE_SECONDS", 0), redirect_stdout(output)):
            for name in ("tests", "isolated-focus"):
                STAGES.save_swift_test_crash_reports(self.evidence, name, started=1000.0)
        for name in ("tests", "isolated-focus"):
            entries = json.loads((self.evidence / f"{name}-crash-reports.json").read_text())
            self.assertEqual([(entry["report"], entry["evidence"]) for entry in entries], [
                ("ArcusisBrowserPackageTests-2026-01-02-030405.ips", f"{name}-crash-report-1.json"),
                ("swiftpm-testing-helper-2026-01-02-030405.ips", f"{name}-crash-report-2.json"),
                ("swiftpm-testing-helper-link.ips", None)])
        self.assert_no_secrets(output.getvalue())

    def test_no_ci_job_copies_a_raw_crash_report(self):
        workflows = "".join(path.read_text() for path in (ROOT / ".github").rglob("*.yml"))
        self.assertNotIn("DiagnosticReports", workflows)
        self.assertNotIn(".ips", workflows)
        self.assertIn("scripts/ci_crash_reports.py --directory", workflows)

    def test_shard_settles_after_the_modes_and_again_after_the_runners(self):
        checks = SimpleNamespace(results=[], directory=self.evidence)

        def run(name, _command, **_options):
            checks.results.append({"name": name, "status": 0})
            return 0

        checks.run = run
        with (patch.object(STAGES, "require_hosted_mac"), patch.object(STAGES, "restore_bundle"),
              patch.object(STAGES, "shard_modes", return_value=[("session-recovery", range(1, 2))]),
              patch.object(STAGES, "shard_runners", return_value=["save-page"]),
              patch.object(STAGES, "CrashReportCollector") as collector):
            settled = []
            collector.return_value.settle.side_effect = lambda results: settled.append(results[-1]["name"])
            STAGES.run_engine_shard(checks, "engine-1", 1, ["save-page"])
        self.assertEqual([item["name"] for item in checks.results],
                         ["verification-signature", "session-recovery-1", "runner-save-page"])
        collector.assert_called_once_with(self.evidence)
        self.assertEqual(collector.return_value.collect.call_count, 2)
        self.assertEqual(settled, ["session-recovery-1", "runner-save-page"])

    def test_the_shard_job_uploads_the_directory_that_holds_the_reports(self):
        workflow = (ROOT / ".github/workflows/ci-engine.yml").read_text()
        action = (ROOT / ".github/actions/ci-evidence/action.yml").read_text()
        self.assertIn("if: failure() || github.event_name == 'schedule'\n        with:\n          stage: engine-shard-${{ matrix.shard }}", workflow)
        self.assertIn("path: build/ci/${{ inputs.stage }}/", action)


if __name__ == "__main__":
    unittest.main()
