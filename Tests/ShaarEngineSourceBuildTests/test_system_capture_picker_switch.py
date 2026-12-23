# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""An engine that can open the picker of macOS is used only by an app that asks for it (ABI minor 32)."""

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
HEADER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"
BRIDGE = ROOT / "Sources/ChromiumBridge/ChromiumShaarBackend.mm"
FIELD = "use_system_capture_picker"


def start_of_the_engine(bridge: str) -> str:
    """What the app fills in before it creates the engine, without comments."""
    filled = bridge.split("shaar_config config = {};")[1].split("_symbols.create(&config")[0]
    return re.sub(r"//.*", "", filled)


class SystemCapturePickerSwitchTests(unittest.TestCase):
    def test_the_app_asks_the_engine_for_the_picker_of_macos(self):
        self.assertRegex(HEADER.read_text(), rf"uint32_t {FIELD};\n}} shaar_config;")
        self.assertRegex(start_of_the_engine(BRIDGE.read_text()), rf"(?m)^  config\.{FIELD} = 1;$")


if __name__ == "__main__":
    unittest.main()
