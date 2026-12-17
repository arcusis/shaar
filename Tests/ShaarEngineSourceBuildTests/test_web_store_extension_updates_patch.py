# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Guard how Web Store extension updates reach Google, and what they never send (#3896)."""

from pathlib import Path
import hashlib
import json
import unittest


ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0182-shaar-web-store-extension-updates.patch"
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"


def added_lines(patch: str, path: str) -> str:
    section = patch.split(f"+++ b/{path}\n", 1)[1].split("diff --git", 1)[0]
    return "\n".join(line[1:] for line in section.splitlines() if line.startswith("+"))


class WebStoreExtensionUpdatesPatchTests(unittest.TestCase):
    def setUp(self):
        self.patch = PATCH.read_text()
        self.config = added_lines(
            self.patch, "chrome/browser/extensions/updater/chrome_update_client_config.cc")
        self.updater = added_lines(
            self.patch, "chrome/browser/extensions/updater/extension_updater.cc")

    def test_only_the_extension_config_lifts_the_ungoogled_update_check_block(self):
        checker = added_lines(self.patch, "components/update_client/update_checker.cc")
        self.assertIn("if (!config_->AllowsUpdateChecks()) {\n    return;\n  }", checker)
        self.assertIn("-  return;\n", self.patch.split("update_checker.cc", 2)[2])
        configurator = added_lines(self.patch, "components/update_client/configurator.h")
        self.assertIn("virtual bool AllowsUpdateChecks() const { return false; }", configurator)
        self.assertIn(
            "bool ChromeUpdateClientConfig::AllowsUpdateChecks() const {\n"
            "  return IsShaarEmbedder();\n}", self.config)

    def test_extension_updates_use_the_real_https_update_service(self):
        self.assertIn('"https://update.googleapis.com/service/update2/json"', self.config)
        self.assertIn("return {GURL(kShaarWebStoreUpdateURL)};", self.config)
        # The component updater keeps its placeholder hosts; only this config changes.
        self.assertNotIn("component_updater_url_constants", self.patch)

    def test_no_pings_and_no_cookies_go_to_google(self):
        self.assertIn(
            "pings to Google.\n  if (IsShaarEmbedder()) {\n    return {};\n  }", self.config)
        self.assertIn("return !IsShaarEmbedder() &&", self.config)

    def test_signature_and_transport_checks_are_untouched(self):
        for weakened in ("verifier_format", "VerifierFormat", "requires_network_encryption",
                         "EnabledCupSigning", "http://"):
            with self.subTest(check=weakened):
                self.assertNotIn(weakened, self.patch)

    def test_only_store_items_are_sent_to_google(self):
        self.assertIn("ShaarLimitsGoogleUpdatesToStoreItems() &&", self.updater)
        self.assertIn("!extension->from_webstore() &&", self.updater)
        self.assertIn("CanUseUpdateService(extension, nullptr)", self.updater)
        self.assertIn("GetDefaultWebstoreUpdateUrl()", self.updater)

    def test_patch_is_pinned_once_with_its_digest(self):
        entries = json.loads(MANIFEST.read_text())["patches"]
        matching = [entry for entry in entries if entry["file"] == str(PATCH.relative_to(ROOT))]
        self.assertEqual(len(matching), 1)
        self.assertEqual(matching[0]["sha256"], hashlib.sha256(PATCH.read_bytes()).hexdigest())


if __name__ == "__main__":
    unittest.main()
