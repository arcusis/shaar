# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Build tools must come from the pinned Chromium checkout."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0150-shaar-pinned-build-tools.patch"


class PinnedBuildToolsPatchTests(unittest.TestCase):
    def test_devtools_uses_pinned_esbuild_for_gn_and_node_actions(self):
        patch = PATCH.read_text()
        self.assertIn('third_party/esbuild/esbuild', patch)
        self.assertIn('diff --git a/third_party/devtools-frontend/src/scripts/build/esbuild.js', patch)
        self.assertIn('+    devtoolsRootPath(),', patch)
        self.assertIn('+    \'third_party\',', patch)
        self.assertIn('+    \'esbuild\',', patch)
        self.assertNotIn('+    \'homebrew\',', patch)


if __name__ == "__main__":
    unittest.main()
