# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
from pathlib import Path
import sys
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "popup_windows_probe", ROOT / "scripts/test-popup-windows.py")
PROBE = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = PROBE
SPEC.loader.exec_module(PROBE)


class PopupWindowsVerdictTests(unittest.TestCase):
    def test_every_failed_check_is_named(self):
        report = {"checks": {"popupSize": False, "linkOpensTab": True, "pipSize": False}}
        self.assertEqual(PROBE.failed_checks(report), ["pipSize", "popupSize"])
        self.assertEqual(PROBE.failed_checks({"checks": {"popupSize": True}}), [])

    def test_missing_report_fails(self):
        self.assertEqual(PROBE.failed_checks({}), ["report"])

    def test_every_action_the_probe_runs_is_on_the_page(self):
        probe = (ROOT / "Sources/ShaarVerification/PopupWindowProbe.swift").read_text()
        for action in ("draft", "sized", "empty", "tiny", "huge", "unsized", "link", "pip", "focus"):
            with self.subTest(action=action):
                self.assertRegex(PROBE.PAGE, rf"\b{action}: (async )?\(\) =>")
                self.assertIn(f'"{action}"', probe)


if __name__ == "__main__":
    unittest.main()
