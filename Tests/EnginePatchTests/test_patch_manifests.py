# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Every engine patch file belongs to a build manifest, so none can be left behind unused."""

import json
import unittest
from pathlib import Path


ENGINE = Path(__file__).resolve().parents[2] / "ThirdParty/ChromiumEngine"
MANIFESTS = ("source-build.json", "mas-build.json")


def listed_patch_names() -> set[str]:
    names = set()
    for manifest in MANIFESTS:
        entries = json.loads((ENGINE / manifest).read_text())["patches"]
        names.update(Path(entry["file"]).name for entry in entries)
    return names


class PatchManifestTests(unittest.TestCase):
    def test_every_patch_file_is_listed_in_a_manifest(self):
        present = {path.name for path in (ENGINE / "patches").glob("*.patch")}
        self.assertEqual(sorted(present - listed_patch_names()), [])

    def test_every_manifest_entry_has_a_patch_file(self):
        present = {path.name for path in (ENGINE / "patches").glob("*.patch")}
        self.assertEqual(sorted(listed_patch_names() - present), [])


if __name__ == "__main__":
    unittest.main()
