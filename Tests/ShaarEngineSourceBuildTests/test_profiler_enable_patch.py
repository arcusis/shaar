# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Pin developer-only Profiler.enable as command 81."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
DEVTOOLS = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools.cc"
HEADER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"
UNITTEST = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools_unittest.cc"


class ProfilerEnablePatchTests(unittest.TestCase):
    def test_profiler_enable_is_developer_only_and_command_81(self):
        source = DEVTOOLS.read_text()
        self.assertIn('"Profiler.enable", false, true}', source)
        self.assertIn("SHAAR_DEVTOOLS_PROFILER_ENABLE = 81", HEADER.read_text())
        self.assertIn("unknown DevTools capability or command", source)
        self.assertIn("ProfilerEnableIsDeveloperOnlyAndCommand81", UNITTEST.read_text())


if __name__ == "__main__":
    unittest.main()
