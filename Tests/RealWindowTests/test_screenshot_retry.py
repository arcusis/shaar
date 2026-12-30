# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Unit tests for transient screencapture retry in desktop.Desktop.screenshot."""

import contextlib
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts/real_window"))
import desktop


class ScreenshotRetryTests(unittest.TestCase):
    def make_desktop(self):
        return object.__new__(desktop.Desktop)

    def test_retries_once_on_screencapture_nonzero_exit(self):
        desk = self.make_desktop()
        calls = []

        def fake_run(cmd, check, timeout):
            calls.append(cmd)
            if len(calls) == 1:
                raise subprocess.CalledProcessError(1, cmd)
            Path(cmd[-1]).write_bytes(b"PNG")
            return subprocess.CompletedProcess(cmd, 0)

        with tempfile.TemporaryDirectory() as directory, \
                mock.patch.object(desktop.subprocess, "run", side_effect=fake_run), \
                mock.patch.object(desktop.time, "sleep") as sleep, \
                contextlib.redirect_stdout(io.StringIO()):
            target = Path(directory) / "shot.png"
            desk.screenshot(target)
            self.assertEqual(len(calls), 2)
            self.assertTrue(target.is_file())
            sleep.assert_called_once_with(0.5)

    def test_does_not_retry_more_than_once(self):
        desk = self.make_desktop()
        calls = []

        def always_fail(cmd, check, timeout):
            calls.append(cmd)
            raise subprocess.CalledProcessError(1, cmd)

        with tempfile.TemporaryDirectory() as directory, \
                mock.patch.object(desktop.subprocess, "run", side_effect=always_fail), \
                mock.patch.object(desktop.time, "sleep"), \
                contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaises(subprocess.CalledProcessError):
                desk.screenshot(Path(directory) / "shot.png")
            self.assertEqual(len(calls), 2)

    def test_zero_exit_without_file_raises_desktop_error_without_retry(self):
        desk = self.make_desktop()
        with tempfile.TemporaryDirectory() as directory, \
                mock.patch.object(desktop.subprocess, "run") as run_mock:
            with self.assertRaises(desktop.DesktopError):
                desk.screenshot(Path(directory) / "missing.png")
            self.assertEqual(run_mock.call_count, 1)

    def test_timeout_is_not_retried(self):
        desk = self.make_desktop()
        with tempfile.TemporaryDirectory() as directory, \
                mock.patch.object(desktop.subprocess, "run",
                                  side_effect=subprocess.TimeoutExpired("screencapture", 30)) as run_mock:
            with self.assertRaises(subprocess.TimeoutExpired):
                desk.screenshot(Path(directory) / "shot.png")
            self.assertEqual(run_mock.call_count, 1)


if __name__ == "__main__":
    unittest.main()
