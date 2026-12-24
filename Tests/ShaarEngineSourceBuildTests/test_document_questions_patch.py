# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Permission questions belong to a document, and their two minutes count only in front."""

import re
import unittest
from pathlib import Path

from test_agent_tab_mark_patch import PATCHES

PROMPT = Path(__file__).resolve().parents[2] / (
    "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/permissions/shaar_permission_prompt.cc")


class DocumentQuestionTests(unittest.TestCase):
    def test_the_patch_only_raises_the_minor_to_33(self):
        patch = (PATCHES / "0220-shaar-questions-of-a-document-abi.patch").read_text()
        self.assertEqual(re.findall(r"(?m)^[-+](?![-+]).*", patch),
                         ["-#define SHAAR_ENGINE_ABI_MINOR 32u", "+#define SHAAR_ENGINE_ABI_MINOR 33u"])

    def test_no_question_ends_by_a_clock_that_runs_behind_other_tabs(self):
        source = PROMPT.read_text()
        self.assertNotIn("PostDelayedTask", source)
        counted = source.split("void CountTimeInFront() {", 1)[1].split("\n  }\n", 1)[0]
        self.assertIn("->selected", counted)


if __name__ == "__main__":
    unittest.main()
