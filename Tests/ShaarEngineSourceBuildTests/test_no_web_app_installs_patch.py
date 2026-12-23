# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page cannot ask to be installed as an app, because Shaar has no windows for such apps."""

import hashlib
import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = ENGINE / "patches/0214-shaar-no-web-app-installs.patch"
RULE = "chrome/browser/web_applications/web_app_utils.cc"
ANSWER = "chrome/browser/ui/web_applications/web_app_ui_manager_impl.cc"
IN_SHAAR = r'\+  if \(base::CommandLine::ForCurrentProcess\(\)->HasSwitch\("shaar-embedder"\)\) \{\n'


class NoWebAppInstallTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.patch = PATCH.read_text()

    def change(self, path):
        return self.patch.split(f"diff --git a/{path} ", 1)[1].split("\ndiff --git ", 1)[0]

    def test_the_patch_is_listed_with_its_digest(self):
        listed = {Path(entry["file"]).name: entry["sha256"]
                  for entry in json.loads((ENGINE / "source-build.json").read_text())["patches"]}
        self.assertEqual(listed[PATCH.name], hashlib.sha256(PATCH.read_bytes()).hexdigest())
        self.assertEqual(set(re.findall(r"^diff --git a/(\S+)", self.patch, re.M)), {RULE, ANSWER})

    def test_no_profile_can_install_as_in_a_private_window(self):
        self.assertRegex(self.change(RULE), r" bool AreWebAppsUserInstallable\(Profile\* profile\) \{\n"
                                            r"(?:\+  //.*\n)+" + IN_SHAAR + r"\+    return false;\n\+  \}\n")

    def test_the_page_hears_it_without_a_dialog(self):
        """Without this the engine would stop here, because it knows no reason for an ordinary profile."""
        self.assertRegex(self.change(ANSWER), r"     base::OnceClosure callback\) \{\n(?:\+  //.*\n)+" + IN_SHAAR
                         + r"\+    std::move\(callback\)\.Run\(\);\n\+    return;\n\+  \}\n"
                         r"   NotSupportedReason reason;")


if __name__ == "__main__":
    unittest.main()
