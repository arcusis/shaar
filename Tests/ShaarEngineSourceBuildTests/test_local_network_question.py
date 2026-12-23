# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A website that wants to reach this Mac or the local network gets a question or a refusal (#4146).

Chromium asks for both separately. The layer had a name for neither, showed nothing and answered
nothing, so the page waited for ever. The app reads the same two names.
"""

import re
import unittest
from pathlib import Path


LAYER = Path(__file__).resolve().parents[2] / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar"
KINDS = {"localNetwork": ("kLocalNetwork", "LOCAL_NETWORK"),
         "loopbackNetwork": ("kLoopbackNetwork", "LOOPBACK_NETWORK")}


class LocalNetworkQuestionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.prompt = (LAYER / "permissions/shaar_permission_prompt.cc").read_text()
        cls.settings = (LAYER / "site_data/shaar_site_data.cc").read_text()

    def test_both_kinds_have_a_question_and_a_site_setting_under_one_name(self):
        for name, (request, setting) in KINDS.items():
            with self.subTest(name=name):
                self.assertRegex(
                    self.prompt, rf'RequestType::{request}\)\s*return "{name}";')
                self.assertIn(f'{{"{name}", ContentSettingsType::{setting}}},', self.settings)

    def test_a_kind_without_a_question_is_refused_and_not_left_waiting(self):
        create = self.prompt.split("CreateEmbedderPrompt(", 1)[1].split("\n}\n", 1)[0]
        self.assertEqual(re.findall(r"if \((.*)\)", create), ["!contents || !delegate"])
        self.assertIn("std::make_unique<ShaarPermissionPrompt>(contents, delegate,", create)
        bind = self.prompt.split("  bool Bind(", 1)[1]
        self.assertRegex(bind, r"^[^{]*\{\s*if \(kinds\.empty\(\)\)\s*return false;")
        constructor = self.prompt.split("  ShaarPermissionPrompt(content::WebContents*", 1)[1]
        self.assertRegex(constructor.split("~ShaarPermissionPrompt", 1)[0],
                         r"if \(!Bind\(.*\) && delegate\) \{[^}]*DismissDelegate")


if __name__ == "__main__":
    unittest.main()
