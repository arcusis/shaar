# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from contextlib import redirect_stderr
import errno
import importlib.util
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "test_shaar_permission_prompt", ROOT / "scripts/test-shaar-permission-prompt.py")
PROBE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PROBE)


class PermissionProbeEvidencePathTests(unittest.TestCase):
    def test_probe_root_cleanup_retries_directory_not_empty_race(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "probe"
            root.mkdir()
            (root / "late-helper-write").write_text("done")
            original = PROBE.shutil.rmtree
            calls = 0

            def rmtree_with_transient_race(path):
                nonlocal calls
                calls += 1
                if calls == 1:
                    raise OSError(errno.ENOTEMPTY, "Directory not empty", str(path))
                original(path)

            with patch.object(PROBE.shutil, "rmtree", side_effect=rmtree_with_transient_race), \
                    patch.object(PROBE.time, "sleep"):
                PROBE.remove_probe_root(root)
            self.assertEqual(calls, 2)
            self.assertFalse(root.exists())

    def test_cli_rejects_symlinked_evidence_directories_before_probe_setup(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            outside = root / "outside"
            outside.mkdir()
            (outside / "preserve.txt").write_text("preserve this")
            linked_directory = root / "linked-evidence"
            linked_directory.symlink_to(outside, target_is_directory=True)
            linked_parent = root / "linked-parent"
            linked_parent.symlink_to(outside, target_is_directory=True)

            cases = ((linked_directory, "evidence directory must not be a symlink"),
                     (linked_parent / "evidence",
                      "evidence directory parent must not be a symlink"))
            for path, message in cases:
                with self.subTest(path=path):
                    stderr = io.StringIO()
                    with patch.object(sys, "argv", ["test-shaar-permission-prompt.py",
                                                     "--app", str(root / "missing.app"),
                                                     "--evidence", str(path)]), \
                            patch.object(PROBE, "ThreadingHTTPServer") as server, \
                            patch.object(PROBE.threading, "Thread") as thread, \
                            patch.object(PROBE, "crash_names", return_value=set()), \
                            patch.object(PROBE.subprocess, "run",
                                         return_value=subprocess.CompletedProcess([], 0,
                                                                                 stdout="",
                                                                                 stderr="")) as run, \
                            redirect_stderr(stderr), self.assertRaises(SystemExit) as raised:
                        PROBE.main()

                    self.assertEqual(raised.exception.code, 2)
                    self.assertIn(message, stderr.getvalue())
                    server.assert_not_called()
                    thread.assert_not_called()
                    run.assert_not_called()

            self.assertFalse((outside / "stderr.txt").exists())
            self.assertEqual((outside / "preserve.txt").read_text(), "preserve this")



class PermissionProbeFixtureTests(unittest.TestCase):
    def test_every_prompt_page_binds_the_button_the_probe_clicks(self):
        for route, script in PROBE.PAGES.items():
            if route == "handled":
                continue
            with self.subTest(route=route):
                self.assertIn("document.getElementById('plain').onclick", script)
        self.assertIn('id="plain"', PROBE.BUTTON)

    def test_persisted_protocol_handlers_are_read_from_each_profile(self):
        with tempfile.TemporaryDirectory() as temporary:
            data = Path(temporary)
            profile = data / "Chromium" / "Profile a"
            profile.mkdir(parents=True)
            (profile / "Preferences").write_text(PROBE.json.dumps({
                "custom_handlers": {"registered_protocol_handlers": [
                    {"protocol": "web+shaarparity", "url": "http://127.0.0.1:1/handled?u=%s",
                     "default": True},
                    {"protocol": "mailto", "url": "http://127.0.0.1:1/handled?u=%s"},
                ]},
            }))
            (data / "Chromium" / "Local State").write_text("{}")
            broken = data / "Chromium" / "Profile b"
            broken.mkdir()
            (broken / "Preferences").write_text("{")

            self.assertEqual(PROBE.registered_protocol_handlers(data), [{
                "profile": "Chromium/Profile a",
                "protocol": "web+shaarparity",
                "url": "http://127.0.0.1:1/handled?u=%s",
                "default": True,
            }, {
                "profile": "Chromium/Profile a",
                "protocol": "mailto",
                "url": "http://127.0.0.1:1/handled?u=%s",
                "default": False,
            }])


if __name__ == "__main__":
    unittest.main()
