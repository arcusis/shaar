# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep the extension install layer files and their pinned digests consistent."""

from pathlib import Path
import hashlib
import json
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer"
INSTALL_FILES = (
    "chrome/browser/shaar/BUILD.gn",
    "chrome/browser/shaar/extensions/shaar_extension_install.cc",
    "chrome/browser/shaar/extensions/shaar_extension_install.h",
    "chrome/browser/shaar/extensions/shaar_extensions.cc",
    "chrome/browser/shaar/extensions/shaar_extensions_unittest.cc",
)
ABI_PATCH = "ThirdParty/ChromiumEngine/patches/0194-shaar-install-declined-abi.patch"
DECLINE_REASONS = {
    "kNoCallback": "noCallback",
    "kEngineNotReady": "engineNotReady",
    "kInvalidMetadata": "invalidMetadata",
    "kNoSelectedTab": "noSelectedTab",
    "kPageNotAllowed": "pageNotAllowed",
    "kTooManyPending": "tooManyPending",
    "kSerializationFailed": "serializationFailed",
    "kEventNotDelivered": "eventNotDelivered",
    "kTimedOut": "timedOut",
    "kPageChanged": "pageChanged",
    "kDeveloperModeOff": "developerModeOff",
    "kFolderChanged": "folderChanged",
    "kLoadFailed": "loadFailed",
}


def function_body(source, signature):
    start = source.index(signature)
    return source[start:source.index("\n}\n", start)]


class ExtensionInstallPatchTests(unittest.TestCase):
    def test_every_decline_has_a_fixed_reason_and_a_layer_test(self):
        source = (LAYER / INSTALL_FILES[1]).read_text()
        reasons = function_body(source, "std::string_view InstallDeclineReason(")
        pairs = re.findall(r"InstallDecline::(k\w+):\s+return \"(\w+)\";", reasons)
        self.assertEqual(dict(pairs), DECLINE_REASONS)
        layer_test = (LAYER / INSTALL_FILES[4]).read_text()
        for name, text in DECLINE_REASONS.items():
            self.assertIn(f'{{InstallDecline::{name}, "{text}"}}', layer_test)

    def test_abi_patch_only_raises_the_minor_to_30(self):
        patch = (ROOT / ABI_PATCH).read_text()
        changes = [line for line in patch.splitlines()
                   if line.startswith(("+", "-")) and not line.startswith(("+++", "---"))]
        self.assertEqual(changes, ["-#define SHAAR_ENGINE_ABI_MINOR 29u",
                                   "+#define SHAAR_ENGINE_ABI_MINOR 30u"])
        digests = {entry["file"]: entry["sha256"]
                   for entry in json.loads(MANIFEST.read_text())["patches"]}
        self.assertEqual(digests[ABI_PATCH], hashlib.sha256(patch.encode()).hexdigest())

    def test_no_install_prompt_is_declined_silently(self):
        source = (LAYER / INSTALL_FILES[1]).read_text()
        prompt = function_body(source, "void ShaarShowInstallPrompt(")
        self.assertNotRegex(prompt, r"\bDecline\(")
        self.assertIn("CheckInstallPrompt(", prompt)
        self.assertIn("DeclineInstall(*problem", prompt)
        self.assertIn("DeclineInstall(InstallDecline::kSerializationFailed", prompt)
        self.assertIn("DeclinePending(id, InstallDecline::kEventNotDelivered)", prompt)
        self.assertEqual(prompt.count("return;"), 2)
        timeout = function_body(source, "void AddPending(")
        self.assertIn("&DeclinePending, request_id, InstallDecline::kTimedOut", timeout)

    def test_no_accepted_install_ends_silently(self):
        source = (LAYER / INSTALL_FILES[1]).read_text()
        decision = function_body(source, "shaar_error_code ResolveInstallDecision(")
        refused, accepted = decision.split("request.user_gesture = true;")
        self.assertEqual(refused.count("Decline(std::move(pending.done))"), 1)
        self.assertNotRegex(accepted, r"\bDecline\(")
        self.assertEqual(accepted.count('\\"installed\\":false'), 1)
        self.assertIn("DeclineInstall(*problem", accepted)
        self.assertIn("StartUnpackedLoad(profile, unpacked, std::move(request))", accepted)
        load = function_body(source, "void StartUnpackedLoad(")
        self.assertIn("DeclineInstall(InstallDecline::kLoadFailed", load)
        self.assertIn("&OnUnpackedLoaded, std::move(request)", load)
        loaded = function_body(source, "void OnUnpackedLoaded(")
        self.assertIn("DeclineInstall(InstallDecline::kLoadFailed", loaded)

    def test_decline_event_and_log_carry_no_page_or_extension_details(self):
        source = (LAYER / INSTALL_FILES[1]).read_text()
        decline = function_body(source, "void DeclineInstall(")
        self.assertEqual(
            re.findall(r'payload\.Set\("(\w+)"', decline),
            ["schemaVersion", "kind", "reason", "userGesture", "requestId"],
        )
        self.assertEqual(re.findall(r"LOG\(\w+\)[^;]*;", source), [
            'LOG(ERROR) << "Shaar extension install declined: " << text;',
        ])

    def test_user_gesture_comes_from_the_browser_not_from_the_page(self):
        source = (LAYER / INSTALL_FILES[1]).read_text()
        gesture = function_body(source, "bool HasUserGesture(")
        self.assertIn("GetPrimaryMainFrame()->HasTransientUserActivation()", gesture)
        prompt = function_body(source, "void ShaarShowInstallPrompt(")
        self.assertIn("declined.user_gesture = HasUserGesture(contents);", prompt)
        self.assertIn("pending.user_gesture = declined.user_gesture;", prompt)

    def test_layer_uses_chromium_permission_messages_and_manifest_binding(self):
        source = (LAYER / INSTALL_FILES[1]).read_text()
        self.assertIn("InstallPromptData", source)
        self.assertIn("GetInstallPromptPermissionSetForExtension", source)
        self.assertIn("SHA256HashString", source)
        self.assertIn("pending.manifest_sha256", source)
        self.assertIn("permissionsComplete", source)

    def test_install_layer_hashes_match_the_files(self):
        manifest = json.loads(MANIFEST.read_text())
        files = manifest["layer"]["files"]
        listed = manifest["moduleBlocks"]["extensions"]["layerFiles"]
        for relative in INSTALL_FILES:
            digest = hashlib.sha256((LAYER / relative).read_bytes()).hexdigest()
            self.assertEqual(files[relative], digest)
            self.assertIn(relative, listed)


if __name__ == "__main__":
    unittest.main()
