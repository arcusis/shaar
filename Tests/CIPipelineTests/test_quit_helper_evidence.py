# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The quit probe records helpers that outlive the app and when their folder went away (#3953).

A shell script stands in for the app. It starts a sleeping process under a helper's name and exits,
as the engine does at quit. No app and no engine runs.
"""

from datetime import datetime, timezone
import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import time
import unittest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

from probe_runner import running_processes

spec = importlib.util.spec_from_file_location("beforeunload_quit", ROOT / "scripts/test-beforeunload-quit.py")
QUIT = importlib.util.module_from_spec(spec)
spec.loader.exec_module(QUIT)

# The helper closes the app's output, as the engine's clean-up helper does, so nothing waits for it.
STAND_IN = """#!/bin/bash
contents="$(cd "$(dirname "$0")/.." && pwd -P)"
(exec -a "$contents/Frameworks/Stand In Helper" /bin/bash -c ': > "$1"; sleep 3; true' \
  --type=code-sign-clone-cleanup "$contents/started" --unique-temp-dir-suffix=secret) </dev/null >/dev/null 2>&1 &
until [ -e "$contents/started" ]; do sleep 0.01; done
"""


class QuitHelperEvidenceTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def stand_in(self, name: str) -> Path:
        executable = self.root / name / "Contents/MacOS/ShaarVerification"
        executable.parent.mkdir(parents=True)
        executable.write_text(STAND_IN)
        executable.chmod(0o755)
        return executable

    def test_a_helper_that_outlives_the_app_is_recorded_after_the_folder_is_gone(self):
        executable = self.stand_in("Stand In.app")
        before = datetime.now(timezone.utc)
        started = time.monotonic()
        case = QUIT.run_case(executable, self.root, 1, "dock", "selected", "en", self.root / "shots")
        self.assertLess(time.monotonic() - started, 3, "the probe waited for the helper")
        self.assertEqual(case["processesAfterRemoval"], [
            {"type": "code-sign-clone-cleanup", "hasDataFolderArgument": False, "parentIsLaunchd": True}])
        removal = [datetime.fromisoformat(case["dataFolderRemoval"][key]) for key in ("startedAt", "endedAt")]
        self.assertLessEqual(removal[0], removal[1])
        self.assertLess((removal[1] - before).total_seconds(), 3)
        published = json.dumps(case)
        self.assertNotIn("secret", published)
        self.assertNotIn(str(self.root), published)

    def test_processes_of_another_copy_of_the_app_are_not_listed(self):
        executable = self.stand_in("Other Stand In.app")
        QUIT.subprocess.run([executable], check=True)
        self.assertEqual(len(running_processes(executable.parents[2])), 1)
        self.assertEqual(running_processes(self.root / "Stand In.app"), [])
        self.assertEqual(running_processes(self.root / "Other Stand"), [])


if __name__ == "__main__":
    unittest.main()
