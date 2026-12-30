# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Starts of the app from other programs, and what is judged about them (#3999). Small programs stand in for it."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from browser import Browser, BrowserError
import evidence
from fake_desktop import fake_desktop
from scenarios import start_inherited
from scenarios.fullscreen import CLIP_COLOUR
from steps import Case

FINDS_SOCKETS = f"""
import os, stat
for number in (0, 1, {start_inherited.HIGHER_NUMBER}):
    assert stat.S_ISSOCK(os.fstat(number).st_mode)
"""


class StartInheritedTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)
        self.reports = self.folder / "reports"
        self.reports.mkdir()
        self.evidence = evidence.Evidence(self.folder / "evidence")
        self.browser = mock.Mock(desktop=fake_desktop(mock.MagicMock), pid=7, app=self.folder / "Shaar.app",
                                 info={"CFBundleExecutable": "Shaar"})
        helpers = self.browser.app / "Contents/Frameworks/E.framework/Versions/1/Helpers"
        (helpers / "Shaar Helper (GPU).app").mkdir(parents=True)
        self.browser.running.return_value = 7
        self.case = Case(self.browser, self.evidence, "start")
        for patch in (mock.patch.object(start_inherited, "CRASH_REPORTS", (self.reports, self.folder / "none")),
                      mock.patch.object(start_inherited.time, "sleep")):
            patch.start()
            self.addCleanup(patch.stop)

    def started(self, start):
        """A real process. It may still write into the folder of the test, so the folder goes only after its end."""
        process = start()
        self.addCleanup(process.wait, 30)
        return process

    def statuses(self):
        return {check.name: check.status for check in self.evidence.checks}

    def test_the_program_gets_a_socket_as_input_as_output_and_under_a_higher_number(self):
        with start_inherited.open_sockets() as start:
            process = start([sys.executable, "-c", FINDS_SOCKETS])
            self.assertEqual(process.wait(30), 0)

    def test_the_shell_gives_the_program_a_pipe_and_a_file(self):
        script = self.folder / "program"
        script.write_text("#!/bin/sh\n[ -p /dev/fd/1 ] && echo pipe\n[ -f /dev/fd/2 ] && echo file >&2\n")
        script.chmod(0o755)
        subprocess.run(start_inherited.shell_command(str(script), self.folder / "shell"), check=True)
        self.assertEqual((self.folder / "shell/output.txt").read_text(), "pipe\n")
        self.assertEqual((self.folder / "shell/errors.txt").read_text(), "file\n")

    def judge(self, name=None, running=7, started=7, error=None):
        """What is said about a start that leaves this report and ends with this process."""
        self.evidence.checks.clear()
        self.browser.pid, self.browser.running.return_value = started, running
        with start_inherited.keeps_running(self.case):
            if name:
                (self.reports / name).write_text("report")
            if error:
                raise error
        return list(self.statuses().values())

    def test_only_the_process_that_was_started_counts_as_running(self):
        self.assertEqual(self.judge(), [evidence.PASS, evidence.PASS])
        for running, started in ((8, 7), (0, 7), (0, 0)):
            with self.subTest(running=running, started=started):
                self.assertEqual(self.judge(running=running, started=started), [evidence.FAIL, evidence.PASS])

    def test_only_a_new_report_about_the_app_or_a_helper_counts(self):
        (self.reports / "Shaar-old.ips").write_text("report")
        self.assertEqual(self.judge("Finder-new.ips"), [evidence.PASS, evidence.PASS])
        for name in ("Shaar-new.ips", "Shaar Helper (GPU)-new.ips"):
            with self.subTest(name=name):
                self.assertEqual(self.judge(name), [evidence.PASS, evidence.FAIL])

    def test_a_start_without_a_window_is_judged_too(self):
        with self.assertRaises(BrowserError):
            self.judge("Shaar-new.ips", running=0, started=0, error=BrowserError("The app showed no window"))
        self.assertEqual(list(self.statuses().values()), [evidence.FAIL, evidence.FAIL])

    def test_the_app_is_started_in_the_given_way(self):
        app = Browser.__new__(Browser)
        app.app = Path("/Applications/Shaar.app")
        with mock.patch.object(Browser, "running", return_value=7), mock.patch.object(Browser, "window"), \
                mock.patch.object(Browser, "has_keyboard", return_value=True), \
                mock.patch("browser.subprocess.run") as finder:
            start = mock.Mock()
            app.launch(start)
            start.assert_called_once_with()
            finder.assert_not_called()
            app.launch()
            finder.assert_called_once()

    def test_every_way_to_start_gets_the_same_checks(self):
        program = self.folder / "Shaar.app/Contents/MacOS/Shaar"
        program.parent.mkdir(parents=True)
        program.write_text("#!/bin/sh\nexit 0\n")
        program.chmod(0o755)
        starts = []
        self.browser.app = self.folder / "Shaar.app"
        self.browser.launch = lambda start=None: starts.append(self.started(start) if start else "open")
        self.browser.window.return_value = {"frame": {"x": 0, "y": 0, "width": 800, "height": 600}}
        self.browser.desktop.windows.return_value = []
        self.browser.desktop.pixels.return_value = [CLIP_COLOUR]
        start_inherited.run(self.browser, self.evidence)
        self.assertEqual({check.status for check in self.evidence.checks}, {evidence.PASS})
        self.assertEqual(len(starts), 3)
        self.assertEqual([process.wait(30) for process in starts if process != "open"], [0, 0])
        self.assertEqual(self.browser.start_clean.call_count, 4)
        same = {"the browser window opens", "a page loads and is drawn", "the app still runs 20 seconds later",
                "macOS wrote no crash report"}
        for case in list(start_inherited.CASES)[:4]:
            with self.subTest(case=case):
                self.assertLessEqual(same, {check.name for check in self.evidence.checks if check.case == case})


if __name__ == "__main__":
    unittest.main()
