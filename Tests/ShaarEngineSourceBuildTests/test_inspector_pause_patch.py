# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The Inspector and the console of an agent never stop a page."""

import unittest
from pathlib import Path

SOURCE = Path(__file__).resolve().parents[2] / (
    "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools_panel.cc")


class InspectorPauseTests(unittest.TestCase):
    def test_pauses_are_off_before_the_debugger_is_on(self):
        source = SOURCE.read_text()
        self.assertIn('R"({"id":-12,"method":"Debugger.setSkipAllPauses","params":{"skip":true}})",', source)
        self.assertLess(source.index("Debugger.setSkipAllPauses"), source.index("Debugger.enable"))


if __name__ == "__main__":
    unittest.main()
