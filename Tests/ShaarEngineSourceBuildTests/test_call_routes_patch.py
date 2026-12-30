# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Calls in ordinary windows may use UDP without local addresses. Private windows and marked tabs stay strict."""

import hashlib
import json
import re
import unittest
from pathlib import Path

from test_agent_tab_mark_patch import LAYER, PATCHES, RULE, added, body

ROOT = Path(__file__).resolve().parents[2]
PATCH = PATCHES / "0158-shaar-profile-defaults.patch"
DEFAULTS = "chrome/browser/ui/browser_ui_prefs.cc"


class CallRouteTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.patch = PATCH.read_text()

    def test_the_patch_is_listed_with_its_digest(self):
        patches = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())["patches"]
        listed = {Path(entry["file"]).name: entry["sha256"] for entry in patches}
        self.assertEqual(listed[PATCH.name], hashlib.sha256(PATCH.read_bytes()).hexdigest())

    def test_profile_defaults_include_public_interface_udp(self):
        self.assertEqual(re.findall(r"^diff --git a/(\S+)", self.patch, re.M), [
            "components/autofill/core/common/autofill_prefs.cc",
            "chrome/browser/download/download_prefs.cc",
            DEFAULTS,
            "components/password_manager/core/browser/password_manager.cc"])
        self.assertIn("-                               blink::kWebRTCIPHandlingDisableNonProxiedUdp);\n", self.patch)
        self.assertIn("blink::kWebRTCIPHandlingDefaultPublicInterfaceOnly);", added(self.patch))

    def test_private_windows_set_the_strict_rule_themselves(self):
        """The default no longer does it for them."""
        private = (LAYER / "private_sessions/shaar_private_sessions.cc").read_text()
        self.assertRegex(private, r'SetString\(prefs::kWebRTCIPHandlingPolicy,\s+"disable_non_proxied_udp"\)')

    def test_marked_tabs_set_the_strict_rule_themselves(self):
        strict = body(RULE.read_text(), "void ApplyToRendererPreferences")
        self.assertIn("WebRtcIpHandlingPolicy::kDisableNonProxiedUdp", strict)


if __name__ == "__main__":
    unittest.main()
