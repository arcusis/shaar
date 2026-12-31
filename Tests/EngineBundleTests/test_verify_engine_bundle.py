# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from __future__ import annotations

import hashlib
import importlib.util
from itertools import combinations
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch

REPO = Path(__file__).resolve().parents[2]
MODULE = REPO / "scripts/verify_engine_bundle.py"
sys.path.insert(0, str(REPO / "Tests/ShaarEngineSourceBuildTests"))

from engine_texts_fixture import write_engine_texts  # noqa: E402

spec = importlib.util.spec_from_file_location("verify_engine_bundle", MODULE)
verifier = importlib.util.module_from_spec(spec)
assert spec and spec.loader
spec.loader.exec_module(verifier)
FEED_SPEC = importlib.util.spec_from_file_location("release_feed_for_verifier_tests", REPO / "scripts/release_feed.py")
release_feed = importlib.util.module_from_spec(FEED_SPEC)
sys.modules[FEED_SPEC.name] = release_feed
FEED_SPEC.loader.exec_module(release_feed)


class EngineBundleVerifierTests(unittest.TestCase):
    def test_framework_identity_is_shaar(self):
        self.assertEqual(verifier.FRAMEWORK_ID, "com.arcusis.shaar.framework")

    def test_helper_identifiers_match_packaging(self):
        packaging = runpy.run_path(str(REPO / "scripts/rebrand-engine-framework.py"))
        self.assertEqual(self.helper_map, packaging["HELPER_IDS"])
        self.assertEqual(len(set(self.helper_map.values())), len(self.helper_map))
        self.assertEqual(verifier.ALERT_SERVICE_HELPERS, {
            name: identifier for name, identifier in self.helper_map.items() if identifier.endswith(".alerts")
        })

    def test_swapped_helper_identifiers_are_rejected(self):
        for first, second in combinations(self.helper_map, 2):
            with self.subTest(first=first, second=second):
                paths = [self.helpers / name / "Contents/Info.plist" for name in (first, second)]
                originals = [path.read_bytes() for path in paths]
                try:
                    for path, original, other in zip(paths, originals, (second, first)):
                        info = plistlib.loads(original)
                        info["CFBundleIdentifier"] = self.helper_map[other]
                        path.write_bytes(plistlib.dumps(info))
                    self.assertEqual(self.verify()["reason"], "helper_identity_mismatch")
                finally:
                    for path, original in zip(paths, originals):
                        path.write_bytes(original)

    def test_swapped_helper_signatures_are_rejected(self):
        first = "Shaar Helper (GPU).app"
        second = "Shaar Helper (Aperitif GPU).app"
        self.helper_map[first], self.helper_map[second] = self.helper_map[second], self.helper_map[first]
        self.assertEqual(self.verify()["reason"], "signature_identifier_mismatch")

    def setUp(self, helper_prefix: str = "Shaar Helper"):
        self.helper_prefix = helper_prefix
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.repo = self.root / "repo"
        self.app = self.root / "Shaar.app"
        self.framework = self.app / "Contents/Frameworks/Chromium Framework.framework"
        self.versioned = self.framework / "Versions/157.0.8103.51"
        self.helpers = self.versioned / "Helpers"
        self.packaged = self.app / "Contents/Resources/ChromiumEngine"
        self.archive = self.root / "engine.tar.xz"
        source = self.repo / "ThirdParty/ChromiumEngine"
        (self.repo / "scripts").mkdir(parents=True)
        source.mkdir(parents=True)
        shutil.copy2(REPO / "scripts/engine_payload.py", self.repo / "scripts/engine_payload.py")
        shutil.copy2(REPO / "scripts/engine_patches.py", self.repo / "scripts/engine_patches.py")
        self.patch_entry = {"file": "ThirdParty/ChromiumEngine/patches/0001-test.patch", "sha256": "b" * 64}
        (source / "source-build.json").write_text(json.dumps({
            "chromium": {"commit": "a" * 40}, "patches": [self.patch_entry]}))
        (self.app / "Contents/MacOS").mkdir(parents=True)
        self.packaged.mkdir(parents=True)
        self.framework.mkdir(parents=True)
        (self.versioned / "Resources").mkdir(parents=True)
        (self.versioned / "Libraries").mkdir()
        self.helpers.mkdir()
        self.payload = b"engine payload fixture"
        self.engine_plist = plistlib.dumps({
            "CFBundleIdentifier": verifier.FRAMEWORK_ID,
            "CFBundleDisplayName": "Shaar Engine",
            "CFBundleName": "Shaar Engine",
        })
        (self.versioned / "Resources/data.bin").write_bytes(self.payload)
        (self.versioned / "Resources/Info.plist").write_bytes(self.engine_plist)
        (self.versioned / "Chromium Framework").write_bytes(
            b"Chromium Framework.framework\0Chromium Framework\0"
            + f"{helper_prefix}.app/Contents/MacOS/{helper_prefix}\0".encode("ascii")
        )
        for name, target in {
            "Chromium Framework": "Versions/Current/Chromium Framework",
            "Helpers": "Versions/Current/Helpers",
            "Libraries": "Versions/Current/Libraries",
            "Resources": "Versions/Current/Resources",
        }.items():
            (self.framework / name).symlink_to(target)
        (self.framework / "Versions/Current").symlink_to("157.0.8103.51")
        contents = self.app / "Contents"
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": verifier.APP_ID, "CFBundleExecutable": verifier.APP_EXECUTABLE,
        }))
        (contents / "MacOS/ArcusisBrowser").write_bytes(b"fixture executable")
        (contents / "MacOS" / verifier.CLI_EXECUTABLE).write_bytes(b"fixture cli")
        self.helper_map = {}
        for name in verifier.STANDALONE_HELPERS:
            (self.helpers / name).write_bytes(b"standalone helper")
        expected_helpers, alert_service_helpers = verifier._helpers_for_prefix(helper_prefix)
        for name, (identifier, executable) in expected_helpers.items():
            helper = self.helpers / name
            (helper / "Contents/MacOS").mkdir(parents=True)
            alert_service = name in alert_service_helpers
            plain_aperitif = name in verifier.PLAIN_APERITIF_HELPERS
            icon_name = "app.icns" if alert_service else "Shaar.icns"
            display_name = "Shaar" if alert_service else verifier._helper_display_name(name)
            info = {
                "CFBundleIdentifier": identifier, "CFBundleExecutable": executable,
                "CFBundleDisplayName": display_name,
                "CFBundleName": display_name,
                "CFBundleIconFile": icon_name,
            }
            if plain_aperitif:
                info["NSLocalNetworkUsageDescription"] = verifier.LOCAL_NETWORK_USAGE_DESCRIPTIONS["en"]
            if alert_service:
                info["UNUserNotificationCenter"] = verifier.ALERT_NOTIFICATION_CENTER_SETTINGS
            (helper / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
            resources_dir = helper / "Contents/Resources"
            resources_dir.mkdir()
            shutil.copy2(verifier.SHAAR_ICON, resources_dir / icon_name)
            if plain_aperitif:
                for lang, description in verifier.LOCAL_NETWORK_USAGE_DESCRIPTIONS.items():
                    localized = resources_dir / f"{lang}.lproj/InfoPlist.strings"
                    localized.parent.mkdir()
                    localized.write_bytes(plistlib.dumps({
                        "CFBundleDisplayName": display_name,
                        "CFBundleName": display_name,
                        "NSLocalNetworkUsageDescription": description,
                    }))
            helper_binary = helper / "Contents/MacOS" / executable
            helper_binary.write_bytes(
                b"../../../../Chromium Framework"
                if name == f"{helper_prefix}.app"
                else b"helper fixture"
            )
            self.helper_map[name] = identifier
        notices = self.versioned / "Resources/ThirdPartyNotices"
        notices.mkdir()
        for name in verifier.COCOA_NOTICES:
            shutil.copy2(REPO / "ThirdParty/ChromiumEngine/notices" / name, notices / name)
        self._seal_fixture()
        pin = {
            "schemaVersion": 1, "sourceKind": "shaar",
            "releaseTag": "engine-157.0.8103.51-shaar.4",
            "asset": "ShaarEngine-157.0.8103.51-shaar.4.tar.xz",
            "sha256": "0" * 64,
        }
        self.pin_path = source / "pin.json"
        for name in ("LICENSE", "NOTICE", "THIRD_PARTY_NOTICES.md"):
            (self.repo / name).write_text(f"fixture {name}\n")
        self._write_archive(pin)
        self.pin_path.write_text(json.dumps(pin, sort_keys=True) + "\n")
        (self.packaged / "pin.json").write_bytes(self.pin_path.read_bytes())
        for filename in ("LICENSE", "NOTICE", "THIRD_PARTY_NOTICES.md"):
            (self.packaged / filename).write_bytes((self.repo / filename).read_bytes())

    def tearDown(self):
        self.temp.cleanup()

    def _seal_fixture(self, developer=False):
        nested = {}
        for name in (*self.helper_map, *verifier.STANDALONE_HELPERS):
            digest = b"\xbb" * 20 if developer else hashlib.sha1(name.encode()).digest()
            requirement = f'identifier "{self.helper_map.get(name, name)}"' if developer else f'cdhash H"{digest.hex()}"'
            nested[f"Helpers/{name}"] = {"cdhash": digest, "requirement": requirement}
        for root in [self.versioned, *(self.helpers / name / "Contents" for name in self.helper_map)]:
            files, files2 = {}, dict(nested) if root == self.versioned else {}
            for path in (root / "Resources").rglob("*"):
                if not path.is_file():
                    continue
                name = path.relative_to(root).as_posix()
                files[name] = hashlib.sha1(path.read_bytes()).digest()
                files2[name] = {"hash2": hashlib.sha256(path.read_bytes()).digest()}
                if ".lproj/" in name:
                    files[name] = {"hash": files[name], "optional": True}
                    files2[name]["optional"] = True
            for path in (root / "Libraries").rglob("*"):
                if path.is_file():
                    files2[path.relative_to(root).as_posix()] = {"hash2": hashlib.sha256(path.read_bytes()).digest()}
            seal = root / "_CodeSignature/CodeResources"
            seal.parent.mkdir(exist_ok=True)
            seal.write_bytes(plistlib.dumps({"files": files, "files2": files2,
                "rules": verifier.SEAL_RULES, "rules2": verifier.SEAL_RULES2}))

    def _write_archive(self, pin):
        with tarfile.open(self.archive, "w:xz") as tar:
            receipt = self.root / "applied-patches.json"
            receipt.write_text(json.dumps({"schemaVersion": 1, "chromiumRevision": "a" * 40,
                                           "patches": [self.patch_entry]}))
            tar.add(receipt, arcname="applied-patches.json")
            root_name = "Chromium Framework.framework"
            root_info = tarfile.TarInfo(root_name)
            root_info.type = tarfile.DIRTYPE
            tar.addfile(root_info)
            versions_info = tarfile.TarInfo(root_name + "/Versions")
            versions_info.type = tarfile.DIRTYPE
            tar.addfile(versions_info)
            current = tarfile.TarInfo(root_name + "/Versions/Current")
            current.type = tarfile.SYMTYPE
            current.linkname = "157.0.8103.51"
            tar.addfile(current)
            for name in ("Chromium Framework", "Helpers", "Libraries", "Resources"):
                link = self.framework / name
                tar.add(link, arcname=root_name + "/" + name, recursive=False)
            tar.add(self.versioned, arcname=root_name + "/Versions/157.0.8103.51")
        pin["sha256"] = hashlib.sha256(self.archive.read_bytes()).hexdigest()

    def _codesign_result(self, argv):
        if argv[-1].endswith(verifier.WIDEVINE_LIBRARY):
            return (self.google_verify_status, b"") if "--verify" in argv else (0, self.google_identity)
        if "--verify" in argv:
            self.assertEqual(argv[:5], ["/usr/bin/codesign", "--verify", "--strict", "--deep", "--verbose=2"])
            return 0, b""
        path = Path(argv[-1])
        if path == self.app:
            identifier = verifier.APP_ID
        elif path == self.framework:
            identifier = verifier.FRAMEWORK_ID
        elif path == self.app / "Contents/MacOS" / verifier.CLI_EXECUTABLE:
            identifier = verifier.CLI_ID
        else:
            identifier = self.helper_map.get(path.name, path.name)
        digest = hashlib.sha1(path.name.encode()).hexdigest()
        output = (f"Identifier={identifier}\nSignature=adhoc\nTeamIdentifier=not set\nCDHash={digest}\n").encode()
        return 0, output

    def verify(self):
        with patch.object(verifier, "_bounded_run", side_effect=self._codesign_result):
            return verifier.verify(self.repo, self.app, self.archive)

    def reset(self, helper_prefix: str = "Shaar Helper"):
        self.temp.cleanup()
        self.setUp(helper_prefix=helper_prefix)

    def test_packaged_alert_services_require_exact_product_identity(self):
        self.assertEqual(self.verify()["verification"], "passed")
        for name in ("Shaar Helper (Alerts).app", "Shaar Helper (Aperitif Alerts).app"):
            with self.subTest(helper=name):
                contents = self.helpers / name / "Contents"
                info_path = contents / "Info.plist"
                correct = plistlib.loads(info_path.read_bytes())
                for field, wrong in (
                    ("CFBundleIdentifier", "com.arcusis.shaar.helper"),
                    ("CFBundleName", "Shaar Helper"),
                    ("CFBundleDisplayName", "Shaar Helper"),
                    ("CFBundleIconFile", "Shaar.icns"),
                    ("UNUserNotificationCenter", {"UNDefaultSettings": {"UNSettingModalAlertStyle": False}}),
                ):
                    with self.subTest(field=field):
                        altered = dict(correct, **{field: wrong})
                        info_path.write_bytes(plistlib.dumps(altered))
                        self.assertEqual(self.verify()["reason"], "helper_identity_mismatch")
                        info_path.write_bytes(plistlib.dumps(correct))
                icon = contents / "Resources/app.icns"
                icon.write_bytes(b"wrong icon")
                self.assertEqual(self.verify()["reason"], "helper_icon_mismatch")
                shutil.copy2(verifier.SHAAR_ICON, icon)
                localized = contents / "Resources/base.lproj/InfoPlist.strings"
                localized.parent.mkdir(exist_ok=True)
                helper_name = name.removesuffix(".app").replace("Chromium", "Shaar", 1)
                for field in ("CFBundleDisplayName", "CFBundleName"):
                    with self.subTest(localized_field=field):
                        localized.write_bytes(plistlib.dumps({
                            "CFBundleDisplayName": "Shaar",
                            "CFBundleName": "Shaar",
                            field: helper_name,
                        }))
                        self.assertEqual(self.verify()["reason"], "helper_identity_mismatch")
                shutil.rmtree(localized.parent)

    def test_only_signed_packaging_can_rebrand_pinned_archive(self):
        contents = self.helpers / "Shaar Helper (Alerts).app/Contents"
        alerts_info = plistlib.loads((contents / "Info.plist").read_bytes())
        alerts_info["NSLocalNetworkUsageDescription"] = (
            "Allow Shaar to connect to devices and services on your local network, "
            "such as printers and local web servers."
        )
        (contents / "Info.plist").write_bytes(plistlib.dumps(alerts_info))
        resources = contents / "Resources"
        localized = resources / "base.lproj/InfoPlist.strings"
        localized.parent.mkdir()
        localized.write_bytes(plistlib.dumps({"CFBundleDisplayName": "Shaar", "keep": "value"}))
        packaging = runpy.run_path(str(REPO / "scripts/rebrand-engine-framework.py"))
        engine_texts = self.versioned / "Resources"
        write_engine_texts(packaging["ENGINE_TEXTS"], engine_texts)
        packaging["rebrand_engine_texts"](engine_texts)
        self._seal_fixture()
        signed = self.root / "signed"
        shutil.copytree(self.versioned, signed)
        for signature in list(self.versioned.rglob("_CodeSignature")):
            shutil.rmtree(signature)
        shutil.rmtree(self.versioned / "Resources/ThirdPartyNotices")
        shutil.rmtree(self.helpers / "Shaar Helper.app/Contents/Resources")
        aperitif_contents = self.helpers / "Shaar Helper (Aperitif).app/Contents"
        shutil.rmtree(aperitif_contents / "Resources")
        aperitif_info = plistlib.loads((aperitif_contents / "Info.plist").read_bytes())
        aperitif_info.update(
            CFBundleIdentifier="org.chromium.helper",
            CFBundleName="Shaar Helper (Aperitif)",
            CFBundleDisplayName="Shaar Helper (Aperitif)",
            NSLocalNetworkUsageDescription=(
                "Chromium uses your local network to access websites and devices on your network."
            ),
        )
        aperitif_info.pop("CFBundleIconFile", None)
        (aperitif_contents / "Info.plist").write_bytes(plistlib.dumps(aperitif_info))
        info = plistlib.loads((contents / "Info.plist").read_bytes())
        info.update(CFBundleIdentifier="org.chromium.alerts", CFBundleName="Chromium",
                    CFBundleIconName="Chromium", CFBundleIconFile="Shaar.icns",
                    NSLocalNetworkUsageDescription=(
                        "Chromium uses your local network to access websites and devices on your network."
                    ))
        (contents / "Info.plist").write_bytes(plistlib.dumps(info))
        localized.write_bytes(plistlib.dumps({"CFBundleDisplayName": "Chromium", "keep": "value"}))
        write_engine_texts(packaging["ENGINE_TEXTS"], engine_texts)
        texts = engine_texts / "he.lproj/locale.pak"
        upstream_texts = texts.read_bytes()
        for name in ("Assets.car", "app.icns", "Shaar.icns"):
            (resources / name).write_bytes(b"upstream")
        pin = json.loads(self.pin_path.read_text())
        self._write_archive(pin)
        self.pin_path.write_text(json.dumps(pin))
        (self.packaged / "pin.json").write_bytes(self.pin_path.read_bytes())
        shutil.rmtree(self.versioned)
        signed.rename(self.versioned)
        payload = verifier._load_payload_module(REPO)
        raw = payload.compare_payload(self.archive, self.framework, pin)
        self.assertTrue(raw["archive_metadata_verified"])
        self.assertFalse(raw["payload_match"])
        self.assertEqual(self.verify()["verification"], "passed")
        signed_texts = texts.read_bytes()
        # Re-seal each altered fixture. Valid signatures alone cannot justify a change.
        for path, data in (
            (resources / "Shaar.icns", verifier.SHAAR_ICON.read_bytes()),
            (resources / "Assets.car", b"upstream"),
            (resources / "extra.icns", b"other"),
            (localized, plistlib.dumps({"CFBundleDisplayName": "Shaar", "keep": "changed"})),
            (self.versioned / "Resources/ThirdPartyNotices/cocoa-display-LICENSE", b"wrong"),
            (self.versioned / "Resources/ThirdPartyNotices/cocoa-display-NOTICE", b"wrong"),
            (self.versioned / "_CodeSignature/extra", b"not part of signing"),
            (texts, upstream_texts),
            (texts, signed_texts + b"more"),
        ):
            with self.subTest(path=path):
                original = path.read_bytes() if path.exists() else None
                path.write_bytes(data)
                self._seal_fixture()
                self.assertEqual(self.verify()["reason"], "payload_mismatch")
                if original is None:
                    path.unlink()
                else:
                    path.write_bytes(original)

    def test_helper_local_network_usage_description_fails(self):
        self._seal_fixture()
        info_path = self.helpers / f"{self.helper_prefix} (Aperitif).app/Contents/Info.plist"
        info = plistlib.loads(info_path.read_bytes())
        info["NSLocalNetworkUsageDescription"] = (
            "Chromium uses your local network to access websites and devices on your network."
        )
        info_path.write_bytes(plistlib.dumps(info))
        self._seal_fixture()
        self.assertEqual(self.verify()["reason"], "helper_identity_mismatch")

    def test_helper_localized_local_network_usage_description_fails(self):
        localized = (
            self.helpers
            / f"{self.helper_prefix} (Alerts).app/Contents/Resources/en.lproj/InfoPlist.strings"
        )
        localized.parent.mkdir(parents=True, exist_ok=True)
        localized.write_bytes(
            plistlib.dumps(
                {
                    "CFBundleDisplayName": "Shaar",
                    "NSLocalNetworkUsageDescription": (
                        "Chromium uses your local network to access websites and devices on your network."
                    ),
                }
            )
        )
        self._seal_fixture()
        self.assertEqual(self.verify()["reason"], "helper_identity_mismatch")
        localized.write_bytes(
            plistlib.dumps(
                {
                    "CFBundleDisplayName": "Shaar",
                    "NSLocalNetworkUsageDescription": "Wrong local network description.",
                }
            )
        )
        self._seal_fixture()
        self.assertEqual(self.verify()["reason"], "helper_identity_mismatch")
        localized.write_bytes(
            plistlib.dumps(
                {
                    "CFBundleDisplayName": "Shaar",
                    "NSLocalNetworkUsageDescription": verifier.LOCAL_NETWORK_USAGE_DESCRIPTION,
                }
            )
        )
        self._seal_fixture()
        pin = json.loads(self.pin_path.read_text())
        self._write_archive(pin)
        self.pin_path.write_text(json.dumps(pin))
        (self.packaged / "pin.json").write_bytes(self.pin_path.read_bytes())
        self.assertEqual(self.verify()["verification"], "passed")

    def test_plain_aperitif_helper_requires_shaar_helper_name_and_localized_usage_for_both_engines(self):
        for prefix in verifier.HELPER_PREFIXES:
            with self.subTest(prefix=prefix):
                self.reset(helper_prefix=prefix)
                self.assertEqual(self.verify()["verification"], "passed")
                aperitif = self.helpers / f"{prefix} (Aperitif).app/Contents"
                info_path = aperitif / "Info.plist"
                correct = plistlib.loads(info_path.read_bytes())
                self.assertEqual(correct["CFBundleIdentifier"], "com.arcusis.shaar.helper.aperitif")
                self.assertEqual(correct["CFBundleExecutable"], f"{prefix} (Aperitif)")
                self.assertEqual(correct["CFBundleDisplayName"], "Shaar Helper")
                self.assertEqual(correct["CFBundleName"], "Shaar Helper")
                self.assertEqual(
                    correct["NSLocalNetworkUsageDescription"],
                    verifier.LOCAL_NETWORK_USAGE_DESCRIPTIONS["en"],
                )
                for field, wrong in (
                    ("CFBundleDisplayName", "Shaar Helper (Aperitif)"),
                    ("CFBundleDisplayName", "Shaar"),
                    ("CFBundleName", "Shaar Helper (Aperitif)"),
                    ("CFBundleName", "Shaar"),
                    ("CFBundleIdentifier", "com.arcusis.shaar.helper"),
                    ("CFBundleExecutable", "Shaar Helper"),
                    (
                        "NSLocalNetworkUsageDescription",
                        "Chromium uses your local network to access websites and devices on your network.",
                    ),
                ):
                    with self.subTest(field=field, wrong=wrong):
                        altered = dict(correct, **{field: wrong})
                        info_path.write_bytes(plistlib.dumps(altered))
                        self.assertEqual(self.verify()["reason"], "helper_identity_mismatch")
                        info_path.write_bytes(plistlib.dumps(correct))
                for lang in ("en", "he"):
                    strings_path = aperitif / f"Resources/{lang}.lproj/InfoPlist.strings"
                    correct_strings = plistlib.loads(strings_path.read_bytes())
                    for field, wrong in (
                        ("CFBundleDisplayName", "Shaar Helper (Aperitif)"),
                        ("CFBundleName", "Shaar Helper (Aperitif)"),
                        ("NSLocalNetworkUsageDescription", "Chromium uses your local network."),
                        ("NSLocalNetworkUsageDescription", "Wrong description."),
                    ):
                        with self.subTest(lang=lang, field=field, wrong=wrong):
                            strings_path.write_bytes(plistlib.dumps(dict(correct_strings, **{field: wrong})))
                            self.assertEqual(self.verify()["reason"], "helper_identity_mismatch")
                            strings_path.write_bytes(plistlib.dumps(correct_strings))
                    strings_path.unlink()
                    self.assertEqual(self.verify()["reason"], "helper_identity_mismatch")
                    strings_path.write_bytes(plistlib.dumps(correct_strings))
                for suffix in ("Aperitif GPU", "Aperitif Renderer"):
                    other_info = self.helpers / f"{prefix} ({suffix}).app/Contents/Info.plist"
                    original_other = plistlib.loads(other_info.read_bytes())
                    self.assertEqual(original_other["CFBundleDisplayName"], f"Shaar Helper ({suffix})")
                    other_info.write_bytes(plistlib.dumps(dict(
                        original_other, CFBundleDisplayName="Shaar Helper", CFBundleName="Shaar Helper"
                    )))
                    self.assertEqual(self.verify()["reason"], "helper_identity_mismatch")
                    other_info.write_bytes(plistlib.dumps(original_other))
                self.assertEqual(self.verify()["verification"], "passed")

    def test_signed_resource_seals_bind_every_hash_requirement_and_rule(self):
        seal = self.versioned / "_CodeSignature/CodeResources"
        original = seal.read_bytes()
        for section, path, key, changed in (
            ("rules2", "^Resources/", "weight", 1.0),
            ("files2", "Helpers/Shaar Helper.app", "cdhash", b"x" * 20),
            ("files2", "Helpers/Shaar Helper (Alerts).app", "requirement", "always"),
            ("files2", "Helpers/app_mode_loader", "requirement", "always"),
            ("files2", "Resources/data.bin", "hash2", b"x" * 32),
        ):
            with self.subTest(path=path, key=key):
                value = plistlib.loads(original)
                value[section][path][key] = changed
                seal.write_bytes(plistlib.dumps(value))
                self.assertEqual(self.verify()["reason"], "payload_mismatch")

    def _widevine_fixture(self):
        root = self.versioned / "Libraries/WidevineCdm"
        hashes = {}
        for name in verifier.WIDEVINE_HASHES:
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(name.encode())
            hashes[name] = hashlib.sha256(name.encode()).hexdigest()
        self.enterContext(patch.object(verifier, "WIDEVINE_HASHES", hashes))
        self.google_verify_status = 0
        self.google_identity = (
            b"Identifier=libwidevinecdm\nTeamIdentifier=EQHXZ8M8AV\n"
            b"Authority=Developer ID Application: Google LLC (EQHXZ8M8AV)\n"
            b"Authority=Developer ID Certification Authority\nAuthority=Apple Root CA\nCDHash=" + b"c" * 40
        )
        self._seal_fixture()
        return root

    def test_widevine_requires_exact_files_and_never_overrides_raw_engine(self):
        root = self._widevine_fixture()
        result = self.verify()
        self.assertEqual(result["verification"], "passed", result)
        self.assertEqual(result["widevineVersion"], "4.10.3112.0")
        raw = verifier._load_payload_module(REPO).compare_payload(
            self.archive, self.framework, json.loads(self.pin_path.read_text()))
        self.assertFalse(raw["payload_match"])
        for name in verifier.WIDEVINE_HASHES:
            with self.subTest(name=name):
                path = root / name
                path.write_bytes(b"replacement")
                self._seal_fixture()
                self.assertEqual(self.verify()["reason"], "widevine_hash_mismatch")
                path.write_bytes(name.encode())
        extra = root / "extra"
        extra.write_bytes(b"unexpected")
        self.assertEqual(self.verify()["reason"], "widevine_inventory_mismatch")
        extra.unlink()
        manifest = root / "manifest.json"
        manifest.unlink()
        self.assertEqual(self.verify()["reason"], "widevine_inventory_mismatch")
        manifest.symlink_to("LICENSE")
        self.assertEqual(self.verify()["reason"], "widevine_inventory_mismatch")
        manifest.unlink()
        manifest.write_bytes(b"manifest.json")
        self._seal_fixture()
        pin = json.loads(self.pin_path.read_text())
        self._write_archive(pin)
        self.pin_path.write_text(json.dumps(pin))
        (self.packaged / "pin.json").write_bytes(self.pin_path.read_bytes())
        self.assertEqual(self.verify()["reason"], "payload_mismatch")

    def test_widevine_requires_google_developer_id_and_valid_signature(self):
        self._widevine_fixture()
        original = self.google_identity
        for before, after in ((b"Google LLC", b"Other Corp"), (b"EQHXZ8M8AV", b"OTHER12345")):
            with self.subTest(field=before):
                self.google_identity = original.replace(before, after)
                self.assertEqual(self.verify()["reason"], "widevine_signature_mismatch")
        self.google_identity = original
        self.google_verify_status = 1
        self.assertEqual(self.verify()["reason"], "codesign_verification_failed")

    def test_real_parser_payload_and_report_are_deterministic_and_bounded(self):
        first = self.verify()
        second = self.verify()
        self.assertEqual(first, second)
        self.assertEqual(first["verification"], "passed", first)
        self.assertTrue(first["bundleIdentityVerified"])
        self.assertTrue(first["payloadMatch"])
        self.assertEqual(first["signatureKind"], "adhoc")
        self.assertEqual(len(first["signatureIdentitiesSha256"]), 14)
        self.assertFalse(first["sourceProvenanceVerified"])
        self.assertFalse(first["notarizationVerified"])
        self.assertFalse(first["releaseReady"])
        self.assertGreater(first["payload"]["memberCount"], 12)
        self.assertEqual(first["payload"]["mismatchCount"], 0)
        encoded = json.dumps(first, sort_keys=True, separators=(",", ":"))
        self.assertNotIn(str(self.root), encoded)
        self.assertNotIn("timestamp", encoded.lower())
        self.assertNotIn("members", encoded)

    def test_incomplete_archive_patch_receipt_is_rejected(self):
        receipt = self.root / "applied-patches.json"
        receipt.write_text(json.dumps({"schemaVersion": 1, "chromiumRevision": "a" * 40,
                                       "patches": []}))
        with tarfile.open(self.archive, "w:xz") as tar:
            tar.add(receipt, arcname="applied-patches.json")
            tar.add(self.framework, arcname="Chromium Framework.framework")
        pin = json.loads(self.pin_path.read_text())
        pin["sha256"] = hashlib.sha256(self.archive.read_bytes()).hexdigest()
        self.pin_path.write_text(json.dumps(pin, sort_keys=True) + "\n")
        (self.packaged / "pin.json").write_bytes(self.pin_path.read_bytes())
        self.assertEqual(self.verify()["reason"], "archive_patch_receipt_invalid")

    def test_malformed_pin_packaged_substitution_and_helper_mismatch_fail(self):
        self.pin_path.write_text("{bad\n")
        self.assertEqual(self.verify()["reason"], "pin_malformed")
        self.reset()
        (self.packaged / "LICENSE").write_text("substituted")
        self.assertEqual(self.verify()["reason"], "packaged_license_mismatch")
        self.reset()
        (self.helpers / "Shaar Helper.app/Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "com.attacker.helper", "CFBundleExecutable": "Shaar Helper",
        }))
        self.assertEqual(self.verify()["reason"], "helper_identity_mismatch")

    def test_chromium_helper_name_and_icon_fail(self):
        helper = self.helpers / "Shaar Helper.app/Contents"
        info = plistlib.loads((helper / "Info.plist").read_bytes())
        info["CFBundleDisplayName"] = "Chromium Helper"
        (helper / "Info.plist").write_bytes(plistlib.dumps(info))
        self.assertEqual(self.verify()["reason"], "helper_identity_mismatch")
        self.reset()
        helper = self.helpers / "Shaar Helper.app/Contents"
        (helper / "Resources/Shaar.icns").write_bytes(b"not the Shaar icon")
        self.assertEqual(self.verify()["reason"], "helper_icon_mismatch")

    def test_embedded_runtime_names_must_match_packaged_framework_and_helper(self):
        (self.versioned / "Chromium Framework").write_bytes(b"Shaar Framework.framework")
        self.assertEqual(self.verify()["reason"], "runtime_bundle_name_mismatch")
        self.reset()
        helper = self.helpers / "Shaar Helper.app/Contents/MacOS/Shaar Helper"
        helper.write_bytes(b"../../../../Shaar Framework")
        self.assertEqual(self.verify()["reason"], "runtime_helper_framework_name_mismatch")
        self.reset()
        (self.versioned / "Helpers/Shaar Helper.app/Contents/MacOS/Shaar Helper").unlink()
        self.assertEqual(self.verify()["reason"], "runtime_bundle_artifact_missing")
        self.reset()
        (self.versioned / "Chromium Framework").write_bytes(
            b"Chromium Framework.framework\0Chromium Framework\0"
            b"Chromium Helper.app/Contents/MacOS/Chromium Helper\0"
        )
        self.assertEqual(self.verify()["reason"], "runtime_bundle_artifact_missing")

    def test_legacy_chromium_helper_set_passes_and_mixed_sets_fail(self):
        self.reset(helper_prefix="Chromium Helper")
        self.assertEqual(self.verify()["verification"], "passed")
        (self.helpers / "Chromium Helper (GPU).app").rename(self.helpers / "Shaar Helper (GPU).app")
        self.assertEqual(self.verify()["reason"], "helper_set_mismatch")

    def test_verifier_checks_the_shipping_identifier_and_rejects_the_harness_identifier(self):
        config = release_feed.load_config(REPO / "scripts/release-config.sh")
        self.assertEqual(verifier.APP_ID, config.bundle_identifier)
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": config.verification_bundle_identifier,
            "CFBundleExecutable": verifier.APP_EXECUTABLE,
        }))
        self.assertEqual(self.verify()["reason"], "bundle_identity_mismatch")

    def test_missing_helper_and_escaping_framework_link_fail(self):
        shutil.rmtree(self.helpers / "Shaar Helper.app")
        self.assertEqual(self.verify()["reason"], "runtime_bundle_artifact_missing")
        self.reset()
        shutil.rmtree(self.helpers / "Shaar Helper (GPU).app")
        self.assertEqual(self.verify()["reason"], "helper_set_mismatch")
        self.reset()
        (self.framework / "Resources").unlink()
        (self.framework / "Resources").symlink_to("../../../../outside")
        self.assertEqual(self.verify()["reason"], "framework_structure_invalid")

    def test_archive_and_payload_substitution_fail(self):
        with self.archive.open("ab") as stream:
            stream.write(b"substitution")
        self.assertEqual(self.verify()["reason"], "archive_pin_mismatch")
        self.reset()
        (self.versioned / "Resources/data.bin").write_bytes(b"different payload")
        self.assertEqual(self.verify()["reason"], "payload_mismatch")

    def test_codesign_failure_malformed_output_and_identity_mismatch_fail(self):
        with patch.object(verifier, "_bounded_run", return_value=(1, b"private diagnostic")):
            result = verifier.verify(self.repo, self.app, self.archive)
        self.assertEqual(result["reason"], "codesign_verification_failed")
        self.assertNotIn("private diagnostic", json.dumps(result))
        with patch.object(verifier, "_bounded_run", side_effect=lambda argv: (0,
            b"Identifier=com.unknown\nSignature=adhoc\nTeamIdentifier=not set\nCDHash=" + b"a" * 40)):
            self.assertEqual(verifier.verify(self.repo, self.app, self.archive)["reason"], "signature_identifier_mismatch")
        with patch.object(verifier, "_bounded_run", side_effect=lambda argv: (0,
            b"Identifier=com.arcusis.browser\nTeamIdentifier=?\n")):
            self.assertEqual(verifier.verify(self.repo, self.app, self.archive)["reason"], "signature_data_unrecognized")

    def test_developer_id_chain_must_be_exact_and_match_team(self):
        self._seal_fixture(developer=True)
        valid = (b"Identifier=com.arcusis.browser\nTeamIdentifier=ABCDE12345\n"
                 b"Authority=Developer ID Application: Example Corp (ABCDE12345)\n"
                 b"Authority=Developer ID Certification Authority\nAuthority=Apple Root CA\nCDHash=" + b"b" * 40)
        def result(argv):
            if "--verify" in argv:
                return 0, b""
            path = Path(argv[-1])
            expected = (verifier.APP_ID if path == self.app else
                        verifier.FRAMEWORK_ID if path == self.framework else
                        verifier.CLI_ID if path == self.app / "Contents/MacOS" / verifier.CLI_EXECUTABLE else
                        self.helper_map.get(path.name, path.name))
            details = valid.replace(b"Identifier=com.arcusis.browser", f"Identifier={expected}".encode())
            return 0, details + f'\ndesignated => identifier "{expected}"\n'.encode()
        with patch.object(verifier, "_bounded_run", side_effect=result):
            passed = verifier.verify(self.repo, self.app, self.archive)
        self.assertEqual(passed["verification"], "passed", passed)
        self.assertEqual(passed["signatureKind"], "developer_id")
        invalid = valid.replace(b"Authority=Apple Root CA", b"Authority=")
        with patch.object(verifier, "_bounded_run", side_effect=lambda argv:
                          (0, b"" if "--verify" in argv else invalid)):
            self.assertEqual(verifier.verify(self.repo, self.app, self.archive)["reason"], "signature_data_unrecognized")

    def test_bundled_cli_requires_exact_identifier_uniform_signer_and_regular_file(self):
        cli = self.app / "Contents/MacOS" / verifier.CLI_EXECUTABLE

        passed = self.verify()
        self.assertEqual(passed["verification"], "passed", passed)
        self.assertEqual(len(passed["signatureIdentitiesSha256"]), 14)
        self.assertIn(f"{verifier.CLI_ID}:{verifier.CLI_EXECUTABLE}", passed["signatureIdentitiesSha256"])

        def wrong_id(argv):
            if "--verify" not in argv and Path(argv[-1]) == cli:
                digest = hashlib.sha1(b"shaar").hexdigest()
                return 0, f"Identifier=shaar-deadbeef\nSignature=adhoc\nTeamIdentifier=not set\nCDHash={digest}\n".encode()
            return self._codesign_result(argv)

        with patch.object(verifier, "_bounded_run", side_effect=wrong_id):
            self.assertEqual(verifier.verify(self.repo, self.app, self.archive)["reason"], "signature_identifier_mismatch")

        def foreign_signer(argv):
            if "--verify" not in argv and Path(argv[-1]) == cli:
                return 0, (
                    f"Identifier={verifier.CLI_ID}\nTeamIdentifier=ABCDE12345\n"
                    "Authority=Developer ID Application: Example Corp (ABCDE12345)\n"
                    "Authority=Developer ID Certification Authority\nAuthority=Apple Root CA\n"
                    "CDHash=" + "b" * 40 + "\n"
                ).encode()
            return self._codesign_result(argv)

        with patch.object(verifier, "_bounded_run", side_effect=foreign_signer):
            self.assertEqual(verifier.verify(self.repo, self.app, self.archive)["reason"], "signature_identity_mismatch")

        cli.unlink()
        cli.symlink_to("ArcusisBrowser")
        self.assertEqual(self.verify()["reason"], "input_not_supported")

    def test_an_app_without_the_tool_passes(self):
        (self.app / "Contents/MacOS" / verifier.CLI_EXECUTABLE).unlink()
        passed = self.verify()
        self.assertEqual(passed["verification"], "passed", passed)
        self.assertEqual(len(passed["signatureIdentitiesSha256"]), 13)

    def test_report_is_private_atomic_and_replaces_stale_pass(self):
        report = self.root / "report.json"
        report.write_text('{"verification":"passed"}\n')
        os.chmod(report, 0o644)
        result = self.verify()
        verifier._atomic_report(report, result, [self.repo, self.archive, self.app])
        self.assertEqual(report.stat().st_mode & 0o777, 0o600)
        self.assertEqual(json.loads(report.read_text()), result)
        (self.packaged / "pin.json").write_text("substituted")
        failed = self.verify()
        verifier._atomic_report(report, failed, [self.repo, self.archive, self.app])
        self.assertEqual(json.loads(report.read_text())["verification"], "failed")
        link = self.root / "link.json"
        link.symlink_to(report)
        with self.assertRaises(verifier.VerifyError):
            verifier._atomic_report(link, failed, [self.repo, self.archive, self.app])
        with self.assertRaises(verifier.VerifyError):
            verifier._atomic_report(self.archive, failed, [self.repo, self.archive, self.app])

    def test_report_accepts_standard_macos_tmp_alias(self):
        if not Path("/tmp").is_symlink():
            self.skipTest("macOS /tmp alias is not present")
        with tempfile.TemporaryDirectory(dir="/tmp") as temporary:
            report = Path(temporary) / "report.json"
            result = {"verification": "passed"}

            verifier._atomic_report(report, result, [self.repo, self.archive, self.app])

            self.assertEqual(json.loads(report.read_text()), result)


    def test_non_alert_helpers_must_not_carry_notification_center_settings(self):
        for name in ("Shaar Helper.app", "Shaar Helper (GPU).app", "Shaar Helper (Renderer).app",
                     "Shaar Helper (Aperitif).app", "Shaar Helper (Aperitif GPU).app",
                     "Shaar Helper (Aperitif Renderer).app"):
            with self.subTest(helper=name):
                plist_path = self.helpers / name / "Contents/Info.plist"
                original = plist_path.read_bytes()
                try:
                    info = plistlib.loads(original)
                    info["UNUserNotificationCenter"] = verifier.ALERT_NOTIFICATION_CENTER_SETTINGS
                    plist_path.write_bytes(plistlib.dumps(info))
                    report = self.verify()
                    self.assertEqual(report["verification"], "failed")
                    self.assertEqual(report["reason"], "helper_identity_mismatch")
                finally:
                    plist_path.write_bytes(original)


if __name__ == "__main__":
    unittest.main()
