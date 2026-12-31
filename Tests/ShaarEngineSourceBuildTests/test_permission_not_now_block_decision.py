# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Website permission sheets distinguish "Not now" (dismiss) from "Block" (deny) (#4008).

ABI 1.27 adds an optional "decision" field ("allow", "dismiss", or "block") to
SHAAR_OP_MEDIA_PERMISSION_DECISION so "Not now" calls delegate->Dismiss(options)
without persisting a block, while "Block" calls delegate->Deny(options).
"""

from pathlib import Path
import unittest

from Tests.ShaarEngineSourceBuildTests.abi_helper import parse_abi_minor


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PERMISSIONS = ENGINE / "layer/chrome/browser/shaar/permissions"
MEDIA = ENGINE / "layer/chrome/browser/shaar/media"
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


class PermissionNotNowBlockDecisionTests(unittest.TestCase):
    def test_abi_minor_27_documents_decision_field(self):
        header = HEADER.read_text()
        self.assertGreaterEqual(parse_abi_minor(header), 27)
        self.assertIn('ABI 1.27 adds optional decision ("allow", "dismiss", or "block")', header)

    def test_permission_prompt_dismisses_on_not_now_and_denies_only_on_block(self):
        prompt_h = (PERMISSIONS / "shaar_permission_prompt.h").read_text()
        self.assertIn("enum class PermissionDecision", prompt_h)
        self.assertIn("kDismiss,", prompt_h)
        self.assertIn("kBlock,", prompt_h)
        self.assertIn("kAllow,", prompt_h)
        prompt_cc = (PERMISSIONS / "shaar_permission_prompt.cc").read_text()
        decide_grant = function_body(prompt_cc, "GrantPersistence DecideGrant(")
        self.assertIn("case GrantPersistence::kDismiss:", decide_grant)
        self.assertIn("delegate->Dismiss(options);", decide_grant)
        self.assertIn("case GrantPersistence::kDeny:", decide_grant)
        self.assertIn("delegate->Deny(options);", decide_grant)
        for signature in (
            "void DismissPending(std::string request_id)",
            "void Expire(std::string request_id)",
        ):
            body = function_body(prompt_cc, signature)
            self.assertIn("PermissionDecision::kDismiss", body, signature)
            self.assertNotIn("PermissionDecision::kBlock", body, signature)
        dismiss_delegate = function_body(prompt_cc, "void DismissDelegate(")
        self.assertIn("delegate->Dismiss(", dismiss_delegate)
        self.assertNotIn("delegate->Deny(", dismiss_delegate)

    def test_media_handler_validates_decision_and_defaults_false_to_dismiss(self):
        media_cc = (MEDIA / "shaar_media.cc").read_text()
        self.assertIn('args->Find("decision")', media_cc)
        self.assertIn('*text == "dismiss" && accepted && !*accepted', media_cc)
        self.assertIn('*text == "block" && accepted && !*accepted', media_cc)
        self.assertIn("shaar::permissions::PermissionDecision::kDismiss", media_cc)
        self.assertIn("shaar::permissions::PermissionDecision::kBlock", media_cc)

    def test_bridge_gates_decision_field_on_abi_minor_27(self):
        bridge = BRIDGE.read_text()
        self.assertIn("kShaarPermissionDecisionABIMinor = 27", bridge)
        self.assertIn("ARCWebsitePermissionDecisionPayload(", bridge)
        self.assertIn('payload[@"decision"] = decision;', bridge)


if __name__ == "__main__":
    unittest.main()
