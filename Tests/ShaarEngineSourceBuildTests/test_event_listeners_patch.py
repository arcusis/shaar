# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Pin inspector-only event listener inspection and bounded call arguments."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
DEVTOOLS = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools.cc"
HEADER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"


class EventListenersPatchTests(unittest.TestCase):
    def test_listeners_are_inspector_only_and_arguments_are_bounded(self):
        source = DEVTOOLS.read_text()
        header = HEADER.read_text()
        self.assertIn('"DOMDebugger.getEventListeners", true, false}', source)
        self.assertIn("SHAAR_DEVTOOLS_DOM_DEBUGGER_GET_EVENT_LISTENERS = 80", header)
        self.assertIn("CallArgumentsAreValid", source)
        self.assertIn("unknown DevTools capability or command", source)


if __name__ == "__main__":
    unittest.main()
