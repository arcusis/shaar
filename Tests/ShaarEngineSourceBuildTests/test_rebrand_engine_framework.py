# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The test framework package must carry Shaar bundle identities."""

import importlib.util
from pathlib import Path
import plistlib
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "rebrand_engine_framework", ROOT / "scripts/rebrand-engine-framework.py")
REBRAND = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(REBRAND)


class RebrandEngineFrameworkTests(unittest.TestCase):
    def test_rebrand_rejects_current_version_symlink_that_escapes_framework(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            framework = root / "Chromium Framework.framework"
            versions = framework / "Versions"
            versions.mkdir(parents=True)
            outside = root / "outside-version"
            resources = outside / "Resources"
            resources.mkdir(parents=True)
            framework_info = resources / "Info.plist"
            framework_info.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.ardia.framework"}))
            helpers = outside / "Helpers"
            for name in REBRAND.HELPER_IDS:
                info = helpers / name / "Contents/Info.plist"
                info.parent.mkdir(parents=True)
                info.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.ardia.helper"}))
            (versions / "Current").symlink_to(outside, target_is_directory=True)

            with self.assertRaisesRegex(ValueError, "Current version escapes Versions"):
                REBRAND.rebrand(framework)

            self.assertEqual(
                plistlib.loads(framework_info.read_bytes())["CFBundleIdentifier"],
                "com.ardia.framework",
            )

    def test_rebrand_rejects_symlinked_helper_bundle_before_modifying_target(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            framework = root / "Chromium Framework.framework"
            version = framework / "Versions/Current"
            (version / "Resources").mkdir(parents=True)
            (version / "Resources/Info.plist").write_bytes(
                plistlib.dumps({"CFBundleIdentifier": "com.ardia.browser"})
            )
            helpers = version / "Helpers"
            helpers.mkdir()
            target = root / "outside-helper"
            info = target / "Contents/Info.plist"
            info.parent.mkdir(parents=True)
            info.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.external.target"}))
            for name in REBRAND.HELPER_IDS:
                path = helpers / name
                if name == "Shaar Helper.app":
                    path.symlink_to(target, target_is_directory=True)
                    continue
                (path / "Contents").mkdir(parents=True)
                (path / "Contents/Info.plist").write_bytes(
                    plistlib.dumps({"CFBundleIdentifier": "com.ardia.browser"})
                )

            with self.assertRaisesRegex(ValueError, "helper bundles must be real directories"):
                REBRAND.rebrand(framework)

            self.assertEqual(
                plistlib.loads(info.read_bytes())["CFBundleIdentifier"], "com.external.target"
            )

    def test_framework_and_helpers_have_shaar_bundle_ids(self):
        for prefix in REBRAND.HELPER_PREFIXES:
            with self.subTest(prefix=prefix), tempfile.TemporaryDirectory() as temporary:
                framework = Path(temporary) / "Chromium Framework.framework"
                version = framework / "Versions/Current"
                helper_ids = REBRAND.helper_ids_for_prefix(prefix)
                info_paths = {version / "Resources/Info.plist": REBRAND.FRAMEWORK_ID}
                info_paths.update({
                    version / "Helpers" / name / "Contents/Info.plist": identifier
                    for name, identifier in helper_ids.items()
                })
                for path in info_paths:
                    path.parent.mkdir(parents=True)
                    path.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.ardia.browser"}))
                    if "Helpers" in path.parts:
                        localized = path.parent / "Resources/base.lproj/InfoPlist.strings"
                        localized.parent.mkdir(parents=True)
                        localized.write_bytes(plistlib.dumps(
                            {"CFBundleDisplayName": "Chromium", "Unrelated": "preserved"},
                            fmt=plistlib.FMT_BINARY))
                REBRAND.rebrand(framework)
                for path, identifier in info_paths.items():
                    values = plistlib.loads(path.read_bytes())
                    self.assertEqual(values["CFBundleIdentifier"], identifier)
                    self.assertFalse(identifier.startswith("com.ardia."))
                    self.assertTrue(values["CFBundleDisplayName"].startswith("Shaar"))
                    if "Helpers" in path.parts:
                        self.assertEqual(values["CFBundleIconFile"], "Shaar.icns")
                        resources = path.parent / "Resources"
                        self.assertEqual((resources / "Shaar.icns").read_bytes(),
                                         REBRAND.SHAAR_ICON.read_bytes())
                        self.assertFalse((resources / "Assets.car").exists())
                        localized = plistlib.loads(
                            (resources / "base.lproj/InfoPlist.strings").read_bytes())
                        self.assertEqual(localized["CFBundleDisplayName"], values["CFBundleDisplayName"])
                        self.assertEqual(localized["Unrelated"], "preserved")

    def test_rebrand_rejects_mixed_shaar_and_chromium_helper_bundles(self):
        with tempfile.TemporaryDirectory() as temporary:
            framework = Path(temporary) / "Chromium Framework.framework"
            version = framework / "Versions/Current"
            (version / "Resources").mkdir(parents=True)
            (version / "Resources/Info.plist").write_bytes(
                plistlib.dumps({"CFBundleIdentifier": "com.ardia.browser"})
            )
            helpers = version / "Helpers"
            for name in REBRAND.HELPER_IDS:
                bundle_name = "Chromium Helper (GPU).app" if name == "Shaar Helper (GPU).app" else name
                info = helpers / bundle_name / "Contents/Info.plist"
                info.parent.mkdir(parents=True)
                info.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.ardia.browser"}))
            with self.assertRaisesRegex(ValueError, "Unexpected Chromium helper set"):
                REBRAND.rebrand(framework)


if __name__ == "__main__":
    unittest.main()
