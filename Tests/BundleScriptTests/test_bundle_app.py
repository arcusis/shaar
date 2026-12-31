# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import hashlib
import importlib.util
import json
import os
import plistlib
import re
import runpy
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "Tests/ShaarEngineSourceBuildTests"))

from engine_texts_fixture import write_engine_texts  # noqa: E402

SCRIPT = REPO / "scripts" / "bundle-app.sh"
REBRAND = REPO / "scripts" / "rebrand-engine-framework.py"
RELEASE_CONFIG = REPO / "scripts" / "release-config.sh"
FEED_SPEC = importlib.util.spec_from_file_location("release_feed", REPO / "scripts" / "release_feed.py")
release_feed = importlib.util.module_from_spec(FEED_SPEC)
sys.modules[FEED_SPEC.name] = release_feed
FEED_SPEC.loader.exec_module(release_feed)
ICON = REPO / "Resources" / "Branding" / "Shaar.icns"
PSL = REPO / "Sources" / "BrowserCore" / "Resources" / "public_suffix_list.dat"
ALERT_HELPERS = (
    "Chromium Helper (Alerts).app",
    "Chromium Helper (Aperitif Alerts).app",
)


class BundleAppTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="bundle-app-tests-")
        self.root = Path(self.temp.name)
        self.tools = self.root / "tools"
        self.tools.mkdir()
        self.log = self.root / "commands.log"

        (self.root / "scripts").mkdir()
        shutil.copy2(SCRIPT, self.root / "scripts" / "bundle-app.sh")
        for name in (
            "release-config.sh", "release_feed.py", "engine-signing.sh", "builder-paths.sh",
            "acknowledgements.py", "check-shipping-harness.py", "stage-engine-framework.sh", "swap-test-engine.sh",
        ):
            shutil.copy2(REPO / "scripts" / name, self.root / "scripts" / name)
        shutil.copy2(REPO / "scripts" / "stage-browser-resources.py", self.root / "scripts")
        shutil.copy2(REPO / "scripts" / "fetch-framework-devtools.py", self.root / "scripts")
        shutil.copy2(REBRAND, self.root / "scripts")
        shutil.copytree(REPO / "ThirdParty" / "PublicSuffix", self.root / "ThirdParty" / "PublicSuffix")
        shutil.copytree(REPO / "ThirdParty" / "FrameworkDevTools", self.root / "ThirdParty" / "FrameworkDevTools")
        shutil.copytree(REPO / "ThirdParty" / "ChromiumEngine" / "notices",
                        self.root / "ThirdParty" / "ChromiumEngine" / "notices")
        for folder in ("axe-core", "TrackerRules"):
            shutil.copytree(REPO / "ThirdParty" / folder, self.root / "ThirdParty" / folder)
        icon = self.root / "Resources" / "Branding" / "Shaar.icns"
        icon.parent.mkdir(parents=True)
        shutil.copy2(ICON, icon)
        shutil.copytree(REPO / "Resources" / "ExtensionManager", self.root / "Resources" / "ExtensionManager")
        shutil.copytree(REPO / "Resources" / "FrameworkDevTools", self.root / "Resources" / "FrameworkDevTools")
        shutil.copytree(REPO / "Resources" / "Fonts", self.root / "Resources" / "Fonts")
        shutil.copytree(REPO / "Resources" / "Localizations", self.root / "Resources" / "Localizations")
        shutil.copytree(REPO / "Resources" / "Privacy", self.root / "Resources" / "Privacy")
        catalog_dir = self.root / "Sources" / "BrowserCore" / "Resources"
        catalog_dir.mkdir(parents=True)
        for catalog in (REPO / "Sources" / "BrowserCore" / "Resources").glob("*.xcstrings"):
            shutil.copy2(catalog, catalog_dir / catalog.name)
        engine_script = self.root / "scripts" / "fetch-engine.sh"
        engine_script.write_text(
            "#!/bin/bash\n"
            "set -euo pipefail\n"
            "printf 'fetch-engine\\n' >> \"$BUNDLE_TEST_LOG\"\n"
            "printf '%s\\n' \"$BUNDLE_TEST_FRAMEWORK\"\n"
        )
        shaar_engine_script = self.root / "scripts" / "fetch-shaar-test-engine.sh"
        shaar_engine_script.write_text(
            "#!/bin/bash\n"
            "set -euo pipefail\n"
            "printf 'fetch-shaar-test-engine\\n' >> \"$BUNDLE_TEST_LOG\"\n"
            "printf '%s\\n' \"$BUNDLE_TEST_FRAMEWORK\"\n"
        )
        app_intents_script = self.root / "scripts" / "stage-app-intents.sh"
        app_intents_script.write_text(
            "#!/bin/bash\n"
            "set -euo pipefail\n"
            "printf 'stage-app-intents %s\\n' \"$*\" >> \"$BUNDLE_TEST_LOG\"\n"
            "mkdir -p \"$3/Metadata.appintents\"\n"
            "printf '{}' > \"$3/Metadata.appintents/extract.actionsdata\"\n"
        )
        for name in ("pin.json", "appstore-pin.json"):
            path = self.root / "ThirdParty" / "ChromiumEngine" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(name)
        for name in ("LICENSE", "NOTICE", "THIRD_PARTY_NOTICES.md"):
            shutil.copy2(REPO / name, self.root / name)

        self.binary_dir = self.root / "swift-bin"
        self.binary_dir.mkdir()
        (self.binary_dir / "ArcusisBrowser").write_text("stub binary")
        (self.binary_dir / "shaar").write_text("stub cli")
        (self.binary_dir / "ShaarVerification").write_text(
            "stub ShaarVerification EngineProbe --engine-probe ShaarBrowsingEdgeProbe --browsing-edge-probe"
        )
        resource_bundle = self.binary_dir / "ArcusisBrowser_BrowserCore.bundle" / "Contents"
        (resource_bundle / "Resources").mkdir(parents=True)
        shutil.copyfile(PSL, resource_bundle / "Resources" / "public_suffix_list.dat")
        (resource_bundle / "Info.plist").write_text("fixture plist")
        audit = self.binary_dir / "ArcusisBrowser_ArcusisBrowser.bundle" / "Contents"
        (audit / "Resources" / "InspectorAudit").mkdir(parents=True)
        (audit / "Info.plist").write_text("audit plist")
        (audit / "Resources" / "InspectorAudit" / "axe.min.js").write_text("axe")
        (audit / "Resources" / "InspectorAudit" / "runner.js").write_text("runner")
        sparkle = self.binary_dir / "Sparkle.framework" / "Versions" / "B"
        (sparkle / "XPCServices" / "Installer.xpc").mkdir(parents=True)
        (sparkle / "Sparkle").write_text("stub sparkle")
        self.framework = self.root / "engine" / "Chromium Framework.framework"
        libraries = self.framework / "Versions" / "Current" / "Libraries"
        helpers = self.framework / "Versions" / "Current" / "Helpers"
        libraries.mkdir(parents=True)
        helpers.mkdir(parents=True)
        (libraries / "libengine.dylib").write_text("stub library")
        resources = self.framework / "Versions" / "Current" / "Resources"
        resources.mkdir()
        (resources / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "legacy.framework"}))
        page = (b'<!-- Generated by licenses.py; do not edit. --><div class="product">'
                b'<span class="title">Example</span><span class="homepage"><a href="https://example.org/">'
                b'homepage</a></span><div class="license"><pre>Example license</pre></div></div>')
        (resources / "resources.pak").write_bytes(
            struct.pack("<IIHHHIHI", 5, 1, 1, 0, 42, 24, 0, 24 + len(page)) + page)
        (self.root / "ThirdParty/ChromiumEngine/notices/credits.sha256").write_text(hashlib.sha256(page).hexdigest())
        write_engine_texts(runpy.run_path(str(REBRAND))["ENGINE_TEXTS"], resources)
        for name in (
            "Chromium Helper.app", "Chromium Helper (GPU).app",
            "Chromium Helper (Renderer).app", "Chromium Helper (Alerts).app",
            "Chromium Helper (Aperitif).app", "Chromium Helper (Aperitif GPU).app",
            "Chromium Helper (Aperitif Renderer).app", "Chromium Helper (Aperitif Alerts).app",
        ):
            helper = helpers / name
            (helper / "Contents/MacOS").mkdir(parents=True)
            info = {"CFBundleIdentifier": "legacy.helper"}
            if name in ALERT_HELPERS:
                info.update(CFBundleName=name.removesuffix(".app"),
                            CFBundleDisplayName=name.removesuffix(".app"),
                            CFBundleIconFile="app.icns", CFBundleIconName="AppIcon")
                alert_resources = helper / "Contents/Resources"
                alert_resources.mkdir()
                (alert_resources / "app.icns").write_bytes(b"Chromium placeholder icon")
                (alert_resources / "Assets.car").write_bytes(b"Chromium placeholder assets")
                localized = alert_resources / "base.lproj/InfoPlist.strings"
                localized.parent.mkdir()
                localized.write_bytes(plistlib.dumps(
                    {
                        "CFBundleDisplayName": name.removesuffix(".app"),
                        "CFBundleName": name.removesuffix(".app"),
                        "Unrelated": "preserved",
                    },
                    fmt=plistlib.FMT_BINARY,
                ))
            (helper / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
            (helper / "Contents/MacOS/Helper").write_text("stub helper")

        self._tool(
            "swift",
            "printf 'swift %s\\n' \"$*\" >> \"$BUNDLE_TEST_LOG\"\n"
            "printf 'distribution %s\\n' \"${SHAAR_DISTRIBUTION:-}\" >> \"$BUNDLE_TEST_LOG\"\n"
            "if [[ \"$*\" == *--show-bin-path* ]]; then printf '%s\\n' \"$BUNDLE_TEST_BIN\"; fi\n"
            "arguments=\"$*\"; scratch=${arguments#*--scratch-path }; scratch=${scratch%% *}\n"
            "mkdir -p \"$scratch/artifacts/sparkle/Sparkle\"\n"
            "printf 'sparkle license' > \"$scratch/artifacts/sparkle/Sparkle/LICENSE\"\n",
        )
        self._tool(
            "codesign",
            "if [[ $# -eq 5 && $1 == --force && $2 == --timestamp=none && $3 == --sign && $4 == - ]] || "
            "[[ $# -eq 7 && $1 == --force && $2 == --timestamp=none && $3 == --sign && $4 == - && "
            "$5 == --identifier && ( $6 == com.arcusis.browser.cli || "
            "$6 == com.arcusis.browser.engine-preview.cli || "
            "$6 == com.arcusis.browser.verification.cli ) ]] || "
            "[[ $# -eq 4 && $1 == --verify && $2 == --deep && $3 == --strict ]]; then\n"
            "  printf 'codesign %s\\n' \"$*\" >> \"$BUNDLE_TEST_LOG\"\n"
            "else printf 'unexpected codesign arguments\\n' >&2; exit 97; fi\n",
        )
        self._tool("security", "printf 'unexpected security invocation\\n' >&2; exit 97\n")
        self._tool("install_name_tool", "printf 'install_name_tool %s\\n' \"$*\" >> \"$BUNDLE_TEST_LOG\"\n")
        self._tool("otool", "printf '         path %s/PackageFrameworks (offset 12)\\n' \"$BUNDLE_TEST_BIN\"\n")
        self._tool("strip", "printf 'strip %s\\n' \"$*\" >> \"$BUNDLE_TEST_LOG\"\n")
        self._tool(
            "ditto",
            "printf 'ditto %s\\n' \"$*\" >> \"$BUNDLE_TEST_LOG\"\n"
            "/bin/cp -R \"$1\" \"$2\"\n",
        )
        self.env = os.environ.copy()
        self.env.update(
            PATH=f"{self.tools}:{self.env['PATH']}",
            PYTHON=sys.executable,
            BUNDLE_TEST_LOG=str(self.log),
            BUNDLE_TEST_BIN=str(self.binary_dir),
            BUNDLE_TEST_FRAMEWORK=str(self.framework),
            SHAAR_FRAMEWORK_DEVTOOLS_CACHE=str(REPO / "build" / "cache" / "framework-devtools"),
        )
        self.env.pop("SHAAR_MOCK_KEYCHAIN", None)
        self.env.pop("SHAAR_DISTRIBUTION", None)
        self.env.pop("SHAAR_BUNDLE_SWIFT_JOBS", None)
        self.env.pop("SHAAR_BUNDLE_VERIFICATION_SCRATCH_PATH", None)
        self.env.pop("SHAAR_TEST_SHAAR_ENGINE", None)

    def tearDown(self):
        self.temp.cleanup()

    def _tool(self, name, body):
        path = self.tools / name
        path.write_text("#!/bin/bash\nset -euo pipefail\n" + body)
        path.chmod(0o755)

    def _run(self, *args, env=None, script="bundle-app.sh"):
        environment = self.env if env is None else env
        for name in ("codesign", "security"):
            self.assertEqual(Path(shutil.which(name, path=environment["PATH"])), self.tools / name)
        return subprocess.run(
            ["bash", str(self.root / "scripts" / script), *args],
            cwd=self.root,
            env=environment,
            capture_output=True,
            text=True,
        )

    def _bundle_the_tool(self):
        config = self.root / "scripts" / "release-config.sh"
        config.write_text(re.sub(r"SHAAR_BUNDLE_TOOL=\w+", "SHAAR_BUNDLE_TOOL=true", config.read_text()))

    def _log(self):
        return self.log.read_text() if self.log.exists() else ""

    def _assert_staged_resources(self, contents):
        resources = contents / "Resources"
        bundle = resources / "ArcusisBrowser_BrowserCore.bundle" / "Contents"
        self.assertEqual((bundle / "Resources" / "public_suffix_list.dat").read_bytes(), PSL.read_bytes())
        self.assertEqual(
            (resources / "Privacy" / "tracker-domains.json").read_bytes(),
            (REPO / "Resources" / "Privacy" / "tracker-domains.json").read_bytes(),
        )
        for name in ("ArcusisSans.ttf", "OFL.txt"):
            self.assertEqual(
                (resources / "Fonts" / name).read_bytes(),
                (REPO / "Resources" / "Fonts" / name).read_bytes(),
            )
        for retired in ("Audio", "Gate"):
            self.assertFalse((resources / retired).exists(), retired)
        self.assertEqual((bundle / "Info.plist").read_text(), "fixture plist")
        audit = resources / "ArcusisBrowser_ArcusisBrowser.bundle" / "Contents/Resources/InspectorAudit"
        self.assertEqual((audit / "axe.min.js").read_text(), "axe")
        self.assertEqual((audit / "runner.js").read_text(), "runner")
        for language in ("en", "he"):
            localized = bundle / "Resources" / f"{language}.lproj"
            for table in ("Core", "Bridge", "Shell", "Settings", "Panels"):
                # The native compiler omits English identity values that equal their keys.
                self.assertTrue(any((localized / f"{table}.{suffix}").is_file()
                                    for suffix in ("strings", "stringsdict")), table)
            self.assertTrue((localized / "Core.stringsdict").is_file())
            self.assertTrue((resources / f"{language}.lproj" / "InfoPlist.strings").is_file())
        hebrew_info = plistlib.loads(
            (resources / "he.lproj" / "InfoPlist.strings").read_bytes())
        self.assertEqual(
            hebrew_info["NSCameraUsageDescription"],
            "אתרים שתאשרו יוכלו להשתמש במצלמה לשיחות וידאו.")
        self.assertEqual(
            hebrew_info["NSMicrophoneUsageDescription"],
            "אתרים שתאשרו יוכלו להשתמש במיקרופון לשיחות.")
        self.assertEqual(
            hebrew_info["NSLocationUsageDescription"],
            "אתרים שתאשרו יוכלו להשתמש במיקום, למשל באתרי מפות ומשלוחים.")
        self.assertEqual(
            hebrew_info["NSLocationWhenInUseUsageDescription"],
            "אתרים שתאשרו יוכלו להשתמש במיקום, למשל באתרי מפות ומשלוחים.")
        self.assertEqual(
            hebrew_info["NSBluetoothAlwaysUsageDescription"],
            "אתרים שתאשרו יוכלו להתחבר להתקני Bluetooth, כמו מפתחות אבטחה וטלפונים המשמשים לאימות באמצעות מפתח גישה.")
        self.assertEqual(
            hebrew_info["NSLocalNetworkUsageDescription"],
            "לאפשר ל-Shaar להתחבר להתקנים ולשירותים ברשת המקומית, כמו מדפסות ושרתי אינטרנט מקומיים.")
        for name in ("LICENSE", "pin.json"):
            self.assertEqual(
                (resources / "PublicSuffix" / name).read_bytes(),
                (REPO / "ThirdParty" / "PublicSuffix" / name).read_bytes(),
            )

    def _assert_icon_bundle(self, app_path):
        contents = self.root / app_path / "Contents"
        self._assert_staged_resources(contents)
        with (contents / "Info.plist").open("rb") as plist_file:
            plist = plistlib.load(plist_file)
        self.assertEqual(plist["CFBundleIconFile"], "Shaar.icns")
        self.assertIn("passkey", plist["NSBluetoothAlwaysUsageDescription"])
        self.assertIn("Shaar", plist["NSLocalNetworkUsageDescription"])
        self.assertNotIn("Chromium", plist["NSLocalNetworkUsageDescription"])
        self.assertEqual((contents / "Resources" / "Shaar.icns").read_bytes(), ICON.read_bytes())
        manager = contents / "Resources" / "ExtensionManager" / "manifest.json"
        self.assertEqual(manager.read_bytes(), (REPO / "Resources" / "ExtensionManager" / "manifest.json").read_bytes())
        framework_tools = contents / "Resources" / "FrameworkDevTools"
        pages = {
            "react": "main.html", "vue": "pages/devtools-background.html",
            "angular": "devtools.html",
        }
        for name, page in pages.items():
            manifest = json.loads((framework_tools / name / "manifest.json").read_text())
            self.assertEqual(manifest["devtools_page"], page)
            self.assertNotIn("<all_urls>", manifest["host_permissions"])
            self.assertIn("shaar-devtools.js", (framework_tools / name / page).read_text())
            self.assertTrue((framework_tools / name / page).with_name("shaar-devtools.js").is_file())
            self.assertTrue((framework_tools / "licenses" / f"{name}-LICENSE").is_file())

    def _info_plist(self, app_path):
        with (self.root / app_path / "Contents" / "Info.plist").open("rb") as plist_file:
            return plistlib.load(plist_file)

    def test_framework_devtools_crx_archives_are_not_tracked(self):
        tracked = subprocess.check_output(["git", "ls-files"], cwd=REPO, text=True)
        crx_paths = [line for line in tracked.splitlines() if line.endswith(".crx")]
        self.assertEqual(crx_paths, [])

    def test_bundle_advertises_web_browsing_handoff(self):
        result = self._run()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self._info_plist("build/Shaar Shell.app")["NSUserActivityTypes"],
            ["NSUserActivityTypeBrowsingWeb"],
        )

    def test_browser_services_are_input_only_and_localized(self):
        for args, env, app_path in (
            ((), self.env, "build/Shaar Shell.app"),
            (("--with-engine",), self._app_store_environment(), "build/Shaar App Store.app"),
        ):
            with self.subTest(app_path=app_path):
                result = self._run(*args, env=env)
                self.assertEqual(result.returncode, 0, result.stderr)
                plist = self._info_plist(app_path)
                services = plist["NSServices"]
                self.assertEqual(len(services), 2)
                expected = {
                    "openURLInShaar": ("Open URL in Shaar", ["public.url", "public.utf8-plain-text"]),
                    "searchWithShaar": ("Search with Shaar", ["public.utf8-plain-text"]),
                }
                self.assertEqual({s["NSMessage"] for s in services}, set(expected))
                for service in services:
                    title, types = expected[service["NSMessage"]]
                    self.assertEqual(service["NSMenuItem"], {"default": title})
                    self.assertEqual(service["NSPortName"], plist["CFBundleName"])
                    self.assertEqual(service["NSSendTypes"], types)
                    self.assertEqual(service["NSRequiredContext"], {})
                    self.assertNotIn("NSReturnTypes", service)
                    self.assertNotIn("NSSendFileTypes", service)
                resources = self.root / app_path / "Contents/Resources"
                for language in ("en", "he"):
                    menu = resources / f"{language}.lproj/ServicesMenu.strings"
                    self.assertEqual(plistlib.loads(menu.read_bytes()), {
                        "Open URL in Shaar": "Open URL in Shaar" if language == "en" else "פתיחת כתובת ב-Shaar",
                        "Search with Shaar": "Search with Shaar" if language == "en" else "חיפוש באמצעות Shaar",
                    })

    def test_bundle_registers_web_documents_as_an_alternate_handler(self):
        result = self._run()

        self.assertEqual(result.returncode, 0, result.stderr)
        plist = self._info_plist("build/Shaar Shell.app")
        self.assertEqual(
            plist["CFBundleURLTypes"][0]["CFBundleURLSchemes"], ["http", "https"]
        )
        web_document = plist["CFBundleDocumentTypes"][0]
        self.assertEqual(web_document["LSHandlerRank"], "Alternate")
        self.assertEqual(
            web_document["LSItemContentTypes"],
            ["public.html", "public.xhtml", "com.apple.web-internet-location"],
        )

    def test_bundle_registers_pdf_documents_as_an_alternate_handler(self):
        result = self._run()

        self.assertEqual(result.returncode, 0, result.stderr)
        plist = self._info_plist("build/Shaar Shell.app")
        pdf_documents = [
            entry
            for entry in plist["CFBundleDocumentTypes"]
            if "com.adobe.pdf" in entry.get("LSItemContentTypes", [])
        ]
        self.assertEqual(len(pdf_documents), 1)
        pdf_document = pdf_documents[0]
        self.assertEqual(pdf_document["CFBundleTypeName"], "PDF Document")
        self.assertEqual(pdf_document["CFBundleTypeRole"], "Viewer")
        self.assertEqual(pdf_document["LSHandlerRank"], "Alternate")
        self.assertEqual(pdf_document["LSItemContentTypes"], ["com.adobe.pdf"])

    def test_every_bundle_embeds_sparkle_without_update_feed(self):
        for args, app_path in (((), "build/Shaar Shell.app"), (("--with-engine",), "build/Shaar.app")):
            with self.subTest(args=args):
                result = self._run(*args)

                self.assertEqual(result.returncode, 0, result.stderr)
                sparkle = self.root / app_path / "Contents/Frameworks/Sparkle.framework/Versions/B"
                self.assertEqual((sparkle / "Sparkle").read_text(), "stub sparkle")
                self.assertTrue((sparkle / "XPCServices/Installer.xpc").is_dir())
                license_path = self.root / app_path / "Contents/Resources/Sparkle/LICENSE"
                self.assertEqual(license_path.read_text(), "sparkle license")
                self._assert_acknowledgements(self.root / app_path, bool(args), False)
                self.assertNotIn("Sparkle.framework", "".join(
                    line for line in self._log().splitlines(keepends=True) if line.startswith("codesign --force")
                ))
                plist = self._info_plist(app_path)
                self.assertFalse({key for key in plist if key.startswith("SU")})
                config = release_feed.load_config(RELEASE_CONFIG)
                self.assertEqual(plist["CFBundleIdentifier"], config.bundle_identifier)
                self.assertEqual(plist["CFBundleShortVersionString"], config.bundle_version)
                self.assertEqual(plist["CFBundleVersion"], str(config.build_version))
                self.assertEqual(plist["LSMinimumSystemVersion"], config.minimum_system_version)
                self.assertIn(f"install_name_tool -delete_rpath {self.binary_dir}/PackageFrameworks", self._log())

    def _assert_acknowledgements(self, app, engine, store):
        index = json.loads((app / "Contents/Resources/Acknowledgements.json").read_text())
        self.assertEqual(index["distribution"], "appstore" if store else "developerid")
        entries = {item["name"]: item["text"] for item in index["components"]}
        self.assertEqual("Sparkle" in entries, not store)
        self.assertEqual("Electron" in entries, store and engine)
        self.assertEqual("ungoogled-chromium for macOS" in entries, engine)
        self.assertEqual([item["name"] for item in index["chromium"]], ["Example"] if engine else [])
        self.assertIn("The EasyList authors", entries["EasyPrivacy"])
        self.assertIn("Attribution-ShareAlike 3.0", entries["EasyPrivacy"])
        self.assertIn("Apache License", entries["Material Symbols Outlined"])
        self.assertIn("MIT License", entries["axe-core"])

    def _app_store_environment(self):
        return dict(self.env, SHAAR_DISTRIBUTION="appstore")

    def test_app_store_bundle_has_no_sparkle_and_no_update_keys(self):
        self._bundle_the_tool()
        for args, app_path in (
            ((), "build/Shaar Shell App Store.app"),
            (("--with-engine",), "build/Shaar App Store.app"),
        ):
            with self.subTest(args=args):
                result = self._run(*args, env=self._app_store_environment())

                self.assertEqual(result.returncode, 0, result.stderr)
                app = self.root / app_path
                self.assertFalse((app / "Contents/Frameworks/Sparkle.framework").exists())
                self.assertFalse((app / "Contents/Resources/Sparkle").exists())
                self._assert_acknowledgements(app, bool(args), True)
                self.assertEqual(
                    [path for path in app.rglob("*") if "sparkle" in path.name.lower()
                     or path.suffix == ".xpc"], [])
                plist = self._info_plist(app_path)
                self.assertFalse({key for key in plist if key.startswith("SU")})
                self.assertEqual(
                    plist["CFBundleIdentifier"],
                    release_feed.load_config(RELEASE_CONFIG).bundle_identifier)
                self.assertNotIn("sparkle", "".join(
                    line for line in self._log().splitlines(keepends=True)
                    if line.startswith("ditto")).lower())
                self.assertFalse((app / "Contents/MacOS/shaar").exists())
                self.assertNotIn("--product shaar", self._log())
                self.log.unlink(missing_ok=True)

    def test_developer_id_bundles_stage_strip_and_sign_shaar_cli_before_app(self):
        self._bundle_the_tool()
        cases = (
            ((), "build/Shaar Shell.app", "com.arcusis.browser.cli"),
            (("--with-engine",), "build/Shaar.app", "com.arcusis.browser.cli"),
            (
                ("--with-engine", "--preview-shaar-engine"),
                "build/Shaar Engine Preview.app",
                "com.arcusis.browser.engine-preview.cli",
            ),
        )
        for args, app_path, cli_id in cases:
            with self.subTest(args=args):
                self.log.unlink(missing_ok=True)
                result = self._run(*args)

                self.assertEqual(result.returncode, 0, result.stderr)
                cli = self.root / app_path / "Contents/MacOS/shaar"
                self.assertTrue(cli.is_file())
                self.assertEqual(cli.read_text(), "stub cli")
                log = self._log()
                self.assertIn("--product shaar\n", log)
                strip_cli = (
                    f"install_name_tool -delete_rpath {self.binary_dir}/PackageFrameworks "
                    f"{app_path}/Contents/MacOS/shaar\n"
                )
                sign_cli = (
                    "codesign --force --timestamp=none --sign - "
                    f"--identifier {cli_id} {app_path}/Contents/MacOS/shaar\n"
                )
                sign_app = f"codesign --force --timestamp=none --sign - {app_path}\n"
                verify_app = f"codesign --verify --deep --strict {app_path}\n"
                self.assertIn(strip_cli, log)
                self.assertIn(sign_cli, log)
                self.assertIn(sign_app, log)
                for program in ("shaar", "ArcusisBrowser"):
                    self.assertLess(log.index(f"strip -S {app_path}/Contents/MacOS/{program}\n"), log.index(sign_cli))
                self.assertLess(log.index(strip_cli), log.index(sign_cli))
                self.assertLess(log.index(sign_cli), log.index(sign_app))
                self.assertLess(log.index(sign_app), log.index(verify_app))

    def test_the_tool_stays_out_and_the_environment_cannot_add_it(self):
        config = self.root / "scripts" / "release-config.sh"
        config.write_text(re.sub(r"SHAAR_BUNDLE_TOOL=\w+", "SHAAR_BUNDLE_TOOL=false", config.read_text()))
        result = self._run("--with-engine", env=dict(self.env, SHAAR_BUNDLE_TOOL="true"))

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse((self.root / "build/Shaar.app/Contents/MacOS/shaar").exists())
        self.assertNotIn("shaar\n", self._log())

    def test_strip_package_rpath_skips_install_name_tool_when_rpath_is_absent(self):
        self._bundle_the_tool()
        self._tool("otool", "printf '         path @executable_path/../Frameworks (offset 12)\\n'\n")
        result = self._run("--with-engine")

        self.assertEqual(result.returncode, 0, result.stderr)
        log = self._log()
        self.assertNotIn("install_name_tool", log)
        sign_cli = (
            "codesign --force --timestamp=none --sign - "
            "--identifier com.arcusis.browser.cli build/Shaar.app/Contents/MacOS/shaar\n"
        )
        sign_app = "codesign --force --timestamp=none --sign - build/Shaar.app\n"
        self.assertIn(sign_cli, log)
        self.assertLess(log.index(sign_cli), log.index(sign_app))

    def test_app_store_cli_guard_rejects_dangling_symlink_and_case_variant(self):
        source = SCRIPT.read_text()
        start = source.index('if $app_store && { [[ -e "$app/Contents/MacOS/shaar"')
        end = source.index("if $bundle_cli; then\n  # Sign sibling")
        guard = source[start:end]

        app = self.root / "Guarded.app"
        macos = app / "Contents/MacOS"
        macos.mkdir(parents=True)
        (macos / "ArcusisBrowser").write_text("stub binary")

        clean = subprocess.run(
            ["bash", "-c", "set -euo pipefail\napp_store=true\napp=$1\n" + guard, "cli-guard", str(app)],
            capture_output=True, text=True,
        )
        self.assertEqual(clean.returncode, 0, clean.stderr)

        for name, make in (
            ("shaar", lambda path: path.symlink_to(self.root / "missing-target")),
            ("Shaar", lambda path: path.write_text("stub cli")),
        ):
            with self.subTest(name=name):
                planted = macos / name
                make(planted)
                try:
                    rejected = subprocess.run(
                        ["bash", "-c", "set -euo pipefail\napp_store=true\napp=$1\n" + guard, "cli-guard", str(app)],
                        capture_output=True, text=True,
                    )
                    self.assertNotEqual(rejected.returncode, 0)
                    self.assertIn("must not contain the shaar CLI", rejected.stderr)
                finally:
                    planted.unlink()

    def test_shipping_guard_checks_both_shell_executables(self):
        self._bundle_the_tool()
        for program in ("ArcusisBrowser", "shaar"):
            with self.subTest(program=program):
                binary = self.binary_dir / program
                original = binary.read_bytes()
                binary.write_text("stub binary --engine-probe")
                result = self._run()
                binary.write_bytes(original)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("Verification code found", result.stderr)
                self.assertNotIn("codesign", self._log())

    def test_shipping_bundle_rejects_cli_with_verification_code(self):
        self._bundle_the_tool()
        (self.binary_dir / "shaar").write_text("stub cli --engine-probe")
        result = self._run("--with-engine")

        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("Verification code found", result.stderr)
        self.assertNotIn("codesign", self._log())

    def test_app_store_build_is_isolated_and_keeps_the_lockfile(self):
        result = self._run("--with-engine", env=self._app_store_environment())

        self.assertEqual(result.returncode, 0, result.stderr)
        log = self._log()
        self.assertIn("distribution appstore\n", log)
        self.assertIn("--scratch-path build/swiftpm/appstore", log)
        self.assertIn("--disable-automatic-resolution", log)
        self.assertNotIn("build/swiftpm/default", log)
        self.assertFalse((self.root / "build/Shaar.app").exists())

    def test_developer_id_build_keeps_sparkle_and_default_swift_flags(self):
        for distribution in (None, "developerid"):
            with self.subTest(distribution=distribution):
                environment = dict(self.env)
                if distribution:
                    environment["SHAAR_DISTRIBUTION"] = distribution
                result = self._run("--with-engine", env=environment)

                self.assertEqual(result.returncode, 0, result.stderr)
                log = self._log()
                self.assertIn("distribution developerid\n", log)
                self.assertNotIn("--disable-automatic-resolution", log)
                self.assertIn("--scratch-path build/swiftpm/default", log)
                framework = self.root / "build/Shaar.app/Contents/Frameworks/Sparkle.framework"
                self.assertTrue(framework.is_dir())
                self.log.unlink()

    def test_app_store_distribution_rejects_the_update_feed(self):
        result = self._run("--with-engine", "--with-updates", env=self._app_store_environment())

        self.assertEqual(result.returncode, 2)
        self.assertIn("incompatible with SHAAR_DISTRIBUTION=appstore", result.stderr)
        self.assertEqual(self._log(), "")

    def test_missing_python_names_the_bootstrap_command_before_building(self):
        result = self._run(env=dict(self.env, PYTHON=str(self.root / "missing/bin/python")))

        self.assertEqual(result.returncode, 1)
        self.assertIn("run: bash scripts/bootstrap.sh", result.stderr)
        self.assertEqual(self._log(), "")

    def test_default_python_is_the_repository_venv(self):
        environment = {name: value for name, value in self.env.items() if name != "PYTHON"}
        result = self._run(env=environment)

        self.assertEqual(result.returncode, 1)
        self.assertIn("error: .venv/bin/python not found", result.stderr)

    def test_unknown_distribution_is_rejected_before_building(self):
        result = self._run(env=dict(self.env, SHAAR_DISTRIBUTION="enterprise"))

        self.assertEqual(result.returncode, 2)
        self.assertIn("SHAAR_DISTRIBUTION must be developerid, appstore, or unset", result.stderr)
        self.assertEqual(self._log(), "")

    def test_app_store_bundle_fails_when_the_executable_links_sparkle(self):
        self._tool(
            "otool",
            "printf '\\t@rpath/Sparkle.framework/Versions/B/Sparkle (compatibility version 1.6.0)\\n'\n",
        )
        result = self._run(env=self._app_store_environment())

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("still links Sparkle", result.stderr)

    def test_with_updates_writes_sparkle_feed_keys_from_release_config(self):
        result = self._run("--with-engine", "--with-updates")

        self.assertEqual(result.returncode, 0, result.stderr)
        plist = self._info_plist("build/Shaar.app")
        config = release_feed.load_config(RELEASE_CONFIG)
        self.assertEqual(plist["SUFeedURL"], config.feed_url)
        self.assertEqual(plist["SUPublicEDKey"], config.public_ed_key)
        self.assertIs(plist["SUEnableAutomaticChecks"], True)
        self.assertIs(plist["SUEnableInstallerLauncherService"], True)
        self.assertNotIn("ShaarUseMockKeychain", plist)

    def test_engine_bundle_uses_shaar_pin_without_backend_switch(self):
        result = self._run("--with-engine")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("ShaarEngineBackend", self._info_plist("build/Shaar.app"))
        self.assertIn("fetch-engine", self._log())
        bundled_pin = self.root / "build/Shaar.app/Contents/Resources/ChromiumEngine/pin.json"
        self.assertEqual(bundled_pin.read_text(), "pin.json")
        framework_info = self.root / "build/Shaar.app/Contents/Frameworks/Chromium Framework.framework/Versions/Current/Resources/Info.plist"
        self.assertEqual(plistlib.loads(framework_info.read_bytes())["CFBundleIdentifier"], "com.arcusis.shaar.framework")

    def test_engine_preview_isolated_from_regular_browser(self):
        result = self._run("--with-engine", "--preview-shaar-engine")

        self.assertEqual(result.returncode, 0, result.stderr)
        plist = self._info_plist("build/Shaar Engine Preview.app")
        regular = release_feed.load_config(RELEASE_CONFIG)
        self.assertEqual(plist["CFBundleIdentifier"], "com.arcusis.browser.engine-preview")
        self.assertNotEqual(plist["CFBundleIdentifier"], regular.bundle_identifier)
        self.assertEqual(plist["CFBundleName"], "Shaar Engine Preview")
        self.assertEqual(plist["CFBundleDisplayName"], "Shaar Engine Preview")
        self.assertEqual(plist["ShaarDataFolderName"], "Shaar Engine Preview")
        self.assertNotEqual(plist["ShaarDataFolderName"], "Arcusis Browser")
        self.assertEqual(plist["ShaarCacheFolderName"], "Shaar Engine Preview")
        self.assertIs(plist["ShaarUseMockKeychain"], True)
        self.assertNotIn("ShaarEngineBackend", plist)
        bundled_pin = self.root / "build/Shaar Engine Preview.app/Contents/Resources/ChromiumEngine/pin.json"
        self.assertEqual(bundled_pin.read_text(), "pin.json")

    def test_alert_helpers_use_product_name_and_icon(self):
        for args, app_path, product_name in (
            (("--with-engine",), "build/Shaar.app", "Shaar"),
            (("--with-engine", "--preview-shaar-engine"),
             "build/Shaar Engine Preview.app", "Shaar Engine Preview"),
        ):
            with self.subTest(product_name=product_name):
                result = self._run(*args)
                self.assertEqual(result.returncode, 0, result.stderr)
                helpers = (self.root / app_path / "Contents/Frameworks/Chromium Framework.framework"
                           / "Versions/Current/Helpers")
                expected_alert_ids = {
                    "Chromium Helper (Alerts).app": "com.arcusis.shaar.helper.alerts",
                    "Chromium Helper (Aperitif Alerts).app": "com.arcusis.shaar.helper.aperitif.alerts",
                }
                for name in ALERT_HELPERS:
                    with self.subTest(helper=name):
                        contents = helpers / name / "Contents"
                        info = plistlib.loads((contents / "Info.plist").read_bytes())
                        self.assertEqual(info["CFBundleIdentifier"], expected_alert_ids[name])
                        self.assertEqual(info.get("CFBundleName"), product_name)
                        self.assertEqual(info.get("CFBundleDisplayName"), product_name)
                        self.assertEqual(info.get("CFBundleIconFile"), "app.icns")
                        self.assertNotIn("CFBundleIconName", info)
                        self.assertEqual(
                            info.get("UNUserNotificationCenter"),
                            {
                                "UNDefaultSettings": {
                                    "UNSettingAlerts": True,
                                    "UNSettingBadges": True,
                                    "UNSettingSounds": True,
                                    "UNSettingNotificationCenter": True,
                                    "UNSettingLockScreen": True,
                                    "UNSettingModalAlertStyle": True,
                                },
                            },
                        )
                        self.assertEqual((contents / "Resources/app.icns").read_bytes(), ICON.read_bytes())
                        self.assertFalse((contents / "Resources/Shaar.icns").exists())
                        self.assertFalse((contents / "Resources/Assets.car").exists())
                        localized = plistlib.loads(
                            (contents / "Resources/base.lproj/InfoPlist.strings").read_bytes())
                        self.assertEqual(localized.get("CFBundleDisplayName"), product_name)
                        self.assertEqual(localized.get("CFBundleName"), product_name)
                        self.assertEqual(localized.get("Unrelated"), "preserved")
                main_info = plistlib.loads((self.root / app_path / "Contents/Info.plist").read_bytes())
                self.assertNotIn("UNUserNotificationCenter", main_info)
                for helper_dir in sorted(helpers.glob("*.app")):
                    if helper_dir.name in ALERT_HELPERS:
                        continue
                    other_info = plistlib.loads((helper_dir / "Contents/Info.plist").read_bytes())
                    self.assertNotIn("UNUserNotificationCenter", other_info, helper_dir.name)

    def test_preview_shaar_requires_engine_and_excludes_updates(self):
        for args in (("--preview-shaar-engine",),
                     ("--with-engine", "--with-updates", "--preview-shaar-engine")):
            with self.subTest(args=args):
                self.assertEqual(self._run(*args).returncode, 2)

    def test_engine_bundle_respects_swift_job_cap(self):
        environment = dict(self.env, SHAAR_BUNDLE_SWIFT_JOBS="4")
        result = self._run("--with-engine", env=environment)

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("swift build --jobs 4", self._log())

    def test_with_updates_is_rejected_outside_release_engine_bundles(self):
        for args in (
            ("--with-updates",),
            ("--with-updates", "--configuration", "debug"),
            ("--with-engine", "--with-updates", "--configuration", "debug"),
        ):
            with self.subTest(args=args):
                result = self._run(*args)

                self.assertEqual(result.returncode, 2)
                self.assertIn("--with-updates requires --configuration release and --with-engine", result.stderr)
                self.assertEqual(self._log(), "")
                self.assertFalse((self.root / "build").exists())

    def test_unsafe_release_config_is_rejected_before_bash_sources_it(self):
        config = self.root / "scripts" / "release-config.sh"
        updated = re.sub(
            r"SHAAR_BUILD_VERSION=\d+",
            r"\g<0>;touch pwned",
            config.read_text(),
            count=1,
        )
        self.assertIn(";touch pwned", updated)
        config.write_text(updated)

        result = self._run("--with-engine")

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SHAAR_KEY=value", result.stderr)
        self.assertFalse((self.root / "pwned").exists())
        self.assertEqual(self._log(), "")

    def test_default_build_remains_release_shell_bundle(self):
        result = self._run()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("swift build --manifest-cache none --scratch-path build/swiftpm/default -c release", self._log())
        self.assertIn("Built build/Shaar Shell.app", result.stdout)
        self.assertIn("not notarized", result.stdout)
        self._assert_icon_bundle("build/Shaar Shell.app")
        self.assertTrue(
            (self.root / "build/Shaar Shell.app/Contents/Resources/ChromiumEngine/pin.json").is_file()
        )
        self.assertFalse((self.root / "build/Shaar Shell.app/Contents/Resources/ArdiaCore").exists())
        self.assertIn("codesign --force --timestamp=none --sign -", self._log())
        self.assertIn("codesign --verify --deep --strict", self._log())

    def test_engine_with_changed_component_credits_cannot_ship(self):
        pin = self.root / "ThirdParty/ChromiumEngine/notices/credits.sha256"
        pin.write_text("0" * 64)
        result = self._run("--with-engine")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Chromium credits changed", result.stderr)
        self.assertNotIn("codesign --verify --deep --strict", self._log())

    def test_with_engine_keeps_release_app_and_fetches_pinned_engine(self):
        result = self._run("--with-engine")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("swift build --manifest-cache none --scratch-path build/swiftpm/default -c release", self._log())
        self.assertIn("fetch-engine", self._log())
        self.assertIn("Built build/Shaar.app", result.stdout)
        self._assert_icon_bundle("build/Shaar.app")
        self.assertTrue(
            (self.root / "build/Shaar.app/Contents/Frameworks/Chromium Framework.framework/Versions/Current/Libraries/libengine.dylib").is_file()
        )
        notices = self.root / "build/Shaar.app/Contents/Frameworks/Chromium Framework.framework/Versions/Current/Resources/ThirdPartyNotices"
        for name in ("cocoa-display-LICENSE", "cocoa-display-NOTICE"):
            self.assertEqual((notices / name).read_bytes(),
                             (REPO / "ThirdParty/ChromiumEngine/notices" / name).read_bytes())
        self.assertIn("codesign --verify --deep --strict", self._log())

    def test_engine_bundles_stage_app_intents_metadata(self):
        config = release_feed.load_config(RELEASE_CONFIG)
        cases = (
            ("developerid", self.env, "build/Shaar.app"),
            ("appstore", self._app_store_environment(), "build/Shaar App Store.app"),
        )
        for channel, environment, app_path in cases:
            with self.subTest(channel=channel):
                self.log.unlink(missing_ok=True)
                result = self._run("--with-engine", env=environment)

                self.assertEqual(result.returncode, 0, result.stderr)
                log = self._log()
                stage_line = (
                    f"stage-app-intents {app_path}/Contents/MacOS/ArcusisBrowser "
                    f"{config.bundle_identifier} {app_path}/Contents/Resources\n"
                )
                sign_app = f"codesign --force --timestamp=none --sign - {app_path}\n"
                self.assertIn(stage_line, log)
                self.assertLess(log.index(stage_line), log.index(sign_app))
                self.assertTrue(
                    (self.root / app_path / "Contents/Resources/Metadata.appintents/extract.actionsdata").is_file()
                )

    def test_verification_and_shell_bundles_skip_app_intents_metadata(self):
        cases = (
            (("--with-engine", "--verification"), self.env, "build/Shaar Verification.app"),
            (("--with-engine", "--verification"), self._app_store_environment(), "build/Shaar Verification App Store.app"),
            ((), self.env, "build/Shaar Shell.app"),
        )
        for args, environment, app_path in cases:
            with self.subTest(args=args, app_path=app_path):
                self.log.unlink(missing_ok=True)
                result = self._run(*args, env=environment)

                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotIn("stage-app-intents", self._log())
                self.assertFalse((self.root / app_path / "Contents/Resources/Metadata.appintents").exists())

    def test_debug_configuration_uses_debug_build_and_is_not_release_ready(self):
        result = self._run("--configuration", "debug")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("swift build --manifest-cache none --scratch-path build/swiftpm/default -c debug", self._log())
        self.assertIn("Built build/Shaar Shell Debug.app", result.stdout)
        self.assertIn("not notarized or release-ready", result.stdout)
        self._assert_icon_bundle("build/Shaar Shell Debug.app")
        self.assertIn("codesign --force --timestamp=none --sign -", self._log())
        self.assertNotIn("release-ready", self._log())
        self.assertIn("codesign --verify --deep --strict", self._log())

    def test_debug_with_engine_routes_both_options(self):
        result = self._run("--with-engine", "--configuration", "debug")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("swift build --manifest-cache none --scratch-path build/swiftpm/default -c debug", self._log())
        self.assertIn("fetch-engine", self._log())
        self.assertIn("Built build/Shaar Debug.app", result.stdout)
        self.assertIn("not notarized or release-ready", result.stdout)
        self._assert_icon_bundle("build/Shaar Debug.app")

    def test_shipping_builds_never_enable_testing_or_build_the_harness(self):
        for args in ((), ("--with-engine",), ("--with-engine", "--with-updates")):
            with self.subTest(args=args):
                self.log.unlink(missing_ok=True)
                result = self._run(*args)

                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("-c release --product ArcusisBrowser\n", self._log())
                self.assertNotIn("enable-testing", self._log())
                self.assertNotIn("ShaarVerification", self._log())

    def test_shipping_bundle_rejects_executable_with_verification_code(self):
        planted = self.root / "Sources" / "ShaarVerification" / "HarnessMarkers.swift"
        planted.parent.mkdir(parents=True)
        planted.write_text(
            "enum EngineProbe {}\n"
            "enum ShaarBrowsingQA {}\n"
            "enum InspectorIdleSmoke {}\n"
            "enum ShaarDevToolsF12RouteSmoke {}\n"
            "enum WebsitePermissionPromptProbe {}\n"
            "enum ShaarSavePromptProbe {}\n"
            "enum ShaarBrowsingEdgeProbe {}\n"
            "enum HttpsOnlyProbe {}\n"
            "enum SleepingTabsProbe {}\n"
            "enum DeviceChooserProbe {}\n"
            "enum ShaarSavePromptProbe {}\n"
            "func evaluateDeviceChooserProbeInTabID() {}\n"
            "enum WebShareProbe {}\n"
            "let flag = \"--browsing-qa\"\n"
            "let shareFlag = \"--probe-web-share\"\n"
            "let elementID = \"parity-action\"\n"
            "if arguments.contains(\"--devtools-f12-route\") {}\n"
        )
        for marker in (
            "ShaarVerification",
            "EngineProbe",
            "--engine-probe",
            "--probe-data-dir",
            "ShaarBrowsingQA",
            "--browsing-qa",
            "--probe-extension-install",
            "InspectorIdleSmoke",
            "--inspector-idle-smoke",
            "--probe-measure-inspector",
            "--probe-favicon-url",
            "--probe-favicon-restore",
            "ShaarDevToolsF12RouteSmoke",
            "--devtools-f12-route",
            "WebsitePermissionPromptProbe",
            "--probe-website-permission",
            "ShaarBrowsingEdgeProbe",
            "--browsing-edge-probe",
            "--platform-parity-probe",
            "parity-action",
            "--probe-https-only",
            "HttpsOnlyProbe",
            "--probe-platform-prompts",
            "--probe-web-share",
            "WebShareProbe",
            "testing: true",
            "SleepingTabsProbe",
            "--sleeping-tabs-probe",
            "--probe-device-choosers",
            "DeviceChooserProbe",
            "ShaarSavePromptProbe",
            "--save-prompt-probe",
            "evaluateDeviceChooserProbe",
            "shaar-chooser:",
        ):
            with self.subTest(marker=marker):
                self.log.unlink(missing_ok=True)
                (self.binary_dir / "ArcusisBrowser").write_text(f"stub binary {marker}")
                result = self._run("--with-engine")

                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("Verification code found", result.stderr)
                self.assertNotIn("codesign", self._log())

    def test_shipping_sources_reject_a_planted_harness(self):
        planted = self.root / "Sources" / "ArcusisBrowser" / "PlantedHarness.swift"
        planted.parent.mkdir(parents=True)
        planted.write_text('let launch = "--planted-probe"\n')
        result = self._run("--with-engine")

        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("Verification code found", result.stderr)
        self.assertIn("--planted-probe", result.stderr)
        self.assertNotIn("codesign", self._log())

    def test_verification_builds_separate_testable_harness_bundle(self):
        self._bundle_the_tool()
        result = self._run("--with-engine", "--verification")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(
            "swift build --manifest-cache none --scratch-path build/swiftpm/verification -c release "
            "--product ShaarVerification -Xswiftc -enable-testing",
            self._log(),
        )
        self.assertNotIn("-Xcc", self._log())
        self.assertIn(
            "SHAAR_PACKAGE_VERIFICATION_BUILD=1 swift_build --product",
            SCRIPT.read_text(),
        )
        self.assertNotIn("build/swiftpm/default", self._log())
        self.assertIn("Built build/Shaar Verification.app", result.stdout)
        plist = self._info_plist("build/Shaar Verification.app")
        config = release_feed.load_config(RELEASE_CONFIG)
        self.assertEqual(plist["CFBundleExecutable"], "ShaarVerification")
        self.assertEqual(plist["CFBundleIdentifier"], config.verification_bundle_identifier)
        self.assertNotEqual(plist["CFBundleIdentifier"], config.bundle_identifier)
        self.assertTrue((self.root / "build/Shaar Verification.app/Contents/MacOS/ShaarVerification").is_file())
        self.assertFalse((self.root / "build/Shaar Verification.app/Contents/MacOS/ArcusisBrowser").exists())
        self.assertTrue((self.root / "build/Shaar Verification.app/Contents/MacOS/shaar").is_file())
        self.assertEqual(
            (self.root / "build/Shaar Verification.app/Contents/MacOS/shaar").read_text(),
            "stub cli",
        )
        log = self._log()
        self.assertIn(
            "swift build --manifest-cache none --scratch-path build/swiftpm/verification -c release "
            "--product shaar\n",
            log,
        )
        self.assertIn(
            "SHAAR_PACKAGE_VERIFICATION_BUILD=0 swift_build --product shaar",
            SCRIPT.read_text(),
        )
        sign_cli = (
            "codesign --force --timestamp=none --sign - "
            "--identifier com.arcusis.browser.verification.cli "
            "build/Shaar Verification.app/Contents/MacOS/shaar\n"
        )
        sign_app = "codesign --force --timestamp=none --sign - build/Shaar Verification.app\n"
        self.assertIn(sign_cli, log)
        self.assertIn(sign_app, log)
        self.assertLess(log.index(sign_cli), log.index(sign_app))
        self.assertTrue(
            (self.root / "build/Shaar Verification.app/Contents/Frameworks/Chromium Framework.framework").is_dir()
        )
        self.assertFalse((self.root / "build/Shaar.app").exists())

    def test_app_store_verification_bundle_still_excludes_shaar_cli(self):
        self._bundle_the_tool()
        result = self._run("--with-engine", "--verification", env=self._app_store_environment())

        self.assertEqual(result.returncode, 0, result.stderr)
        app = self.root / "build/Shaar Verification App Store.app"
        self.assertTrue((app / "Contents/MacOS/ShaarVerification").is_file())
        self.assertFalse((app / "Contents/MacOS/shaar").exists())
        self.assertNotIn("--product shaar", self._log())

    def test_shaar_test_engine_is_verification_only_and_selected_explicitly(self):
        environment = {**self.env, "SHAAR_TEST_SHAAR_ENGINE": "1"}
        rejected = self._run("--with-engine", env=environment)
        self.assertEqual(rejected.returncode, 2)
        self.assertIn("allowed only in a verification bundle", rejected.stderr)
        self.assertEqual(self._log(), "")

        accepted = self._run("--with-engine", "--verification", env=environment)
        self.assertEqual(accepted.returncode, 0, accepted.stderr)
        self.assertIn("fetch-shaar-test-engine", self._log())
        self.assertNotIn("fetch-engine\n", self._log())
        self.assertTrue(
            (self.root / "build/Shaar Verification.app/Contents/Frameworks/Chromium Framework.framework").is_dir()
        )

    def _files(self, app):
        """Every file, link and mode of the app."""
        return {str(path.relative_to(app)): (path.lstat().st_mode, os.readlink(path) if path.is_symlink()
                                             else path.read_bytes() if path.is_file() else None)
                for path in app.rglob("*")}

    def test_swapped_test_engine_gives_the_same_bundle_without_a_swift_build(self):
        self._bundle_the_tool()
        app = self.root / "build/Shaar Verification.app"
        library = self.framework / "Versions/Current/Libraries/libengine.dylib"
        built = self._run("--with-engine", "--verification", env={**self.env, "SHAAR_TEST_SHAAR_ENGINE": "1"})
        self.assertEqual(built.returncode, 0, built.stderr)
        expected = self._files(app)

        library.write_text("shipping library")
        leftover = self.framework / "Versions/Current/Libraries/only-in-the-shipping-engine.dylib"
        leftover.write_text("shipping library")
        self.assertEqual(self._run("--with-engine", "--verification").returncode, 0)
        self.assertNotEqual(self._files(app), expected)

        library.write_text("stub library")
        leftover.unlink()
        self.log.unlink()
        swapped = self._run(script="swap-test-engine.sh")
        self.assertEqual(swapped.returncode, 0, swapped.stderr)
        self.assertEqual(self._files(app), expected)
        log = self._log()
        self.assertIn("fetch-shaar-test-engine\n", log)
        self.assertNotIn("swift build", log)
        framework = "codesign --force --timestamp=none --sign - build/Shaar Verification.app/Contents/Frameworks/" \
                    "Chromium Framework.framework\n"
        whole = "codesign --force --timestamp=none --sign - build/Shaar Verification.app\n"
        checked = "codesign --verify --deep --strict build/Shaar Verification.app\n"
        self.assertLess(log.index(framework), log.index(whole))
        self.assertLess(log.index(whole), log.index(checked))

    def test_test_engine_is_not_swapped_into_a_missing_bundle(self):
        result = self._run(script="swap-test-engine.sh")
        self.assertEqual(result.returncode, 1)
        self.assertIn("no verification bundle with an engine", result.stderr)
        self.assertEqual(self._log(), "")

    def test_verification_requires_engine_and_never_carries_updates(self):
        for args in (("--verification",), ("--with-engine", "--with-updates", "--verification")):
            with self.subTest(args=args):
                result = self._run(*args)

                self.assertEqual(result.returncode, 2)
                self.assertIn("--verification requires --with-engine and excludes --with-updates", result.stderr)
                self.assertEqual(self._log(), "")

    def test_resource_corruption_stops_bundle_before_signing(self):
        data = self.binary_dir / "ArcusisBrowser_BrowserCore.bundle/Contents/Resources/public_suffix_list.dat"
        data.write_text("corrupt")

        result = self._run()

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("BrowserCore resource hash mismatch", result.stderr)
        self.assertNotIn("codesign", self._log())

    def test_unstaged_swiftpm_bundle_stops_before_signing(self):
        extra = self.binary_dir / "ArcusisBrowser_Future.bundle"
        extra.mkdir()
        (extra / "Info.plist").write_text("future")

        result = self._run()

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("was not staged into the app", result.stderr)
        self.assertIn("ArcusisBrowser_Future.bundle", result.stderr)
        self.assertNotIn("codesign", self._log())

    def test_mock_keychain_marks_every_adhoc_bundle(self):
        cases = (
            ((), "build/Shaar Shell.app"),
            (("--with-engine",), "build/Shaar.app"),
            (("--with-engine", "--configuration", "debug"), "build/Shaar Debug.app"),
            (("--with-engine", "--verification"), "build/Shaar Verification.app"),
            (("--mock-keychain",), "build/Shaar Shell.app"),
        )
        for args, app_path in cases:
            with self.subTest(args=args):
                environment = dict(self.env)
                if "--mock-keychain" not in args:
                    environment["SHAAR_MOCK_KEYCHAIN"] = "1"
                result = self._run(*args, env=environment)

                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIs(self._info_plist(app_path)["ShaarUseMockKeychain"], True)

    def test_regular_engine_bundle_keeps_the_real_keychain(self):
        result = self._run("--with-engine")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("ShaarUseMockKeychain", self._info_plist("build/Shaar.app"))

    def test_release_bundle_refuses_mock_keychain_before_build(self):
        cases = (
            (("--with-engine", "--with-updates"), {"SHAAR_MOCK_KEYCHAIN": "1"}),
            (("--with-engine", "--with-updates", "--mock-keychain"), {}),
            (("--with-engine", "--with-updates"), {"SHAAR_MOCK_KEYCHAIN": "true"}),
        )
        for args, extra in cases:
            with self.subTest(args=args, extra=extra):
                result = self._run(*args, env=dict(self.env, **extra))

                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("ShaarUseMockKeychain", result.stderr)
                self.assertEqual(self._log(), "")
                self.assertFalse((self.root / "build/Shaar.app").exists())

    def test_invalid_mock_keychain_value_fails_before_build(self):
        result = self._run("--with-engine", env=dict(self.env, SHAAR_MOCK_KEYCHAIN="maybe"))

        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("SHAAR_MOCK_KEYCHAIN", result.stderr)
        self.assertEqual(self._log(), "")

    def test_invalid_duplicate_and_malformed_options_fail_before_build(self):
        invalid_arguments = (
            ("--unknown",),
            ("--configuration",),
            ("--configuration", "fast"),
            ("--configuration", "debug", "--configuration", "release"),
            ("--with-engine", "--with-engine"),
            ("--with-updates", "--with-updates"),
            ("--verification", "--verification"),
            ("--mock-keychain", "--mock-keychain"),
            ("--configuration", "--with-engine"),
        )
        for args in invalid_arguments:
            with self.subTest(args=args):
                result = self._run(*args)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(self._log(), "")


if __name__ == "__main__":
    unittest.main()
