# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import hashlib
import json
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"


class MacAppStoreSeriesTests(unittest.TestCase):
    def test_series_is_separate_hashed_and_follows_the_pinned_series(self):
        pinned = json.loads((ENGINE / "source-build.json").read_text())["patches"]
        series = json.loads((ENGINE / "mas-build.json").read_text())
        self.assertEqual(series["schemaVersion"], 1)
        self.assertEqual(series["gnArgs"], {"shaar_mas_build": True})
        pinned_files = {entry["file"] for entry in pinned}
        pinned_numbers = {int(Path(name).name[:4]) for name in pinned_files}
        numbers = []
        for entry in series["patches"]:
            self.assertNotIn(entry["file"], pinned_files)
            self.assertIn("-shaar-mas-", entry["file"])
            path = ROOT / entry["file"]
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), entry["sha256"])
            numbers.append(int(path.name[:4]))
        self.assertEqual(numbers, sorted(numbers))
        # The pinned series keeps growing after the MAS block (0182 and later), so
        # the two series only have to use distinct numbers.
        self.assertFalse(pinned_numbers & set(numbers))

    def test_every_change_sits_behind_the_build_flag(self):
        for entry in json.loads((ENGINE / "mas-build.json").read_text())["patches"][1:]:
            text = (ROOT / entry["file"]).read_text()
            self.assertTrue("IS_MAS_BUILD" in text or "shaar_mas_build" in text, entry["file"])


if __name__ == "__main__":
    unittest.main()
