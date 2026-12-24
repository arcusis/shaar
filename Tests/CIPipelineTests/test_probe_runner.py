# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from contextlib import redirect_stderr
import errno
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("probe_runner", ROOT / "scripts/probe_runner.py")
PROBE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PROBE)
NO_APP = Path("/nonexistent/Stand In.app")


class ProbeDirectoryTests(unittest.TestCase):
    def test_retries_late_helper_write(self):
        remove = PROBE.shutil.rmtree

        def late_write(path):
            if not (path / "late").exists():
                (path / "late").touch()
                raise OSError(errno.ENOTEMPTY, "Directory not empty")
            remove(path)

        with patch.object(PROBE.shutil, "rmtree", side_effect=late_write), \
                patch.object(PROBE.time, "sleep") as sleep:
            with PROBE.probe_directory(prefix="test-probe-", app=NO_APP) as root:
                self.assertTrue(root.is_dir())
        sleep.assert_called_once()
        self.assertFalse(root.exists())

    def test_persistent_cleanup_errors_fail_successful_probe(self):
        for code in (errno.ENOTEMPTY, errno.EACCES):
            with self.subTest(code=code), tempfile.TemporaryDirectory() as temporary, \
                    patch.object(PROBE.tempfile, "mkdtemp", return_value=temporary), \
                    patch.object(PROBE.shutil, "rmtree", side_effect=OSError(code, "cleanup")), \
                    patch.object(PROBE.time, "sleep") as sleep, \
                    self.assertRaisesRegex(OSError, "cleanup"):
                with PROBE.probe_directory(prefix="test-probe-", app=NO_APP):
                    pass
            self.assertEqual(sleep.called, code == errno.ENOTEMPTY)

    def test_cleanup_failure_preserves_original_probe_failure(self):
        stderr = io.StringIO()
        with tempfile.TemporaryDirectory() as temporary, \
                patch.object(PROBE.tempfile, "mkdtemp", return_value=temporary), \
                patch.object(PROBE.shutil, "rmtree", side_effect=PermissionError("denied")), \
                redirect_stderr(stderr), self.assertRaisesRegex(AssertionError, "probe failed"):
            with PROBE.probe_directory(prefix="test-probe-", app=NO_APP):
                raise AssertionError("probe failed")
        self.assertIn("denied", stderr.getvalue())


class CrashNameTests(unittest.TestCase):
    CRASHES = {f"{program}-2026-01-02-030405.ips" for program in (
        "ShaarVerification", "Shaar Helper (GPU)", "ArcusisBrowser", "shaar", "chrome_crashpad_handler")}
    FAULTS = {"ExcUserFault_ShaarVerification-2026-01-02-030405.ips"}

    def names(self, **options):
        with tempfile.TemporaryDirectory() as temporary:
            for name in self.CRASHES | self.FAULTS | {"OtherApp-2026-01-02-030405.ips"}:
                (Path(temporary) / name).touch()
            return PROBE.crash_names(Path(temporary), **options)

    def test_every_program_of_the_app_counts(self):
        self.assertEqual(self.names(), self.CRASHES)

    def test_a_fault_of_a_program_that_went_on_is_listed_apart(self):
        self.assertEqual(self.names(prefixes=PROBE.SYSTEM_FAULT_PREFIXES), self.FAULTS)


if __name__ == "__main__":
    unittest.main()
