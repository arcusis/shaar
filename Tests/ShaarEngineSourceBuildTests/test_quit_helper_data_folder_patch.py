# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The helper that cleans up after a quit must not set up a data folder (issue #3953)."""

import hashlib
import json
from pathlib import Path
import re
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH_REL = "ThirdParty/ChromiumEngine/patches/0197-shaar-quit-helper-without-data-folder.patch"
PATCH = ROOT / PATCH_REL
TARGET = "chrome/common/chrome_paths_mac.mm"
HUNK = re.compile(r"@@ -(\d+)")


def series(name: str) -> list[dict]:
    return json.loads((ENGINE / name).read_text())["patches"]


def target_section(patch: Path) -> str:
    """The part of a patch that changes the target file, or nothing."""
    sections = patch.read_text().split("diff --git ")
    return next((part for part in sections if part.startswith(f"a/{TARGET} ")), "")


def lines_before(patch: Path) -> dict[int, str]:
    """The lines of the target file that a patch expects, by line number."""
    lines, number = {}, None
    for line in target_section(patch).splitlines():
        if start := HUNK.match(line):
            number = int(start.group(1))
        elif number is not None and line[:1] in (" ", "-", ""):
            lines[number] = line[1:]
            number += 1
    return lines


class QuitHelperDataFolderPatchTests(unittest.TestCase):
    def test_patch_is_registered_once_with_matching_sha256(self):
        digests = [entry["sha256"] for entry in series("source-build.json") if entry["file"] == PATCH_REL]
        self.assertEqual(digests, [hashlib.sha256(PATCH.read_bytes()).hexdigest()])

    def test_only_the_clean_up_helper_goes_without_a_data_folder(self):
        patch = PATCH.read_text()
        self.assertEqual(re.findall(r"^\+\+\+ b/(.+)$", patch, re.M), [TARGET])
        self.assertIn("\n-  return true;\n", patch)
        self.assertIn("\n+  return process_type != switches::kCodeSignCloneCleanupProcess;\n", patch)
        self.assertIn('\n+#include "chrome/common/chrome_switches.h"\n', patch)

    def test_the_app_store_series_still_applies_on_top(self):
        later = [ROOT / entry["file"] for entry in series("mas-build.json")
                 if target_section(ROOT / entry["file"])]
        self.assertTrue(later, "no App Store patch changes the file; this test can go")
        expected = {}
        for patch in (PATCH, *later):
            expected |= lines_before(patch)
        with tempfile.TemporaryDirectory() as temporary:
            source = Path(temporary) / TARGET
            source.parent.mkdir(parents=True)
            source.write_text("".join(f"{expected.get(number, f'// {number}')}\n"
                                      for number in range(1, max(expected) + 1)))
            for patch in (PATCH, *later):
                result = subprocess.run(["git", "apply", f"--include={TARGET}", str(patch)],
                                        cwd=temporary, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, f"{patch.name}: {result.stderr}")
            text = source.read_text()
        self.assertIn("return process_type != switches::kCodeSignCloneCleanupProcess;", text)
        self.assertIn('#include "build/mas_buildflags.h"', text)


if __name__ == "__main__":
    unittest.main()
