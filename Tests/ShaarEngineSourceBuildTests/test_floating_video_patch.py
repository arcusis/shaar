# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A video of a tab without the local network does not float, whoever starts it."""

import hashlib
import json
import re
import unittest
from pathlib import Path

from test_agent_tab_mark_patch import MARK, PATCHES, added, file_change

ROOT = Path(__file__).resolve().parents[2]
PATCH = PATCHES / "0210-shaar-tabs-without-floating-video.patch"
SERVICE = "content/browser/picture_in_picture/picture_in_picture_service_impl.cc"


class FloatingVideoTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.patch = PATCH.read_text()

    def test_the_patch_is_listed_with_its_digest_after_the_mark(self):
        patches = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())["patches"]
        listed = {Path(entry["file"]).name: entry["sha256"] for entry in patches}
        self.assertEqual(listed[PATCH.name], hashlib.sha256(PATCH.read_bytes()).hexdigest())
        names = list(listed)
        self.assertLess(names.index(MARK.name), names.index(PATCH.name))

    def test_only_the_service_that_starts_a_floating_video_changes(self):
        """The page's own request, Chromium's automatic start and the immersive one all come here."""
        self.assertEqual(re.findall(r"^diff --git a/(\S+)", self.patch, re.M), [SERVICE])
        self.assertEqual(added(self.patch).count("IsLocalNetworkRefused("), 1)

    def test_the_refusal_comes_first_and_is_answered(self):
        """Without a session the page is told that floating is not available."""
        change = file_change(self.patch, SERVICE)
        self.assertRegex(change, r"@@ void PictureInPictureServiceImpl::StartSession\(\n")
        self.assertRegex(change, r"     StartSessionCallback callback\) \{\n\+  if \(IsLocalNetworkRefused\(\n")
        refusal = added(change).split("IsLocalNetworkRefused(", 1)[1]
        answer = "std::move(callback).Run(mojo::NullRemote(), gfx::Size());\n    return;"
        self.assertIn(answer, refusal)


if __name__ == "__main__":
    unittest.main()
