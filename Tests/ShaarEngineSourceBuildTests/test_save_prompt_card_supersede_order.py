# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep card callback supersession ahead of new controller state setup."""

from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0115-shaar-card-save-prompt-supersede.patch"
HEADER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/save_prompts/shaar_save_prompts.h"
SOURCE = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/save_prompts/shaar_save_prompts.cc"


class SavePromptCardSupersedeTests(unittest.TestCase):
    def test_card_supersedes_old_callback_before_installing_new_state(self):
        patch = PATCH.read_text()
        call = patch.index("SupersedeSavePrompts(web_contents())")
        setup = patch.index("SetupLocalSave(card, options")
        self.assertLess(call, setup)
        self.assertIn("if (shaar::save_prompts::SupersedeSavePrompts)", patch)
        self.assertIn("void SupersedeSavePrompts(content::WebContents* contents);", HEADER.read_text())
        self.assertIn("Supersede(contents);", SOURCE.read_text())


if __name__ == "__main__":
    unittest.main()
