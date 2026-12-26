# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Probes wait for the helper that outlives the app before they delete its data folder (#3953).

A shell script stands in for the app. It starts a sleeping process under a helper's name and exits,
as the engine does at quit. No app and no engine runs.
"""

from collections import Counter
from contextlib import redirect_stderr, redirect_stdout, suppress
from datetime import datetime
from functools import partial
import importlib.util
import io
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import probe_runner



def load(name: str):
    spec = importlib.util.spec_from_file_location(name.replace("-", "_"), ROOT / f"scripts/{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


QUIT = load("test-beforeunload-quit")
EDGE = load("test-browsing-edge-probe")
PERMISSION = load("test-shaar-permission-prompt")
LATE_CRASH = "Chromium Helper-2000-01-01-000000.ips"

# The app writes a passing report. Its helper closes the app's output, as the engine's clean-up
# helper does, so nothing waits for it. It then notes whether its home folder is still there.
STAND_IN = """#!/bin/bash
contents="$(cd "$(dirname "$0")/.." && pwd -P)"
while [ $# -gt 0 ]; do
  case "$1" in --probe-output | --browsing-edge-probe)
    echo '{"passed": true, "complete": true, "rows": [{"name": "Stand-in", "passed": true}]}' > "$2"
    touch "$(dirname "$2")/prompt.png" ;;
  esac
  shift
done
(exec -a "$contents/Frameworks/Stand In Helper" /bin/bash -c '
  echo $$ > "$1/started"
  sleep "$STAND_IN_SECONDS"
  [ -d "$HOME" ] && echo present > "$1/home" || echo gone > "$1/home"
  [ -z "$STAND_IN_CRASH" ] || printf "{}\\n{\\"parentPid\\": 1}" > "$STAND_IN_CRASH"' \
  --type=code-sign-clone-cleanup "$contents" --unique-temp-dir-suffix=secret) </dev/null >/dev/null 2>&1 &
until [ -s "$contents/started" ]; do sleep 0.01; done
"""
# A helper that a test has to find still running. A busy Mac can need seconds for one look.
LONG_HELPER_SECONDS = 30
# Scripts that start the app and delete a folder without the shared function, with the number of
# places and the reason.
OWN_REMOVALS = {
    "probe_runner.py": 1,  # The shared function.
    "ci-stage.py": 4,  # Build output, before anything starts.
    "localization-fixture.py": 1,  # The compiler wrapper.
    "probe-sparkle-relaunch.py": 2,  # Ends the processes of its own copy first; the other is a self-test.
    "shipping_isolation.py": 1,  # Waits before it searches the folders.
    "test-browsing-qa.py": 1,  # The media clip.
    "test-local-file-tabs.py": 1,  # The external HTML fixture outside the sandbox.
}


class QuitHelperEvidenceTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.app = self.stand_in("Stand In.app")

    def stand_in(self, name: str) -> Path:
        app = self.root / name
        executable = app / "Contents/MacOS/ShaarVerification"
        executable.parent.mkdir(parents=True)
        executable.write_text(STAND_IN)
        executable.chmod(0o755)
        # Some tests leave its helper behind on purpose, and it still writes into this folder at its end.
        self.addCleanup(probe_runner.wait_for_helpers, app)
        return app

    def quit_app(self, app: Path, *, helper_seconds: float, home: Path | None = None) -> None:
        subprocess.run([app / "Contents/MacOS/ShaarVerification"], check=True, env=dict(
            os.environ, HOME=str(home or self.root), STAND_IN_SECONDS=str(helper_seconds)))
        self.addCleanup(self.stop_helper, app)

    def stop_helper(self, app: Path) -> None:
        """A helper that ends while its folder is deleted would write into it."""
        helper = int((app / "Contents/started").read_text())
        while self.command_of(helper).startswith(f"{app}/"):
            with suppress(ProcessLookupError):
                os.kill(helper, signal.SIGKILL)
            time.sleep(0.05)

    @staticmethod
    def command_of(process_id: int) -> str:
        return subprocess.run(["ps", "-ww", "-o", "command=", "-p", str(process_id)],
                              capture_output=True, text=True, errors="replace").stdout

    def run_probe(self, crash: str = "") -> tuple[int, dict]:
        """One case of the quit probe, whose helper ends a second after the app.

        The probe's own 30-second pause for late crash reports is skipped.
        """
        crashes = self.root / "crashes"
        crashes.mkdir(exist_ok=True)
        receipt = self.root / "receipt.json"
        arguments = ["test-beforeunload-quit.py", "--app", str(self.app), "--receipt", str(receipt),
                     "--routes", "dock", "--placements", "selected", "--locales", "en"]
        environment = {"STAND_IN_SECONDS": "1", "STAND_IN_CRASH": str(crashes / crash) if crash else ""}
        with patch.object(sys, "argv", arguments), patch.dict(os.environ, environment), \
                patch.object(QUIT, "crash_paths", partial(probe_runner.crash_paths, crashes)), \
                patch.object(QUIT, "time", Mock(wraps=time, sleep=Mock())), \
                redirect_stdout(io.StringIO()):
            try:
                code = QUIT.main() or 0
            except SystemExit as stop:
                code = stop.code
        return code, json.loads(receipt.read_text())

    def helper_saw_home(self) -> str:
        note = self.app / "Contents/home"
        deadline = time.monotonic() + 5
        while not (note.is_file() and note.read_text()) and time.monotonic() < deadline:
            time.sleep(0.05)
        return note.read_text().strip()

    def test_the_folder_stays_until_a_late_helper_is_done(self):
        code, receipt = self.run_probe()
        self.assertEqual(self.helper_saw_home(), "present")
        self.assertEqual((code, receipt["crashReports"]), (0, []))
        case = receipt["cases"][0]
        self.assertEqual(case["processesAfterRemoval"], [])
        removal = [datetime.fromisoformat(case["dataFolderRemoval"][key]) for key in ("startedAt", "endedAt")]
        self.assertGreater((removal[1] - removal[0]).total_seconds(), 0.5)

    def test_a_crash_report_of_a_late_helper_still_fails_the_probe(self):
        code, receipt = self.run_probe(crash=LATE_CRASH)
        self.assertTrue(receipt["cases"][0]["passed"])
        self.assertEqual((code, receipt["crashReports"], receipt["passed"]), (1, [LATE_CRASH], False))

    def test_only_reports_from_processes_launched_before_the_runner_are_excluded(self):
        paths = []
        for name, launched in (("known", "10"), ("earlier", "09"), ("same", "10"), ("later", "11")):
            path = self.root / f"Chromium Helper-{name}.ips"
            path.write_text('{}\n' + json.dumps({"procLaunch": f"1970-01-01 00:00:{launched}.000 +0000"}))
            paths.append(path)
        with patch.object(QUIT, "crash_paths", return_value=paths):
            self.assertEqual(QUIT.runner_crashes({paths[0].name}, 10.0),
                             sorted([paths[2].name, paths[3].name]))

    def run_script(self, script, *arguments: str, crash: str = "") -> tuple[int | str, str]:
        """Runs a script against the stand-in app. Returns its exit code or clean-up error, and output."""
        environment = {"STAND_IN_SECONDS": "1", "STAND_IN_CRASH": crash}
        output = io.StringIO()
        with patch.object(sys, "argv", [script.__name__, "--app", str(self.app), *arguments]), \
                patch.dict(os.environ, environment), patch.object(tempfile, "tempdir", str(self.root)), \
                redirect_stdout(output):
            try:
                script.main()
                code = 0
            except SystemExit as stop:
                code = stop.code
            except probe_runner.HelpersStillRunning as error:
                code = str(error)
        return code, output.getvalue()

    def test_a_receipt_never_says_passed_when_the_clean_up_failed(self):
        stuck = Mock(side_effect=probe_runner.HelpersStillRunning("stuck"))
        for script in (EDGE,):
            with self.subTest(script=script.__name__):
                good, bad = self.root / f"{script.__name__}.json", self.root / f"{script.__name__}-bad.json"
                self.assertEqual(self.run_script(script, "--receipt", str(good))[0], 0)
                self.assertIn('"passed": true', good.read_text())
                with patch.object(probe_runner, "wait_for_helpers", stuck):
                    self.assertNotEqual(self.run_script(script, "--receipt", str(bad))[0], 0)
                self.assertTrue(not bad.exists() or json.loads(bad.read_text()).get("passed") is False)

    def test_scripts_that_judge_crash_reports_themselves_see_a_late_helper_crash(self):
        crashes = self.root / "crashes"
        crashes.mkdir()
        crash = crashes / LATE_CRASH
        with patch.object(EDGE, "CRASHES", crashes):
            receipt = self.root / "edge.json"
            self.assertEqual(self.run_script(EDGE, "--receipt", str(receipt), crash=str(crash))[0], 1)
            edge = json.loads(receipt.read_text())
            self.assertEqual((edge["helperCrashReports"], edge["passed"]), ([LATE_CRASH], False))
            crash.write_text('{}\n{"parentPid": 4321}')
            self.assertFalse(EDGE.late_helper_crash(LATE_CRASH), "a crash while the app ran is not late")
        crash.unlink()
        with patch.object(PERMISSION, "crash_names", partial(PERMISSION.crash_names, crashes)):
            code, output = self.run_script(PERMISSION, "--evidence", str(self.root / "evidence"), crash=str(crash))
        self.assertEqual((code, json.loads(output)["newCrashes"]), (1, [LATE_CRASH]))

    def test_a_helper_past_the_limit_fails_with_its_type_and_age_and_keeps_the_folder(self):
        with patch.object(probe_runner, "wait_for_helpers", partial(probe_runner.wait_for_helpers, limit=1.2)), \
                self.assertRaises(probe_runner.HelpersStillRunning) as raised:
            with probe_runner.probe_directory(prefix="test-probe-", app=self.app) as folder:
                self.addCleanup(probe_runner.shutil.rmtree, folder)
                self.quit_app(self.app, helper_seconds=LONG_HELPER_SECONDS, home=folder)
        self.assertRegex(str(raised.exception), r"1\.2 s after the app exited: "
                                                r"code-sign-clone-cleanup \(age 00:[0-2]\d\)$")
        self.assertTrue(folder.is_dir())
        self.assertEqual(len(probe_runner.running_processes(self.app)), 1, "the wait ended the helper")

    def test_a_helper_past_the_limit_does_not_hide_an_earlier_failure(self):
        stderr = io.StringIO()
        with patch.object(probe_runner, "wait_for_helpers", partial(probe_runner.wait_for_helpers, limit=0)), \
                redirect_stderr(stderr), self.assertRaisesRegex(AssertionError, "probe failed"):
            with probe_runner.probe_directory(prefix="test-probe-", app=self.app) as folder:
                self.addCleanup(probe_runner.shutil.rmtree, folder)
                self.quit_app(self.app, helper_seconds=LONG_HELPER_SECONDS)
                raise AssertionError("probe failed")
        self.assertIn("code-sign-clone-cleanup (age ", stderr.getvalue())

    def test_only_helpers_of_this_app_that_lost_their_parent_are_waited_for(self):
        other = self.stand_in("Other Stand In.app")
        self.quit_app(other, helper_seconds=LONG_HELPER_SECONDS)
        in_use = subprocess.Popen(["/bin/bash", "-c", f'exec -a "$0" /bin/sleep {LONG_HELPER_SECONDS}',
                                   f"{self.app}/Contents/Frameworks/Stand In Helper --type=renderer"])
        self.addCleanup(in_use.wait)
        self.addCleanup(in_use.kill)
        while not probe_runner.running_processes(self.app):
            time.sleep(0.01)
        probe_runner.wait_for_helpers(self.app, limit=0)
        self.assertIsNone(in_use.poll())
        self.assertEqual([process["type"] for process in probe_runner.running_processes(self.app)], ["renderer"])
        self.assertEqual(probe_runner.running_processes(self.root / "Other Stand"), [])
        published = json.dumps(probe_runner.running_processes(other))
        self.assertIn('"type": "code-sign-clone-cleanup"', published)
        self.assertNotIn("secret", published)
        self.assertNotIn(str(self.root), published)

    def test_every_script_that_starts_the_app_deletes_its_folder_through_the_shared_function(self):
        removals = Counter()
        for script in (ROOT / "scripts").glob("*.py"):
            source = script.read_text()
            if re.search(r"\.arcusis-probe|SHAAR_ENGINE_TESTING|ShaarVerification", source):
                removals[script.name] += len(re.findall(r"\brmtree\(|\bTemporaryDirectory\(", source))
        self.assertEqual(dict(+removals), OWN_REMOVALS)


if __name__ == "__main__":
    unittest.main()
