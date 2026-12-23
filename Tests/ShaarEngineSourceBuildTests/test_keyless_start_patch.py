# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Without the key from the Keychain the check of stored settings stays the one that needs no key."""

import hashlib
import json
import re
import unittest
from pathlib import Path

from test_agent_tab_mark_patch import PATCHES, file_change

ROOT = Path(__file__).resolve().parents[2]
PATCH = PATCHES / "0218-shaar-settings-without-the-key.patch"
FILTER = "services/preferences/tracked/pref_hash_filter.cc"
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar"
UNIT_TEST = "storage_keychain/shaar_stored_settings_key_unittest.cc"


class KeylessStartTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.patch = PATCH.read_text()

    def test_the_patch_is_listed_with_its_digest(self):
        patches = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())["patches"]
        listed = {Path(entry["file"]).name: entry["sha256"] for entry in patches}
        self.assertEqual(listed[PATCH.name], hashlib.sha256(PATCH.read_bytes()).hexdigest())

    def test_only_the_filter_changes_and_nothing_is_taken_out(self):
        self.assertEqual(re.findall(r"^diff --git a/(\S+)", self.patch, re.M), [FILTER])
        self.assertNotRegex(self.patch, r"(?m)^-(?!-- )")

    def test_an_encryptor_without_a_key_is_put_aside_before_it_is_used(self):
        change = file_change(self.patch, FILTER)
        self.assertRegex(change, r"\+  if \(!encryptor->IsEncryptionAvailable\(\)\) \{\n\+    return;\n\+  \}\n"
                                 r"   encryptor_ = encryptor;\n")

    def test_the_unit_test_has_starts_with_and_without_the_key(self):
        names = re.findall(r"TEST_F\(StoredSettingsKeyTest, (\w+)\)", (LAYER / UNIT_TEST).read_text())
        self.assertEqual(names, ["EntriesStayWithoutTheKeyAndAfterIt", "ChangesMadeWithoutTheKeyStay",
                                 "AChangeFromOutsideIsResetWithoutTheKeyToo"])

    def test_the_engine_build_runs_the_unit_test(self):
        target = (LAYER / "BUILD.gn").read_text().split('test("shaar_layer_unittests")', 1)[1]
        self.assertIn(f'"{UNIT_TEST}",', target)

    def test_the_header_says_when_chromium_makes_it_needless(self):
        header = self.patch.split("diff --git", 1)[0]
        for part in ("8792436", "8956529", "Drop this patch with Chromium 160"):
            self.assertIn(part, header)


if __name__ == "__main__":
    unittest.main()
