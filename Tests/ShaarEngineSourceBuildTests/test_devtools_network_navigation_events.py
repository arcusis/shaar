# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep DevTools Network clients attached long enough to emit navigation requests."""

from pathlib import Path
import hashlib
import json
import unittest


ROOT = Path(__file__).resolve().parents[2]
PANEL = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/devtools/shaar_devtools_panel.cc"


class DevToolsNetworkNavigationEventTests(unittest.TestCase):
    def test_committed_navigation_does_not_discard_queued_document_requests(self):
        source = PANEL.read_text()
        navigation = source.split("void DidFinishNavigation(", 1)[1].split("\n  }", 1)[0]
        self.assertIn("Enqueue(CommittedDocumentRequest(", navigation)
        self.assertIn("Enqueue(CommittedDocumentResponse(", navigation)
        self.assertNotIn("queue_.clear()", navigation)
        self.assertEqual(navigation.count("Close();"), 1)
        self.assertIn("if (!StillOwnsTarget()) {\n      Close();", navigation)
        self.assertIn("void WebContentsDestroyed() override { Close(); }", source)
        flush = source.split("  void Flush() {", 1)[1].split("  shaar_engine* engine_;", 1)[0]
        self.assertIn("if (!StillOwnsTarget())", flush)
        self.assertIn("Emit(payload);", flush)

    def test_layer_hashes_match_source_build_manifest(self):
        manifest = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())
        layer = manifest["layer"]
        for name, expected in layer["files"].items():
            path = ROOT / "ThirdParty/ChromiumEngine/layer" / name
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), expected, name)
        digest = hashlib.sha256()
        for name, expected in sorted(layer["files"].items()):
            digest.update(name.encode("utf-8") + b"\0" + expected.encode("ascii") + b"\n")
        self.assertEqual(digest.hexdigest(), layer["sha256"])


if __name__ == "__main__":
    unittest.main()
