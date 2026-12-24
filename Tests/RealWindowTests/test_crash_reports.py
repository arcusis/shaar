# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A report of macOS turns the scenario red in which the program ended. The reports here are planted."""

from datetime import datetime, timezone
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts/real_window"))
import crash_reports
import evidence
import run as runner


HELPER = "Shaar Helper (GPU)"
OTHER_HELPERS = ("Chromium Helper", "Chromium Helper (GPU)", "Shaar Helper", HELPER)
OWN, OTHER = "4C4C4490-5555-3144-A11E-4CCAFED62FDC", "9E3EBCEE-D4B7-3CFA-AE67-F9D7A6544E97"
INFO = {"CFBundleExecutable": "ArcusisBrowser", "CFBundleShortVersionString": "0.3.5"}


class CrashReportTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)
        self.reports = self.folder / "DiagnosticReports"
        self.reports.mkdir()
        self.app = self.folder / "Shaar.app"
        for program in ("Contents/MacOS/ArcusisBrowser",
                        f"Contents/Frameworks/E.framework/Versions/1/Helpers/{HELPER}.app/Contents/MacOS/{HELPER}"):
            (self.app / program).parent.mkdir(parents=True)
            (self.app / program).touch()
        self.own_uuid = OWN
        self.evidence = evidence.Evidence(self.folder / "evidence")
        self.now = 1_800_000_000.0
        self.said = "opened https://example.com/a?b=c\nread /tmp/somebody/file\nthe last words"
        self.commands = mock.Mock(side_effect=lambda command, **_: mock.Mock(stdout=self.said))
        for patch in (mock.patch.object(crash_reports.subprocess, "run", self.commands),
                      mock.patch.object(crash_reports.reports_about, "__defaults__", ((self.reports,),)),
                      mock.patch.object(crash_reports.time, "time", lambda: self.now),
                      mock.patch.object(crash_reports.time, "sleep"),
                      mock.patch.object(crash_reports, "wait_until", lambda ready, *_: ready()),
                      mock.patch.object(crash_reports, "binary_uuid", lambda _: self.own_uuid),
                      mock.patch("builtins.print")):
            patch.start()
            self.addCleanup(patch.stop)

    def plant(self, program="ArcusisBrowser", uuid=OWN, ago=0.0, body=None):
        moment = datetime.fromtimestamp(self.now - ago, timezone.utc)
        report = body or json.dumps({"procName": program, "captureTime": moment.strftime("%Y-%m-%d %H:%M:%S.%f %z"),
                                     "exception": {"type": "EXC_BREAKPOINT"}, "procPath": "somebody",
                                     "threads": [], "usedImages": []})
        number = len(list(self.reports.iterdir()))
        (self.reports / f"{program}-2026-12-24-00000{number}.ips").write_text(
            json.dumps({"app_name": "x", "slice_uuid": uuid and uuid.lower()}) + "\n" + report)

    def run_scenarios(self, compared_only=False, **planted):
        """Runs three scenarios of a minute each. `planted`: what happens in one of them, by its name."""
        def run_scenario(name, *_):
            self.now += 30
            for plant in planted.get(name, ()):
                plant()
            self.now += 30

        watch = crash_reports.CrashWatch(self.app, INFO, compared_only)
        with mock.patch.object(runner, "run_scenario", run_scenario):
            runner.run_all(["tabs", "windows", "launch"], mock.Mock(), self.evidence, watch)
        return {check.case: check.status for check in self.evidence.checks if check.name == crash_reports.CHECK}

    def test_a_job_without_a_report_is_green_in_every_scenario(self):
        self.plant(ago=500)  # Of an earlier job.
        self.assertEqual(self.run_scenarios(), dict.fromkeys(("tabs", "windows", "launch"), evidence.PASS))

    def test_a_report_about_the_app_or_a_helper_turns_its_scenario_red(self):
        for program in ("ArcusisBrowser", HELPER):
            with self.subTest(program=program):
                self.evidence.checks.clear()
                found = self.run_scenarios(windows=[lambda: self.plant(program)])
                self.assertEqual(found, {"tabs": evidence.PASS, "windows": evidence.FAIL, "launch": evidence.PASS})

    def test_a_run_that_is_cut_off_names_the_scenario_and_does_not_wait_for_reports(self):
        def stop():
            raise KeyboardInterrupt

        with self.assertRaises(KeyboardInterrupt):
            self.run_scenarios(windows=[stop])
        self.assertEqual([(check.key, check.status, check.detail) for check in self.evidence.checks],
                         [("session / every scenario runs to its end", evidence.FAIL,
                           "The run was stopped during windows")])
        with mock.patch.object(runner.signal, "signal") as handlers, self.assertRaises(KeyboardInterrupt):
            runner.stop_once()
        self.assertEqual({call.args[1] for call in handlers.call_args_list}, {runner.signal.SIG_IGN})

    def test_a_report_that_is_written_late_belongs_to_the_scenario_of_the_crash(self):
        found = self.run_scenarios(launch=[lambda: self.plant(ago=45)])
        self.assertEqual([name for name, status in found.items() if status == evidence.FAIL], ["windows"])

    def test_a_crash_at_the_very_end_is_seen_although_its_report_takes_25_seconds(self):
        def sleep(seconds):
            if seconds >= 25:
                self.plant()

        with mock.patch.object(crash_reports.time, "sleep", sleep):
            self.assertEqual(self.run_scenarios()["launch"], evidence.FAIL)

    def test_what_is_kept_can_be_published(self):
        self.run_scenarios(tabs=[self.plant])
        (kept,) = (self.folder / "evidence/tabs").glob("crash-*.json")
        self.assertEqual(json.loads(kept.read_text())["exception"], {"type": "EXC_BREAKPOINT"})
        self.assertNotIn("somebody", kept.read_text())

    def test_the_log_before_the_end_stays_without_paths_and_addresses(self):
        self.run_scenarios(tabs=[self.plant])
        (kept,) = (self.folder / "evidence/tabs").glob("log-*.json")
        said = json.loads(kept.read_text())
        self.assertEqual(said["log"][-1], "the last words")
        self.assertTrue(said["memory now"])
        for hidden in ("example.com", "somebody"):
            self.assertNotIn(hidden, kept.read_text())
        command = self.commands.call_args_list[0].args[0]
        start, end = (datetime.strptime(command[command.index(name) + 1], "%Y-%m-%d %H:%M:%S").timestamp()
                      for name in ("--start", "--end"))
        self.assertEqual((start, end), (1_800_000_030 - 120, 1_800_000_030 + 15))

    def test_without_a_report_nobody_reads_the_log(self):
        self.run_scenarios()
        self.commands.assert_not_called()

    def test_a_report_that_cannot_be_read_is_red_too(self):
        self.assertEqual(self.run_scenarios(tabs=[lambda: self.plant(body="half a rep")])["tabs"], evidence.FAIL)

    def test_other_programs_do_not_count(self):
        found = self.run_scenarios(tabs=[lambda: self.plant("Finder"), lambda: self.plant("ArcusisBrowserTests")])
        self.assertEqual(found["tabs"], evidence.PASS)

    def test_another_version_is_only_noted_whatever_its_helpers_are_called(self):
        for program in ("ArcusisBrowser", *OTHER_HELPERS):
            with self.subTest(program=program):
                self.evidence.checks.clear()
                found = self.run_scenarios(tabs=[lambda: self.plant(program, uuid=OTHER)])
                self.assertEqual(found["tabs"], evidence.NOT_TESTED)
        self.evidence.checks.clear()
        both = [lambda: self.plant(uuid=OTHER), self.plant]
        self.assertEqual(self.run_scenarios(tabs=both)["tabs"], evidence.FAIL)

    def test_a_released_build_is_only_compared(self):
        self.assertEqual(self.run_scenarios(compared_only=True, tabs=[self.plant])["tabs"], evidence.NOT_TESTED)

    def test_a_crash_counts_when_nobody_can_tell_the_version(self):
        self.assertEqual(self.run_scenarios(tabs=[lambda: self.plant(uuid=None)])["tabs"], evidence.FAIL)
        self.evidence.checks.clear()
        self.own_uuid = crash_reports.UNKNOWN
        self.assertEqual(self.run_scenarios(tabs=[lambda: self.plant(uuid=OTHER)])["tabs"], evidence.FAIL)

    def test_the_log_names_the_helpers_of_both_versions(self):
        self.run_scenarios(tabs=[self.plant])
        asked = self.commands.call_args_list[0].args[0]
        predicate = asked[asked.index("--predicate") + 1]
        for name in ("Chromium Helper", "Shaar Helper"):
            self.assertIn(f'process BEGINSWITH "{name}"', predicate)

    def test_a_look_that_fails_is_no_pass(self):
        with mock.patch.object(crash_reports.CrashWatch, "judge", side_effect=OSError("no folder")), \
                mock.patch("traceback.print_exc"):
            self.assertEqual(self.run_scenarios(), {"session": evidence.FAIL})


if __name__ == "__main__":
    unittest.main()
