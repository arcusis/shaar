# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Verify patch 0199, which lets an AI agent work in a window that is not in front (#3999)."""

import hashlib
import json
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH_REL = "ThirdParty/ChromiumEngine/patches/0199-shaar-devtools-background-automation.patch"
PATCH = ROOT / PATCH_REL
BRIDGE = ROOT / "Sources/ChromiumBridge/ChromiumDevTools.mm"
SHAAR = "chrome/browser/shaar"

COMMANDS = {
    "SHAAR_DEVTOOLS_EMULATION_SET_FOCUS_EMULATION_ENABLED": (
        90, "Emulation.setFocusEmulationEnabled"),
    "SHAAR_DEVTOOLS_DOM_GET_NODE_FOR_LOCATION": (91, "DOM.getNodeForLocation"),
}


def manifest_patches():
    return json.loads((ENGINE / "source-build.json").read_text())["patches"]


def patched_layer(directory: Path) -> None:
    shutil.copytree(ENGINE / "layer" / SHAAR, directory / SHAAR)
    for entry in manifest_patches():
        patch = ROOT / entry["file"]
        if f"+++ b/{SHAAR}/" in patch.read_text():
            subprocess.run(
                ["git", "apply", "--whitespace=nowarn", f"--include={SHAAR}/*", str(patch)],
                cwd=directory, check=True, capture_output=True, text=True)
        if entry["file"] == PATCH_REL:
            break


def added_lines(patch: str) -> str:
    return "\n".join(line[1:] for line in patch.splitlines()
                     if line.startswith("+") and not line.startswith("+++"))


def section(text: str, start: str, end: str) -> str:
    return text.split(start, 1)[1].split(end, 1)[0]


class AgentBackgroundPatchTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temporary = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temporary.cleanup)
        cls.layer = Path(temporary.name)
        patched_layer(cls.layer)
        cls.patch = PATCH.read_text()
        cls.header = (cls.layer / SHAAR / "public/shaar_engine.h").read_text()
        cls.devtools = (cls.layer / SHAAR / "devtools/shaar_devtools.cc").read_text()

    def test_manifest_lists_the_patch_after_0190_with_its_checksum(self):
        entries = manifest_patches()
        files = [entry["file"] for entry in entries]
        self.assertEqual(files.count(PATCH_REL), 1)
        automation = next(index for index, name in enumerate(files) if "/0190-" in name)
        self.assertLess(automation, files.index(PATCH_REL))
        self.assertEqual(entries[files.index(PATCH_REL)]["sha256"],
                         hashlib.sha256(PATCH.read_bytes()).hexdigest())

    def test_patch_can_be_taken_back(self):
        result = subprocess.run(["git", "apply", "--reverse", "--check", str(PATCH)],
                                cwd=self.layer, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_patch_changes_only_the_devtools_module_and_the_command_enum(self):
        files = set(re.findall(r"^\+\+\+ b/(\S+)", self.patch, re.M))
        self.assertEqual(files, {
            f"{SHAAR}/devtools/shaar_devtools.cc",
            f"{SHAAR}/devtools/shaar_devtools_unittest.cc",
            f"{SHAAR}/public/shaar_engine.h",
        })
        self.assertNotIn("SHAAR_ENGINE_ABI_MINOR", self.patch)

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

    def test_patch_leaves_the_visibility_of_a_page_to_its_owner(self):
        code = added_lines(section(self.patch, "a/chrome/browser/shaar/devtools/shaar_devtools.cc",
                                   "diff --git a/chrome/browser/shaar/devtools/shaar_devtools_unittest.cc"))
        self.assertIn("setFocusEmulationEnabled", code)
        for call in ("WasShown", "WasHidden", "WasOccluded", "UpdateWebContentsVisibility",
                     "IncrementCapturerCount", "SetAudioMuted"):
            self.assertNotIn(call, code)

    def test_a_silent_app_loses_the_hold_after_thirty_seconds(self):
        client = self.devtools.split("class AutomationProtocolClient final", 1)[1]
        client = client.split("bool KnownDevToolsCommand", 1)[0]
        self.assertIn("kAutomationIdleLimit = base::Seconds(30);", self.devtools)
        self.assertIn("idle_timer_.Stop();", client)
        self.assertIn("idle_timer_.Start(FROM_HERE, kAutomationIdleLimit", client)
        self.assertIn('"id":0,"method":"Emulation.setFocusEmulationEnabled","params":{"enabled":false}',
                      client)


if __name__ == "__main__":
    unittest.main()
