# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A global extension missing from a profile is installed from a direct Web Store download (#3794).

Ungoogled-chromium stops ExtensionDownloader from fetching, so ExtensionUpdater::CheckNow never
installs an extension a profile does not have yet. The layer downloads the CRX itself and installs
it with a Web Store CrxInstaller bound to what the user approved, observing the profile so the
install drops its Profile pointer before the profile is destroyed.
"""

from pathlib import Path
import hashlib
import json
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
LAYER = ENGINE / "layer/chrome/browser/shaar"
MANIFEST = ENGINE / "source-build.json"
SOURCES = (
    "chrome/browser/shaar/extensions/shaar_shared_extension_install.cc",
    "chrome/browser/shaar/extensions/shaar_shared_extension_install.h",
    "chrome/browser/shaar/extensions/shaar_shared_extension_install_unittest.cc",
)


def text(relative: str) -> str:
    return (LAYER / relative).read_text()


def function_body(source: str, signature: str) -> str:
    start = source.index(signature)
    depth = 0
    for index in range(source.index("{", start), len(source)):
        if source[index] == "{":
            depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0:
                return source[start:index + 1]
    raise AssertionError(f"unterminated {signature}")


class SharedExtensionWebStoreInstallTests(unittest.TestCase):
    def test_missing_installs_use_the_direct_download_not_check_now(self):
        handler = text("extensions/shaar_extensions.cc")
        missing = handler[handler.index('      if (*source == "sharedHome") {\n'):]
        missing = missing[:missing.index("return Fail(SHAAR_UNSUPPORTED_CAPABILITY")]
        self.assertIn("AddFromSync", missing)
        self.assertIn("InstallMissingSharedExtension(", missing)
        self.assertNotIn("TriggerImmediateSharedExtensionUpdate", missing)
        # An installed but outdated copy still updates through update_client (patch 0182).
        outdated = handler[handler.index('if (*source == "sharedHome" && existing) {'):]
        outdated = outdated[:outdated.index('      if (*source == "sharedHome") {\n')]
        self.assertIn("TriggerImmediateSharedExtensionUpdate", outdated)

    def test_the_install_observes_the_profile(self):
        source = text("extensions/shaar_shared_extension_install.cc")
        self.assertIn("class SharedHomeInstall final : public ProfileObserver", source)
        self.assertIn("base::ScopedObservation<Profile, ProfileObserver>", source)
        destroyed = function_body(source, "void OnProfileWillBeDestroyed(")
        self.assertIn("kProfileGone", destroyed)
        complete = function_body(source, "void Complete(SharedHomeInstallOutcome outcome)")
        # Leaving the list, dropping the observer and cancelling the steps all happen before the
        # callback, and the Profile pointer is cleared.
        for step in ("TakeActiveInstall(this)", "InvalidateWeakPtrs", "profile_observation_.Reset",
                     "steps_.reset", "profile_ = nullptr"):
            self.assertLess(complete.index(step), complete.index(".Run(outcome)"), step)
        self.assertNotIn("base::Unretained(this)", function_body(source, "void Begin()"))

    def test_the_download_sends_no_credentials_and_the_package_needs_the_store_proof(self):
        source = text("extensions/shaar_shared_extension_install.cc")
        self.assertIn("CredentialsMode::kOmit", source)
        self.assertRegex(source, r"cookies_allowed:\s*NO")
        install = function_body(source, "void Install(const base::FilePath& crx_path,")
        for setting in ("CreateInstaller(extension_id)", "set_expected_id(extension_id)",
                        "set_is_gallery_install(true)", "set_delete_source(true)",
                        "InstallCrx(crx_path)"):
            self.assertIn(setting, install)
        self.assertNotIn("set_off_store_install_allow_reason", source)
        self.assertIn("acceptformat=crx3", source)

    def test_the_install_never_grants_more_than_the_user_approved(self):
        source = text("extensions/shaar_shared_extension_install.cc")
        create = function_body(source, "scoped_refptr<extensions::CrxInstaller> CreateInstaller(")
        # With an approved copy: a loose manifest check (no new permissions) and no older version.
        self.assertIn("InstallApproval::CreateWithNoInstallPrompt(", create)
        self.assertIn("/*strict_manifest_check=*/false", create)
        self.assertIn("approval->minimum_version", create)
        # Without one: only the approved version itself.
        self.assertIn("set_expected_version(approval_.version,", create)
        self.assertIn("/*fail_install_if_unexpected=*/true", create)
        approved = function_body(source, "bool IsApprovedCopy(")
        self.assertIn("from_webstore()", approved)
        self.assertIn("DISABLE_PERMISSIONS_INCREASE", approved)
        handler = text("extensions/shaar_extensions.cc")
        install = function_body(handler, "void InstallMissingSharedExtension(")
        self.assertIn("FindApprovedSharedHomeManifest(", install)
        self.assertIn("SharedHomeApproval(", install)
        tests = text("extensions/shaar_shared_extension_install_unittest.cc")
        for name in ("APackageWithoutTheStoreProofIsRejected", "APackageWithAnotherIdIsRejected",
                     "MorePermissionsAreRejected", "AnOlderVersionIsRejected",
                     "WithoutAnApprovedCopyOnlyTheApprovedVersionInstalls",
                     "IgnoresACopyWaitingForNewPermissions"):
            self.assertIn(name, tests)

    def test_results_reach_the_app_as_extension_events(self):
        handler = text("extensions/shaar_extensions.cc")
        report = function_body(handler, "void ReportSharedHomeInstall(")
        self.assertIn("lifecycle::ActiveEngine()", report)
        self.assertIn("SHAAR_EVENT_EXTENSION", report)
        bridge = (ROOT / "Sources/ChromiumBridge/ChromiumExtensions.mm").read_text()
        self.assertIn('@"installCompleted"', bridge)
        self.assertIn('@"installFailed"', bridge)
        self.assertIn('@"sharedHome"', bridge)

    def test_build_and_manifest_pin_the_new_files(self):
        build = text("BUILD.gn")
        engine_sources = build[build.index("# BEGIN extensions"):build.index("# END extensions")]
        self.assertIn('"extensions/shaar_shared_extension_install.cc"', engine_sources)
        layer_tests = build[build.index('test("shaar_layer_unittests")'):]
        self.assertIn('"extensions/shaar_shared_extension_install_unittest.cc"', layer_tests)
        manifest = json.loads(MANIFEST.read_text())
        listed = manifest["moduleBlocks"]["extensions"]["layerFiles"]
        files = manifest["layer"]["files"]
        for relative in SOURCES:
            self.assertIn(relative, listed)
            path = ENGINE / "layer" / relative
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), files[relative])


if __name__ == "__main__":
    unittest.main()
