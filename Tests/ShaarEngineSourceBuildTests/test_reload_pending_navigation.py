# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep the hidden-QA reload regression in the engine layer."""

from pathlib import Path
import hashlib
import json
import unittest


ROOT = Path(__file__).resolve().parents[2]
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer"
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"


class PendingNavigationReloadTests(unittest.TestCase):
    def test_reload_restarts_pending_url_without_replacing_current_entry(self):
        source = (LAYER / "chrome/browser/shaar/navigation/shaar_navigation.cc").read_text()
        unit = (LAYER / "chrome/browser/shaar/navigation/shaar_navigation_unittest.cc").read_text()
        self.assertIn("controller->GetPendingEntry()", source)
        self.assertIn("params.reload_type = bypass_cache", source)
        self.assertNotIn("params.should_replace_current_entry = true", source)
        self.assertIn("EXPECT_FALSE(normal.should_replace_current_entry);", unit)
        self.assertIn("EXPECT_FALSE(bypass.should_replace_current_entry);", unit)
        self.assertIn("ReloadDuringNavigationKeepsPendingDestination", unit)
        self.assertIn("https://example.test/slow", unit)

    def test_layer_hashes_match_manifest(self):
        manifest = json.loads(MANIFEST.read_text())
        for name, expected in manifest["layer"]["files"].items():
            path = LAYER / name
            self.assertTrue(path.is_file(), name)
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), expected, name)
        digest = hashlib.sha256()
        for name, expected in sorted(manifest["layer"]["files"].items()):
            digest.update(name.encode("utf-8") + b"\0" + expected.encode("ascii") + b"\n")
        self.assertEqual(digest.hexdigest(), manifest["layer"]["sha256"])

    def test_layer_carries_the_regression(self):
        self.assertIn("GetPendingEntry", (LAYER / "chrome/browser/shaar/navigation/shaar_navigation.cc").read_text())
        self.assertIn("ReloadDuringNavigationKeepsPendingDestination", (LAYER / "chrome/browser/shaar/navigation/shaar_navigation_unittest.cc").read_text())


if __name__ == "__main__":
    unittest.main()
