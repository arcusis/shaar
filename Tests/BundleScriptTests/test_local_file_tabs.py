# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from contextlib import nullcontext
import importlib.util
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest import mock


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("local_file_tabs", ROOT / "scripts/test-local-file-tabs.py")
PROBE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PROBE)


class LocalFileTabsTests(unittest.TestCase):
    def test_only_the_initial_sandbox_process_gets_the_binary_bookmark(self):
        bookmark = b"book\x00\xff\r\n"
        with (
            tempfile.TemporaryDirectory() as directory,
            mock.patch.object(PROBE, "probe_directory", return_value=nullcontext(Path(directory))),
            mock.patch.object(PROBE, "tempfile") as external,
            mock.patch.object(PROBE, "wait_for_helpers"),
            mock.patch.object(PROBE, "subprocess") as process,
            mock.patch.object(PROBE, "read_report") as report,
        ):
            external.TemporaryDirectory.return_value = tempfile.TemporaryDirectory()
            process.check_output.return_value = bookmark
            process.run.return_value = subprocess.CompletedProcess([], 0, stderr=b"")
            report.side_effect = [
                {"passed": True, "phase": "initial", "details": {"savedTabID": "saved"}},
                {"passed": True, "phase": "restore"},
            ]
            result = PROBE.run_probe(Path("Test.app/Contents/MacOS/Test"), Path("Framework"), sandbox=True)
            self.assertTrue(result["passed"])
            initial, restore = process.run.call_args_list
            command = initial.args[0]
            self.assertEqual(command[command.index("--probe-html-grant") + 1], "-")
            self.assertEqual(initial.kwargs["input"], bookmark)
            self.assertNotIn("--probe-html-grant", restore.args[0])
            self.assertEqual(restore.kwargs["input"], b"")
            self.assertIn("--probe-require-scope", restore.args[0])
