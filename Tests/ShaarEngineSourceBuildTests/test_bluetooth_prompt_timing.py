# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""macOS asks for Bluetooth when a person needs it, not when a page creates the adapter (#3983)."""

import hashlib
import json
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = ENGINE / "patches/0068-shaar-bluetooth-gate.patch"
LAYER_TEST = "chrome/browser/shaar/permissions/shaar_bluetooth_permission_unittest.mm"
TRIGGER = "ShaarMaybeTriggerBluetoothPermissionPrompt();"


class BluetoothPromptTimingTests(unittest.TestCase):
    def setUp(self):
        self.source = PATCH.read_text()
        adapter = self.source.split("+++ b/device/bluetooth/bluetooth_adapter_mac.mm\n", 1)[1]
        added = adapter.split("\ndiff --git ", 1)[0].splitlines()
        self.adapter = "\n".join(line[1:] for line in added if not line.startswith("-"))

    def test_creating_the_adapter_does_not_ask(self):
        body = self.adapter.split("const bool blocked = ShaarBluetoothIOIsBlocked();", 1)
        self.assertNotIn(TRIGGER, body[0].rsplit("BluetoothAdapterMac::CreateAdapter", 1)[1])
        self.assertNotIn(TRIGGER, body[1].split("return adapter;", 1)[0])

    def test_first_use_and_an_explicit_request_ask(self):
        self.assertEqual(self.adapter.count(TRIGGER), 2)
        self.assertRegex(self.adapter, re.compile(
            r"if \(ShaarBluetoothPermissionIsUndetermined\(\)\)\s+" + re.escape(TRIGGER)
            + r"\s+else\s+lazy_initialized_ = true;"))
        self.assertRegex(self.adapter, re.compile(
            r"TriggerSystemPermissionPrompt\(\) \{\n  " + re.escape(TRIGGER) + r"\n\}"))

    def test_the_question_stays_off_the_main_thread(self):
        gate = self.source.split("+++ b/device/bluetooth/shaar_bluetooth_io_gate.mm\n", 1)[1]
        trigger = gate.split("+bool ShaarMaybeTriggerBluetoothPermissionPrompt() {", 1)[1].split("\n+}\n", 1)[0]
        self.assertLess(trigger.index("BluetoothIOTaskRunner()->PostTask("),
                        trigger.index("[IOBluetoothDevice pairedDevices]"))

    def test_the_engine_build_runs_the_layer_test(self):
        files = json.loads((ENGINE / "source-build.json").read_text())["layer"]["files"]
        self.assertEqual(files[LAYER_TEST], hashlib.sha256((ENGINE / "layer" / LAYER_TEST).read_bytes()).hexdigest())
        build = (ENGINE / "layer/chrome/browser/shaar/BUILD.gn").read_text()
        tests = build.split('test("shaar_layer_unittests")', 1)[1].split("\n}\n", 1)[0]
        self.assertIn('"permissions/shaar_bluetooth_permission_unittest.mm"', tests)


if __name__ == "__main__":
    unittest.main()
