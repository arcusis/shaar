# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A page dialog answered through DevTools closes the host's prompt (issue #3941)."""

import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
DIALOGS = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/javascript_dialogs"
HEADER = (DIALOGS / "shaar_javascript_dialogs.h").read_text()
SOURCE = (DIALOGS / "shaar_javascript_dialogs.cc").read_text()
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = "ThirdParty/ChromiumEngine/patches/0187-shaar-devtools-dialog-answer-manager.patch"


def body(source, signature):
    start = source.index(signature)
    return source[start:source.index("\n}\n", start)]


class DevToolsDialogAnswerTests(unittest.TestCase):
    def test_manager_overrides_the_devtools_answer_hook(self):
        start = HEADER.index("class Manager final")
        manager = HEADER[start:HEADER.index("};", start)]
        self.assertIn(
            "bool HandleJavaScriptDialog(content::WebContents* web_contents, bool accept,", manager)
        self.assertIn("const std::u16string* prompt_override) override;", manager)

    def test_devtools_answer_closes_the_pages_prompts_with_its_answer(self):
        handle = body(SOURCE, "bool Manager::HandleJavaScriptDialog(")
        self.assertIn("ClosePendingDialogs(web_contents, accept,", handle)
        self.assertIn("prompt_override ? *prompt_override", handle)

    def test_closing_tells_the_host_before_finishing(self):
        close = body(SOURCE, "bool ClosePendingDialogs(")
        self.assertIn("pending.contents == contents", close)
        self.assertLess(close.index("EmitDismiss(id, it->second)"),
                        close.index("Finish(id, accepted, input)"))
        self.assertIn("return !ids.empty();", close)
        self.assertIn("ClosePendingDialogs(web_contents, false, {})",
                      body(SOURCE, "void Manager::CancelDialogs("))

    def test_a_tab_behind_can_ask_and_gets_its_answer(self):
        # The host decides who answers. Neither the question nor the yes needs a selected tab.
        self.assertNotIn("FindSelectedRegularTab", SOURCE)
        self.assertIn("FindRegularTab(engine, contents)", body(SOURCE, "FindDialogTab(\n"))
        self.assertIn("FindDialogTab(engine, contents, before_unload)", body(SOURCE, "bool IsActiveOwnedTab("))
        self.assertIn("!IsActiveOwnedTab(engine, contents, before_unload, &identity)", body(SOURCE, "bool Start("))
        self.assertIn("FindDialogTab(engine, contents, pending->second.before_unload).has_value()",
                      body(SOURCE, "shaar_error_code HandleJavaScriptDialogOperation("))

    def test_hidden_dialogs_take_no_place_and_no_timer_from_others(self):
        start = body(SOURCE, "bool Start(")
        self.assertIn("!HasRoomFor(contents, before_unload)", start)
        self.assertNotIn("Pending().size()", start)
        self.assertLess(start.index("EmitEvent("), start.index("if (Pending().contains(id))"))
        self.assertLess(start.index("if (Pending().contains(id))"), start.index("&Expire, id"))

    def test_devtools_answers_reach_shaars_manager(self):
        # DevTools asks the WebContents delegate for its manager, which is Chromium's hidden
        # browser; patch 0085 only routes running dialogs to Shaar's manager.
        patch = (ROOT / PATCH).read_text()
        self.assertIn("+++ b/content/browser/devtools/protocol/page_handler.cc", patch)
        self.assertIn('+    if (base::CommandLine::ForCurrentProcess()->HasSwitch("shaar-embedder") &&',
                      patch)
        self.assertIn("+      manager = shaar::javascript_dialogs::GetManager();", patch)
        series = [entry["file"] for entry in
                  json.loads((ENGINE / "source-build.json").read_text())["patches"]]
        self.assertIn(PATCH, series)


if __name__ == "__main__":
    unittest.main()
