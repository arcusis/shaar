# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Patch 0184 passes the layer's ignore decision to Chromium as kIgnored (#3907).

Chromium records no address strike for kIgnored. The password hook is untouched, so password
offers keep Chromium's "Not now" path.
"""

import hashlib
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = ENGINE / "patches/0184-shaar-ignored-save-offers.patch"


def added_lines(patch_text, path):
    section = patch_text[patch_text.index(f"diff --git a/{path}"):]
    following = section.find("diff --git ", 1)
    if following != -1:
        section = section[:following]
    return "\n".join(line[1:] for line in section.splitlines() if line.startswith("+"))


class IgnoredSaveOffersPatchTests(unittest.TestCase):
    def test_card_and_address_hooks_map_decision_four_to_kignored(self):
        patch = PATCH.read_text()
        card = added_lines(
            patch, "chrome/browser/ui/autofill/payments/save_card_bubble_controller_impl.cc")
        self.assertIn("choice == 4 ? Decision::kIgnored : Decision::kDeclined", card)
        address = added_lines(patch, "chrome/browser/ui/autofill/chrome_autofill_client.cc")
        self.assertIn("? AddressPromptUserDecision::kIgnored", address)
        self.assertIn(": AddressPromptUserDecision::kDeclined", address)

    def test_password_hook_is_unchanged(self):
        self.assertNotIn("manage_passwords_ui_controller", PATCH.read_text())

    def test_patch_is_last_in_the_series_with_its_digest(self):
        last = json.loads((ENGINE / "source-build.json").read_text())["patches"][-1]
        self.assertEqual(last["file"], str(PATCH.relative_to(ROOT)))
        self.assertEqual(last["sha256"], hashlib.sha256(PATCH.read_bytes()).hexdigest())


if __name__ == "__main__":
    unittest.main()
