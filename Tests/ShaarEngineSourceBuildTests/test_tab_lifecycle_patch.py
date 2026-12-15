# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Sleeping tabs live in the layer, pinned by the layer digests in the source build manifest."""

from pathlib import Path
import hashlib
import json
import unittest


ROOT = Path(__file__).resolve().parents[2]
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer"
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"


def layer_digest(files):
    digest = hashlib.sha256()
    for name, file_digest in sorted(files.items()):
        digest.update(name.encode("utf-8") + b"\0" + file_digest.encode("ascii") + b"\n")
    return digest.hexdigest()


class TabLifecyclePatchTests(unittest.TestCase):
    def test_layer_declares_the_lifecycle_operations(self):
        self.assertIn("SHAAR_OP_TAB_DISCARD = 208",
                      (LAYER / "chrome/browser/shaar/public/shaar_engine.h").read_text())

    def test_layer_hashes_match_the_files(self):
        manifest = json.loads(MANIFEST.read_text())
        files = manifest["layer"]["files"]
        self.assertIn("chrome/browser/shaar/tab_lifecycle/shaar_tab_lifecycle.cc", files)
        self.assertIn("chrome/browser/shaar/tab_lifecycle/shaar_tab_lifecycle.h", files)
        self.assertIn(
            "chrome/browser/shaar/tab_lifecycle/shaar_tab_lifecycle_unittest.cc", files)
        for name, file_digest in files.items():
            path = LAYER / name
            self.assertTrue(path.is_file(), name)
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), file_digest, name)
        self.assertEqual(layer_digest(files), manifest["layer"]["sha256"])


if __name__ == "__main__":
    unittest.main()
