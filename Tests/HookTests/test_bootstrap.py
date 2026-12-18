# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "bootstrap.sh"


def fake_python(path: Path, *, supported: bool, log: Path) -> Path:
    """A stand-in interpreter: answers the version probe and records every other call."""
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        "#!/bin/bash\n"
        f"if [[ $1 == -c ]]; then echo {int(supported)}; exit 0; fi\n"
        f"if [[ $1 == -V ]]; then echo 'Python 3.13.0'; exit 0; fi\n"
        f"echo \"$0 $*\" >> '{log}'\n"
        "if [[ $1 == -m && $2 == venv ]]; then\n"
        "  mkdir -p \"$3/bin\" && cp \"$0\" \"$3/bin/python\"\n"
        "fi\n"
    )
    path.chmod(0o755)
    return path


class BootstrapScriptTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="bootstrap-script-")
        self.root = Path(self.temporary.name)
        (self.root / "scripts").mkdir()
        shutil.copy2(SCRIPT, self.root / "scripts" / "bootstrap.sh")
        (self.root / ".python-version").write_text("3.13\n")
        self.log = self.root / "calls.log"

    def tearDown(self):
        self.temporary.cleanup()

    def run_bootstrap(self, interpreter: Path) -> subprocess.CompletedProcess:
        environment = dict(os.environ, BOOTSTRAP_PYTHON=str(interpreter))
        return subprocess.run(["bash", str(self.root / "scripts" / "bootstrap.sh")],
                              capture_output=True, text=True, env=environment)

    def calls(self) -> str:
        return self.log.read_text() if self.log.exists() else ""

    def test_missing_interpreter_names_the_required_version_and_creates_nothing(self):
        result = self.run_bootstrap(self.root / "missing/python3.13")

        self.assertEqual(result.returncode, 1)
        self.assertIn("older than Python 3.13", result.stderr)
        self.assertFalse((self.root / ".venv").exists())

    def test_old_interpreter_is_refused_before_creating_the_venv(self):
        result = self.run_bootstrap(fake_python(self.root / "old/python", supported=False, log=self.log))

        self.assertEqual(result.returncode, 1)
        self.assertIn("uv python install 3.13", result.stderr)
        self.assertFalse((self.root / ".venv").exists())
        self.assertEqual(self.calls(), "")

    def test_existing_old_venv_must_be_removed_first(self):
        fake_python(self.root / ".venv/bin/python", supported=False, log=self.log)

        result = self.run_bootstrap(self.root / "unused/python")

        self.assertEqual(result.returncode, 1)
        self.assertIn("Remove .venv", result.stderr)
        self.assertEqual(self.calls(), "")

    def test_fresh_checkout_gets_venv_pinned_requirements_and_check_tools(self):
        result = self.run_bootstrap(fake_python(self.root / "new/python", supported=True, log=self.log))

        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.calls().splitlines()
        self.assertEqual(len(calls), 3, calls)
        self.assertTrue(calls[0].endswith("-m venv .venv"))
        self.assertIn(".venv/bin/python -m pip install --quiet --require-hashes --only-binary=:all: "
                      "-r scripts/release-requirements.txt", calls[1])
        self.assertTrue(calls[2].endswith(".venv/bin/python scripts/install-ci-tools.py"))
        self.assertIn("install-hooks.py", result.stdout)

    def test_patch_level_python_version_accepts_any_interpreter_of_that_minor(self):
        (self.root / ".python-version").write_text(f"{sys.version_info[0]}.{sys.version_info[1]}.99\n")
        interpreter = self.root / "real/python"
        interpreter.parent.mkdir()
        # The version probe runs on this interpreter; every other call is recorded.
        interpreter.write_text(
            "#!/bin/bash\n"
            f"if [[ $1 == -c ]]; then exec '{sys.executable}' \"$@\"; fi\n"
            f"echo \"$0 $*\" >> '{self.log}'\n"
        )
        interpreter.chmod(0o755)

        result = self.run_bootstrap(interpreter)

        self.assertNotIn("older than Python", result.stderr)
        self.assertTrue(self.calls().splitlines()[0].endswith("-m venv .venv"))


if __name__ == "__main__":
    unittest.main()
