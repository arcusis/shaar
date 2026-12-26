# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The save prompt patch passes the layer's ignore decision to Chromium as kIgnored (#3907).

Chromium records no address strike for kIgnored. Password
offers keep Chromium's "Not now" path.
"""

import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = ENGINE / "patches/0066-shaar-save-prompts.patch"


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

    def test_password_hook_keeps_the_not_now_path(self):
        password = added_lines(PATCH.read_text(), "chrome/browser/ui/passwords/manage_passwords_ui_controller.cc")
        self.assertNotIn("choice == 4", password)
        self.assertIn("controller->OnNotNowClicked();", password)
        self.assertIn("controller->OnNopeUpdateClicked();", password)

    def test_patch_is_in_the_series(self):
        series = json.loads((ENGINE / "source-build.json").read_text())["patches"]
        self.assertIn(str(PATCH.relative_to(ROOT)), [entry["file"] for entry in series])


if __name__ == "__main__":
    unittest.main()
