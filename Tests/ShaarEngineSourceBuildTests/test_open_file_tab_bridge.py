# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Local file tab opens use optional shaar_tab_open_file (ABI 1.26) with zero fallback."""

import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]


class OpenFileTabBridgeTests(unittest.TestCase):
    def test_optional_symbol_is_registered_for_engine_69_and_not_required(self):
        optional = json.loads(
            (ROOT / "ThirdParty/ChromiumEngine/abi-optional-symbols.json").read_text()
        )
        manifest = json.loads(
            (ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text()
        )
        self.assertEqual(
            optional["symbols"].get("shaar_tab_open_file"),
            "engine-157.0.8103.51-shaar.69",
        )
        self.assertNotIn("_shaar_tab_open_file", manifest["requiredExports"])

    def test_bridge_loads_tab_open_file_optionally_and_never_falls_back(self):
        bridge = (ROOT / "Sources/ChromiumBridge/ChromiumShaarBackend.mm").read_text()
        self.assertIn("static const uint32_t kShaarTabOpenFileABIMinor = 26;", bridge)
        self.assertIn("decltype(&shaar_tab_open) tab_open_file = nullptr;", bridge)
        self.assertIn("SHAAR_LOAD(tab_open_file, tab_open_file);", bridge)

        required_symbols = bridge.split("abi_minor &&", 1)[1].split(";", 1)[0]
        self.assertNotIn("tab_open_file", required_symbols)

        open_tab = bridge.split("- (BOOL)openTabID:", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("_symbols.tab_open(", open_tab)
        self.assertNotIn("tab_open_file", open_tab)

        open_file_tab = bridge.split("- (BOOL)openFileTabID:", 1)[1].split("\n}\n", 1)[0]
        self.assertIn("ARCIsAllowedLocalFileURL(url)", open_file_tab)
        self.assertIn("SHAAR_UNSUPPORTED_CAPABILITY", open_file_tab)
        self.assertIn("_symbols.tab_open_file(", open_file_tab)
        self.assertNotIn("_symbols.tab_open(", open_file_tab)

    def test_browser_engine_routes_all_native_tab_opens_through_shared_helper(self):
        engine = (ROOT / "Sources/ArcusisBrowser/BrowserEngine.swift").read_text()
        self.assertIn("private func openNativeTab(", engine)
        self.assertIn("runtime.openFileTabID(", engine)
        self.assertEqual(engine.count("runtime.openTabID("), 1)
        self.assertEqual(engine.count("runtime.openFileTabID("), 1)
        self.assertEqual(engine.count("try openNativeTab("), 2)


if __name__ == "__main__":
    unittest.main()
