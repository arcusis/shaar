# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The test framework package must carry Shaar bundle identities and texts."""

import importlib.util
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tests/ShaarEngineSourceBuildTests"))

from engine_texts_fixture import OTHER_TEXT, pak, write_engine_texts  # noqa: E402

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
                    payload = {
                        "CFBundleIdentifier": "com.ardia.browser",
                        "NSLocalNetworkUsageDescription": (
                            "Chromium uses your local network to access websites and devices on your network."
                        ),
                    }
                    if "Helpers" in path.parts:
                        bundle_name = path.parents[1].name
                        payload["CFBundleExecutable"] = bundle_name.removesuffix(".app")
                    path.write_bytes(plistlib.dumps(payload))
                    if "Helpers" in path.parts:
                        localized = path.parent / "Resources/base.lproj/InfoPlist.strings"
                        localized.parent.mkdir(parents=True)
                        localized.write_bytes(plistlib.dumps(
                            {
                                "CFBundleDisplayName": "Chromium",
                                "NSLocalNetworkUsageDescription": (
                                    "Chromium uses your local network to access websites and devices on your network."
                                ),
                                "Unrelated": "preserved",
                            },
                            fmt=plistlib.FMT_BINARY))
                write_engine_texts(REBRAND.ENGINE_TEXTS, version / "Resources")
                REBRAND.rebrand(framework)
                self.assertIn(b"Your Shaar profile", (version / "Resources/en.lproj/locale.pak").read_bytes())
                for path, identifier in info_paths.items():
                    values = plistlib.loads(path.read_bytes())
                    self.assertEqual(values["CFBundleIdentifier"], identifier)
                    self.assertFalse(identifier.startswith("com.ardia."))
                    self.assertTrue(values["CFBundleDisplayName"].startswith("Shaar"))
                    if "Helpers" in path.parts:
                        bundle_name = path.parents[1].name
                        expected_name = REBRAND.helper_display_name(bundle_name)
                        self.assertEqual(values["CFBundleExecutable"], bundle_name.removesuffix(".app"))
                        self.assertEqual(values["CFBundleDisplayName"], expected_name)
                        self.assertEqual(values["CFBundleName"], expected_name)
                        self.assertEqual(values["CFBundleIconFile"], "Shaar.icns")
                        self.assertEqual(
                            values["NSLocalNetworkUsageDescription"],
                            REBRAND.LOCAL_NETWORK_USAGE_DESCRIPTION,
                        )
                        self.assertNotIn("Chromium", values["NSLocalNetworkUsageDescription"])
                        resources = path.parent / "Resources"
                        self.assertEqual((resources / "Shaar.icns").read_bytes(),
                                         REBRAND.SHAAR_ICON.read_bytes())
                        self.assertFalse((resources / "Assets.car").exists())
                        localized = plistlib.loads(
                            (resources / "base.lproj/InfoPlist.strings").read_bytes())
                        self.assertEqual(localized["CFBundleDisplayName"], expected_name)
                        self.assertEqual(
                            localized["NSLocalNetworkUsageDescription"],
                            REBRAND.LOCAL_NETWORK_USAGE_DESCRIPTIONS["en"],
                        )
                        self.assertEqual(localized["Unrelated"], "preserved")
                        if bundle_name in REBRAND.PLAIN_APERITIF_HELPERS:
                            self.assertEqual(expected_name, "Shaar Helper")
                            self.assertEqual(localized["CFBundleName"], "Shaar Helper")
                            for lang, description in REBRAND.LOCAL_NETWORK_USAGE_DESCRIPTIONS.items():
                                lang_strings = plistlib.loads(
                                    (resources / f"{lang}.lproj/InfoPlist.strings").read_bytes()
                                )
                                self.assertEqual(lang_strings["CFBundleDisplayName"], "Shaar Helper")
                                self.assertEqual(lang_strings["CFBundleName"], "Shaar Helper")
                                self.assertEqual(lang_strings["NSLocalNetworkUsageDescription"], description)
                        else:
                            self.assertFalse((resources / "en.lproj/InfoPlist.strings").exists())
                            self.assertFalse((resources / "he.lproj/InfoPlist.strings").exists())

    def test_plain_aperitif_helper_display_name_preserves_other_helper_names(self):
        for prefix in REBRAND.HELPER_PREFIXES:
            with self.subTest(prefix=prefix), tempfile.TemporaryDirectory() as temporary:
                framework = Path(temporary) / "Chromium Framework.framework"
                version = framework / "Versions/Current"
                (version / "Resources").mkdir(parents=True)
                (version / "Resources/Info.plist").write_bytes(
                    plistlib.dumps({"CFBundleIdentifier": "org.chromium.framework"})
                )
                helper_ids = REBRAND.helper_ids_for_prefix(prefix)
                for name in helper_ids:
                    contents = version / "Helpers" / name / "Contents"
                    contents.mkdir(parents=True)
                    (contents / "Info.plist").write_bytes(plistlib.dumps({
                        "CFBundleIdentifier": "org.chromium.helper",
                        "CFBundleExecutable": name.removesuffix(".app"),
                        "CFBundleDisplayName": name.removesuffix(".app"),
                        "CFBundleName": name.removesuffix(".app"),
                    }))
                aperitif_resources = version / "Helpers" / f"{prefix} (Aperitif).app/Contents/Resources"
                for lang, stale in (
                    ("en", "Chromium uses your local network."),
                    ("he", "Chromium uses your local network in Hebrew."),
                    ("fr", "Chromium uses your local network in French."),
                ):
                    strings_path = aperitif_resources / f"{lang}.lproj/InfoPlist.strings"
                    strings_path.parent.mkdir(parents=True, exist_ok=True)
                    strings_path.write_bytes(plistlib.dumps({
                        "CFBundleDisplayName": f"{prefix} (Aperitif)",
                        "NSLocalNetworkUsageDescription": stale,
                    }))

                write_engine_texts(REBRAND.ENGINE_TEXTS, version / "Resources")
                REBRAND.rebrand(framework)

                expected_display_names = {
                    f"{prefix}.app": "Shaar Helper",
                    f"{prefix} (GPU).app": "Shaar Helper (GPU)",
                    f"{prefix} (Renderer).app": "Shaar Helper (Renderer)",
                    f"{prefix} (Alerts).app": "Shaar Helper (Alerts)",
                    f"{prefix} (Aperitif).app": "Shaar Helper",
                    f"{prefix} (Aperitif GPU).app": "Shaar Helper (Aperitif GPU)",
                    f"{prefix} (Aperitif Renderer).app": "Shaar Helper (Aperitif Renderer)",
                    f"{prefix} (Aperitif Alerts).app": "Shaar Helper (Aperitif Alerts)",
                }
                for name, expected_display_name in expected_display_names.items():
                    info = plistlib.loads((version / "Helpers" / name / "Contents/Info.plist").read_bytes())
                    self.assertEqual(info["CFBundleIdentifier"], helper_ids[name])
                    self.assertEqual(info["CFBundleExecutable"], name.removesuffix(".app"))
                    self.assertEqual(info["CFBundleDisplayName"], expected_display_name)
                    self.assertEqual(info["CFBundleName"], expected_display_name)

                for lang in ("en", "he", "fr"):
                    strings = plistlib.loads(
                        (aperitif_resources / f"{lang}.lproj/InfoPlist.strings").read_bytes()
                    )
                    self.assertEqual(strings["CFBundleDisplayName"], "Shaar Helper")
                    self.assertEqual(strings["CFBundleName"], "Shaar Helper")
                    expected_desc = REBRAND.LOCAL_NETWORK_USAGE_DESCRIPTIONS.get(
                        lang, REBRAND.LOCAL_NETWORK_USAGE_DESCRIPTIONS["en"]
                    )
                    self.assertEqual(strings["NSLocalNetworkUsageDescription"], expected_desc)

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


class RebrandEngineTextsTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.resources = Path(folder.name)
        write_engine_texts(REBRAND.ENGINE_TEXTS, self.resources)

    def texts(self, language: str) -> list[str]:
        raw = (self.resources / f"{language}.lproj/locale.pak").read_bytes()
        return [data.decode() for _, data in REBRAND.pak_entries(raw)[1]]

    def test_the_windows_for_passkeys_name_shaar(self):
        REBRAND.rebrand_engine_texts(self.resources)
        english = [
            "Shaar needs permission to use Bluetooth to connect to your device", "Your Shaar profile"]
        self.assertEqual(self.texts("en"), [OTHER_TEXT, *english, OTHER_TEXT])
        self.assertEqual(self.texts("en_GB"), [OTHER_TEXT, *english, OTHER_TEXT])
        self.assertEqual(self.texts("he")[1:3], [
            "\u200fכדי להתחבר למכשיר, נדרשת ל-Shaar הרשאה להשתמש ב-Bluetooth",
            "\u200fהפרופיל שלך ב-Shaar"])

    def test_the_rest_of_the_file_stays(self):
        path = self.resources / "en.lproj/locale.pak"
        encoding, entries, aliases = REBRAND.pak_entries(path.read_bytes())
        REBRAND.rebrand_engine_texts(self.resources)
        after = REBRAND.pak_entries(path.read_bytes())
        self.assertEqual((after[0], after[2]), (encoding, aliases))
        self.assertEqual([name for name, _ in after[1]], [name for name, _ in entries])
        self.assertEqual(REBRAND.pak_bytes(encoding, entries, aliases), pak(REBRAND.ENGLISH_TEXTS))

    def test_a_second_time_changes_nothing(self):
        REBRAND.rebrand_engine_texts(self.resources)
        renamed = {name: (self.resources / name).read_bytes() for name in REBRAND.ENGINE_TEXTS}
        REBRAND.rebrand_engine_texts(self.resources)
        self.assertEqual({name: (self.resources / name).read_bytes() for name in REBRAND.ENGINE_TEXTS}, renamed)

    def test_a_text_that_is_gone_stops_the_build(self):
        for name, texts in REBRAND.ENGINE_TEXTS.items():
            for missing in texts:
                with self.subTest(file=name, text=missing):
                    write_engine_texts(REBRAND.ENGINE_TEXTS, self.resources)
                    (self.resources / name).write_bytes(pak(set(texts) - {missing}))
                    with self.assertRaisesRegex(ValueError, "no longer has this text"):
                        REBRAND.rebrand_engine_texts(self.resources)

    def test_a_file_that_is_gone_stops_the_build(self):
        (self.resources / "he.lproj/locale.pak").unlink()
        with self.assertRaises(FileNotFoundError):
            REBRAND.rebrand_engine_texts(self.resources)

    def test_an_unknown_version_of_the_file_stops_the_build(self):
        (self.resources / "en.lproj/locale.pak").write_bytes(b"\6" + pak(REBRAND.ENGLISH_TEXTS)[1:])
        with self.assertRaisesRegex(ValueError, "Unknown version"):
            REBRAND.rebrand_engine_texts(self.resources)


if __name__ == "__main__":
    unittest.main()
