# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Every engine patch file belongs to a build manifest, so none can be left behind unused."""

from collections import Counter
import json
import unittest
from pathlib import Path


ENGINE = Path(__file__).resolve().parents[2] / "ThirdParty/ChromiumEngine"
MANIFESTS = ("source-build.json", "mas-build.json")


def manifest_patch_names(manifest: str) -> list[str]:
    entries = json.loads((ENGINE / manifest).read_text())["patches"]
    return [Path(entry["file"]).name for entry in entries]


def listed_patch_names() -> set[str]:
    return {name for manifest in MANIFESTS for name in manifest_patch_names(manifest)}


class PatchManifestTests(unittest.TestCase):
    def test_every_patch_file_is_listed_in_a_manifest(self):
        present = {path.name for path in (ENGINE / "patches").glob("*.patch")}
        self.assertEqual(sorted(present - listed_patch_names()), [])

    def test_every_manifest_entry_has_a_patch_file(self):
        present = {path.name for path in (ENGINE / "patches").glob("*.patch")}
        self.assertEqual(sorted(listed_patch_names() - present), [])

    def test_every_patch_is_listed_once_across_all_manifests(self):
        listed = [name for manifest in MANIFESTS for name in manifest_patch_names(manifest)]
        self.assertEqual(sorted(name for name, count in Counter(listed).items() if count > 1), [])


if __name__ == "__main__":
    unittest.main()
