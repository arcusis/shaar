# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Verify background agent automation (#3999)."""

import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
BRIDGE = ROOT / "Sources/ChromiumBridge/ChromiumDevTools.mm"
SHAAR = "chrome/browser/shaar"

COMMANDS = {
    "SHAAR_DEVTOOLS_EMULATION_SET_FOCUS_EMULATION_ENABLED": (
        90, "Emulation.setFocusEmulationEnabled"),
    "SHAAR_DEVTOOLS_DOM_GET_NODE_FOR_LOCATION": (91, "DOM.getNodeForLocation"),
}


def section(text: str, start: str, end: str) -> str:
    return text.split(start, 1)[1].split(end, 1)[0]


class AgentBackgroundPatchTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        layer = ENGINE / "layer" / SHAAR
        cls.header = (layer / "public/shaar_engine.h").read_text()
        cls.devtools = (layer / "devtools/shaar_devtools.cc").read_text()
        cls.client = section(cls.devtools, "class AutomationProtocolClient final", "bool KnownDevToolsCommand")

    def test_both_commands_are_for_automation_only(self):
        for constant, (number, method) in COMMANDS.items():
            with self.subTest(method=method):
                self.assertRegex(self.header, rf"\b{constant} = {number}\b")
                self.assertRegex(
                    self.devtools,
                    rf'\{{{constant},\s*"{re.escape(method)}",\s*false,\s*false,\s*true\}}')
                self.assertIn(f'@"{method}": @{number}', BRIDGE.read_text())

    def test_node_for_location_answers_only_with_what_a_click_would_reach(self):
        checks = section(self.devtools, "bool ValidateParams(", "\nbool ")
        location = section(checks, "case SHAAR_DEVTOOLS_DOM_GET_NODE_FOR_LOCATION:", "\n  }\n")
        self.assertIn('ParamsHaveOnly(params, {"x", "y"})', location)
        self.assertNotIn("ignorePointerEventsNone", location)

    def test_background_automation_leaves_page_visibility_to_its_owner(self):
        for call in ("WasShown", "WasHidden", "WasOccluded", "UpdateWebContentsVisibility",
                     "IncrementCapturerCount", "SetAudioMuted"):
            self.assertNotIn(call, self.client)

    def test_a_silent_app_loses_the_hold_after_thirty_seconds(self):
        self.assertIn("kAutomationIdleLimit = base::Seconds(30);", self.devtools)
        self.assertIn("idle_timer_.Stop();", self.client)
        self.assertIn("idle_timer_.Start(FROM_HERE, kAutomationIdleLimit", self.client)
        self.assertIn('"id":0,"method":"Emulation.setFocusEmulationEnabled","params":{"enabled":false}',
                      self.client)


if __name__ == "__main__":
    unittest.main()
