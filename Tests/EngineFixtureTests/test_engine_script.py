# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / "scripts" / "test-engine.sh"


class TestEngineScriptTests(unittest.TestCase):
    def test_missing_venv_fails_with_bootstrap_command_and_creates_nothing(self):
        with tempfile.TemporaryDirectory(prefix="test-engine-script-") as temporary:
            root = Path(temporary)
            (root / "scripts").mkdir()
            shutil.copy2(SCRIPT, root / "scripts" / "test-engine.sh")
            marker = root / "bundle-ran"
            (root / "scripts" / "bundle-app.sh").write_text(f"#!/bin/bash\ntouch '{marker}'\n")

            result = subprocess.run(
                ["bash", str(root / "scripts" / "test-engine.sh")],
                capture_output=True, text=True,
            )

            self.assertEqual(result.returncode, 1)
            self.assertIn("python3.13 -m venv .venv", result.stderr)
            self.assertIn("scripts/release-requirements.txt", result.stderr)
            self.assertFalse((root / ".venv").exists())
            self.assertFalse(marker.exists())


if __name__ == "__main__":
    unittest.main()
