# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A protocol handler a site registered stays inside Shaar (#3898)."""

import hashlib
import json
import re
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
PATCH = ENGINE / "patches/0183-shaar-keep-site-protocol-handlers-in-browser.patch"
LAYER = ENGINE / "layer/chrome/browser/shaar"
DELEGATE = "chrome/browser/custom_handlers/chrome_protocol_handler_registry_delegate"
REGISTRY = "components/custom_handlers/protocol_handler_registry"


def added_body(patch: str, signature: str) -> str:
    """The added lines of the hunk that edits one function."""
    hunk = patch.split(signature, 1)[1].split("\n@@", 1)[0]
    return "\n".join(line[1:] for line in hunk.splitlines() if line.startswith("+"))


class SiteProtocolHandlerPatchTests(unittest.TestCase):
    def test_patch_edits_only_the_registry_and_its_chrome_delegate(self):
        touched = re.findall(r"^diff --git a/(\S+) b/", PATCH.read_text(), re.MULTILINE)
        self.assertEqual(touched, [f"{DELEGATE}.cc", f"{DELEGATE}.h", f"{REGISTRY}.cc", f"{REGISTRY}.h"])

    def test_embedder_never_registers_with_the_os_or_drops_handlers_by_os_state(self):
        patch = PATCH.read_text()
        self.assertIn('HasSwitch("shaar-embedder")', patch)
        register = added_body(patch, "::RegisterWithOSAsDefaultClient(")
        self.assertIn("  if (IsShaarEmbedder()) {\n    return;\n  }", register)
        remove = added_body(patch, "::ShouldRemoveHandlersNotInOS() {")
        self.assertIn("  if (IsShaarEmbedder()) {\n    return false;\n  }", remove)

    def test_only_the_shaar_delegate_restores_a_missing_default(self):
        patch = PATCH.read_text()
        self.assertIn("virtual bool ShouldRestoreMissingDefaults() { return false; }", patch)
        self.assertIn("+bool ChromeProtocolHandlerRegistryDelegate::ShouldRestoreMissingDefaults() {\n"
                      "+  return IsShaarEmbedder();\n+}", patch)
        load = added_body(patch, "void ProtocolHandlerRegistry::InitProtocolSettings() {")
        self.assertIn("delegate_->ShouldRestoreMissingDefaults() && RestoreMissingDefaults()", load)
        restore = added_body(patch, "void ProtocolHandlerRegistry::SetDefault(")
        self.assertIn("if (default_handlers_.contains(protocol)) {\n      continue;", restore)
        self.assertIn("return !IsIgnored(handler);", restore)

    def test_manifest_lists_the_patch_once_with_its_digest(self):
        manifest = json.loads((ENGINE / "source-build.json").read_text())
        matching = [entry for entry in manifest["patches"]
                    if entry["file"] == str(PATCH.relative_to(ROOT))]
        self.assertEqual(len(matching), 1)
        self.assertEqual(matching[0]["sha256"], hashlib.sha256(PATCH.read_bytes()).hexdigest())

    def test_layer_unit_test_runs_in_shaar_layer_unittests(self):
        build = (LAYER / "BUILD.gn").read_text()
        tests = build.split('test("shaar_layer_unittests")', 1)[1].split("\n  deps = [", 1)[0]
        self.assertIn('"permissions/shaar_protocol_handler_registry_unittest.cc"', tests)
        source = (LAYER / "permissions/shaar_protocol_handler_registry_unittest.cc").read_text()
        self.assertIn('AppendSwitch("shaar-embedder")', source)
        self.assertIn("EXPECT_FALSE(delegate.ShouldRemoveHandlersNotInOS());", source)
        self.assertIn('ASSERT_TRUE(registry->IsHandledProtocol("web+shaartest"));', source)
        self.assertIn("HandlerSavedWithoutDefaultIsUsedAgain", source)
        self.assertIn("RestoringKeepsAnExistingDefault", source)


if __name__ == "__main__":
    unittest.main()
