# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""An offer that ends without a user choice adds no Chromium decline strike (#3907).

Chromium counts each declined address offer as a strike and blocks new address offers on the
site after three. ABI 1.22 adds an "ignore" decision for offers the user never answered, which
the layer passes to the card and address hooks as decision 4. "Not now" stays a decline, and
password offers keep Chromium's "Not now" path.
"""

from pathlib import Path
import unittest

from Tests.ShaarEngineSourceBuildTests.abi_helper import parse_abi_minor


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
SAVE_PROMPTS = ENGINE / "layer/chrome/browser/shaar/save_prompts"
HEADER = ENGINE / "layer/chrome/browser/shaar/public/shaar_engine.h"
BRIDGE = ROOT / "Sources/ChromiumBridge/ChromiumShaarBackend.mm"


def function_body(source, signature):
    start = source.index(signature)
    open_brace = source.index("{", start)
    depth = 0
    for index in range(open_brace, len(source)):
        if source[index] == "{":
            depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0:
                return source[open_brace:index + 1]
    raise AssertionError(f"unterminated {signature}")


class SavePromptIgnoreDecisionTests(unittest.TestCase):
    def test_abi_minor_22_documents_the_ignore_decision(self):
        header = HEADER.read_text()
        self.assertGreaterEqual(parse_abi_minor(header), 22)
        self.assertIn('ABI 1.22 adds "ignore"', header)

    def test_layer_maps_ignore_to_the_quiet_decision(self):
        declarations = (SAVE_PROMPTS / "shaar_save_prompts.h").read_text()
        self.assertIn("constexpr int kDecisionIgnore = 4;", declarations)
        source = (SAVE_PROMPTS / "shaar_save_prompts.cc").read_text()
        decision = function_body(source, "int DecisionCode(const char* prompt")
        self.assertIn('std::strcmp(decision, "ignore") == 0', decision)
        self.assertIn("return QuietDecision(prompt);", decision)
        quiet = function_body(source, "int QuietDecision(const char* prompt)")
        self.assertIn('std::strcmp(prompt, "password") == 0', quiet)
        self.assertIn("return kDecisionDismiss;", quiet)
        self.assertIn("return kDecisionIgnore;", quiet)
        self.assertIn('return "ignore";', function_body(source, "const char* DecisionName(int code)"))

    def test_engine_declines_of_its_own_are_quiet(self):
        source = (SAVE_PROMPTS / "shaar_save_prompts.cc").read_text()
        for signature in ("void Expire(std::string request_id)",
                          "void Supersede(content::WebContents* contents)",
                          "int TakeDecision(shaar_engine* engine"):
            body = function_body(source, signature)
            self.assertNotIn("kDecisionDismiss", body, signature)
            self.assertIn("QuietDecision(", body, signature)
        offer = function_body(source, "bool OfferSavePrompt(content::WebContents* contents")
        self.assertNotIn("kDecisionDismiss", offer)
        self.assertIn("std::move(decision).Run(QuietDecision(prompt));", offer)

    def test_bridge_sends_ignore_only_to_an_engine_that_accepts_it(self):
        bridge = BRIDGE.read_text()
        self.assertIn("kShaarIgnoredSaveOfferABIMinor = 22", bridge)
        mapping = function_body(
            bridge, "static NSString *ShaarSavePromptDecision(NSString *decision")
        self.assertIn('abiMinor >= kShaarIgnoredSaveOfferABIMinor ? @"ignore" : @"dismiss"', mapping)
        resolve = function_body(
            bridge, "- (void)resolveSavePromptRequestID:(NSString *)requestID")
        self.assertIn("ShaarSavePromptDecision(decision, _symbols.abi_minor())", resolve)
        self.assertNotIn('decision:@"dismiss"]', bridge)


if __name__ == "__main__":
    unittest.main()
