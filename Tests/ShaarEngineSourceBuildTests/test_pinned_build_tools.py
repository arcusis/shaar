# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Build tools must come from the pinned Chromium checkout."""

import json
import unittest
from pathlib import Path


MANIFEST = Path(__file__).resolve().parents[2] / "ThirdParty/ChromiumEngine/source-build.json"
SYSTEM_TOOLS = (
    "build-bindgen", "disable-clang-version-check", "fix-build-with-rust",
    "fix-clang-format-path", "use-system-python", "fix-esbuild", "fix-typescript",
)


class PinnedBuildToolsTests(unittest.TestCase):
    def test_patches_for_tools_of_the_system_are_left_out(self):
        excluded = json.loads(MANIFEST.read_text())["ungoogled"]["excludedMacosPatches"]
        for name in SYSTEM_TOOLS:
            self.assertIn(f"ungoogled-chromium/macos/{name}.patch", excluded)


if __name__ == "__main__":
    unittest.main()
