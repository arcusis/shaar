# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

from contextlib import redirect_stderr, redirect_stdout
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "check_engine_abi_contract", ROOT / "scripts/check-engine-abi-contract.py")
CONTRACT = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = CONTRACT
SPEC.loader.exec_module(CONTRACT)


class EnginePinSelectionTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        engine = self.root / "ThirdParty/ChromiumEngine"
        self.pin_path = engine / "appstore-pin.json"
        self.archive = self.root / "build/EngineCache/ShaarEngine-157.0.8103.51-mas.6.tar.xz"
        self.archive.parent.mkdir(parents=True)
        with tarfile.open(self.archive, "w:xz") as package:
            payload = b"capture_changed\0"
            entry = tarfile.TarInfo("Framework/Chromium Framework")
            entry.size = len(payload)
            package.addfile(entry, io.BytesIO(payload))

        header = engine / "layer" / CONTRACT.PUBLIC_HEADER
        header.parent.mkdir(parents=True)
        header.write_text("""
            typedef enum { SHAAR_EVENT_MEDIA = 15 } shaar_event_kind;
            typedef enum { SHAAR_OP_MEDIA_CONTROL = 1200 } shaar_operation;
        """)
        (engine / "source-build.json").write_text(json.dumps({
            "chromium": {"version": "157.0.8103.51"},
            "layer": {"path": "ThirdParty/ChromiumEngine/layer", "files": {
                CONTRACT.PUBLIC_HEADER: hashlib.sha256(header.read_bytes()).hexdigest()
            }},
        }))
        self.mas_patch = engine / "mas.patch"
        self.mas_patch.write_text(f"--- a/{CONTRACT.PUBLIC_HEADER}\n+  SHAAR_OP_EXTRA = 1201,\n")
        (engine / "mas-build.json").write_text(json.dumps({
            "patches": [{"file": str(self.mas_patch.relative_to(self.root)),
                         "sha256": hashlib.sha256(self.mas_patch.read_bytes()).hexdigest()}],
        }))
        (engine / "abi-optional-symbols.json").write_text(json.dumps({
            "schemaVersion": 1, "symbols": {"shaar_optional": "engine-157.0.8103.51-shaar.68"},
        }))
        (engine / "pin.json").write_text(json.dumps({"asset": "developer.tar.xz"}))
        self.pin = {
            "releaseTag": "engine-157.0.8103.51-mas.6",
            "baseReleaseTag": "engine-157.0.8103.51-shaar.67",
            "asset": self.archive.name, "sha256": hashlib.sha256(self.archive.read_bytes()).hexdigest(),
        }
        self.pin_path.write_text(json.dumps(self.pin))
        bridge = self.root / "Sources/ChromiumBridge/Bridge.mm"
        bridge.parent.mkdir(parents=True)
        bridge.write_text('SHAAR_LOAD(optional, optional);\nsubmit(SHAAR_OP_EXTRA, @"capture_changed");')

    def run_checker(self, *arguments):
        output = io.StringIO()
        with (patch.object(CONTRACT, "ROOT", self.root),
              redirect_stdout(output), redirect_stderr(output),
              patch.object(CONTRACT.subprocess, "run") as nm):
            nm.return_value.stdout = ""
            status = CONTRACT.main(list(arguments))
        return status, output.getvalue()

    def test_appstore_and_explicit_pin_use_the_selected_archive_and_patch_series(self):
        for args in [("--appstore",), ("--pin", str(self.pin_path.relative_to(self.root))),
                     ("--pin", str(self.pin_path), "--archive", str(self.archive))]:
            with self.subTest(args=args):
                status, output = self.run_checker(*args)
                self.assertEqual(status, 0, output)
                self.assertIn("1 ABI patch", output)

    def test_default_uses_only_the_developer_id_pin(self):
        status, output = self.run_checker()
        self.assertEqual(status, 1)
        self.assertIn("developer.tar.xz", output)
        self.assertIn("refusing network fetch", output)

    def test_pin_and_appstore_are_mutually_exclusive(self):
        with self.assertRaises(SystemExit) as error:
            self.run_checker("--pin", str(self.pin_path), "--appstore")
        self.assertEqual(error.exception.code, 2)

    def test_appstore_rejects_an_archive_with_the_right_digest_but_wrong_name(self):
        renamed = self.archive.rename(self.root / "other.tar.xz")
        status, output = self.run_checker("--appstore", "--archive", str(renamed))
        self.assertEqual(status, 1)
        self.assertIn("does not match ThirdParty/ChromiumEngine/appstore-pin.json", output)

    def test_appstore_rejects_wrong_digest_and_reports_the_selected_pin(self):
        self.archive.write_bytes(b"other archive")
        status, output = self.run_checker("--appstore")
        self.assertEqual(status, 1)
        self.assertIn("does not match ThirdParty/ChromiumEngine/appstore-pin.json", output)

    def test_appstore_checks_optional_symbols_against_the_base_release(self):
        self.pin["baseReleaseTag"] = "engine-157.0.8103.51-shaar.68"
        self.pin_path.write_text(json.dumps(self.pin))
        status, output = self.run_checker("--appstore")
        self.assertEqual(status, 1)
        self.assertIn("missing from pinned archive exports: shaar_optional", output)

    def test_appstore_rejects_a_different_chromium_base(self):
        self.pin["baseReleaseTag"] = "engine-158.0.8103.51-shaar.67"
        self.pin_path.write_text(json.dumps(self.pin))
        status, output = self.run_checker("--appstore")
        self.assertEqual(status, 1)
        self.assertIn("different Chromium version", output)

    def test_appstore_requires_a_developer_id_base_release(self):
        del self.pin["baseReleaseTag"]
        self.pin_path.write_text(json.dumps(self.pin))
        status, output = self.run_checker("--appstore")
        self.assertEqual(status, 1)
        self.assertIn("invalid App Store baseReleaseTag", output)

    def test_appstore_rejects_developer_and_malformed_release_tags(self):
        for tag in ("engine-157.0.8103.51-shaar.67", "engine-157.0.8103.51-mas.0"):
            with self.subTest(tag=tag):
                self.pin_path.write_text(json.dumps({**self.pin, "releaseTag": tag}))
                status, output = self.run_checker("--appstore")
                self.assertEqual(status, 1)
                self.assertIn("invalid App Store engine release tag", output)

    def test_appstore_checks_patch_digests(self):
        self.mas_patch.write_text("changed")
        status, output = self.run_checker("--appstore")
        self.assertEqual(status, 1)
        self.assertIn("patch digest mismatch", output)


class EngineABIContractTests(unittest.TestCase):
    def test_pinned_pip_window_uses_the_routed_state_and_native_window_fallback(self):
        bridge = (ROOT / "Sources/ChromiumBridge/ChromiumPictureInPicture.mm").read_text()
        header = (ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h").read_text()
        self.assertNotIn("shaar_media_pip_window", CONTRACT.collect_bridge_symbols(ROOT))
        self.assertNotIn("shaar_media_pip_window(", header)
        self.assertIn("[self mediaSessionStateForTabID:tabID]", bridge)
        self.assertIn("if (!state[@\"pictureInPicture\"]) return nil;", bridge)
        self.assertIn("ARCIsPictureInPictureVideoWindow(window)", bridge)

    def test_collects_macro_and_dlsym_symbols_and_routed_values(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bridge = root / "Sources/ChromiumBridge"
            bridge.mkdir(parents=True)
            (bridge / "Bridge.mm").write_text('''
              #define SHAAR_LOAD(field, symbol) dlsym(library, "shaar_" #symbol)
              SHAAR_LOAD(run, engine_run);
              dlsym(library, "shaar_optional_call");
              const char *diagnostic = "shaar_not_an_abi_lookup";
              if (event->kind == SHAAR_EVENT_MEDIA) submit(SHAAR_OP_MEDIA_CONTROL);
            ''')
            self.assertEqual(CONTRACT.collect_bridge_symbols(root),
                             {"shaar_engine_run", "shaar_optional_call"})
            self.assertEqual(CONTRACT.collect_routes(root),
                             ({"SHAAR_EVENT_MEDIA"}, {"SHAAR_OP_MEDIA_CONTROL"}))

    def test_parses_event_and_operation_declarations_from_shipped_header(self):
        header = '''
          typedef enum { SHAAR_EVENT_MEDIA = 15 } shaar_event_kind;
          typedef enum { SHAAR_OP_MEDIA_CONTROL = 1200 } shaar_operation;
        '''
        self.assertEqual(CONTRACT.parse_header_enums(header),
                         ({"SHAAR_EVENT_MEDIA"}, {"SHAAR_OP_MEDIA_CONTROL"}))

    def test_optional_symbol_requires_a_minimum_engine_release(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            folder = root / "ThirdParty/ChromiumEngine"
            folder.mkdir(parents=True)
            manifest = folder / "abi-optional-symbols.json"
            manifest.write_text(json.dumps({"schemaVersion": 1, "symbols": {
                "shaar_optional_call": "engine-157.0.8103.51-shaar.33"
            }}))
            self.assertEqual(CONTRACT.optional_symbols(root)["shaar_optional_call"],
                             "engine-157.0.8103.51-shaar.33")
            for version in ("unspecified", "engine-157..0.8103.51-shaar.33",
                            "engine-157.0.-8103.51-shaar.33", "engine-157.0.8103.51-shaar.0"):
                manifest.write_text(json.dumps({"schemaVersion": 1, "symbols": {
                    "shaar_optional_call": version
                }}))
                with self.subTest(version=version), self.assertRaises(CONTRACT.ContractError):
                    CONTRACT.optional_symbols(root)

    def test_archive_must_match_pin_before_symbol_check(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            pin_dir = root / "ThirdParty/ChromiumEngine"
            pin_dir.mkdir(parents=True)
            archive = root / "pinned.tar.xz"
            archive.write_bytes(b"fixture")
            (pin_dir / "pin.json").write_text(json.dumps({
                "asset": archive.name, "sha256": hashlib.sha256(b"different").hexdigest()
            }))
            with self.assertRaisesRegex(CONTRACT.ContractError, "does not match"):
                CONTRACT.check_contract(root, archive, nm=lambda _: set())

    def test_missing_literals_reads_whole_c_strings_across_chunks(self):
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary) / "Chromium Framework"
            # The first literal straddles the 1 MiB read boundary; the second is only a prefix.
            binary.write_bytes(b"x" * (1024 * 1024 - 5) + b"\0capture_changed\0"
                               + b"pip_changedSuffix\0")
            self.assertEqual(
                CONTRACT.missing_literals(binary, ["capture_changed", "pip_changed", "absent"]),
                {"pip_changed", "absent"})

    def test_missing_literals_ignores_the_end_of_a_longer_string(self):
        with tempfile.TemporaryDirectory() as temporary:
            binary = Path(temporary) / "Chromium Framework"
            binary.write_bytes(b"\0on_capture_changed\0kind.state_changed\0")
            self.assertEqual(
                CONTRACT.missing_literals(binary, ["capture_changed", "state_changed"]),
                {"capture_changed"})
            # The byte before the literal sits at the end of the previous 1 MiB read.
            binary.write_bytes(b"x" * (1024 * 1024 - 1) + b"_capture_changed\0")
            self.assertEqual(CONTRACT.missing_literals(binary, ["capture_changed"]),
                             {"capture_changed"})

    def test_contract_rejects_engine_that_never_sends_capture_changes(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            bridge = root / "Sources/ChromiumBridge"
            bridge.mkdir(parents=True)
            source = bridge / "Bridge.mm"
            source.write_text('if ([kind isEqualToString:@"capture_changed"]) {}')
            header_path = root / "ThirdParty/ChromiumEngine/layer" / CONTRACT.PUBLIC_HEADER
            header_path.parent.mkdir(parents=True)
            header_path.write_text("""
              typedef enum { SHAAR_EVENT_MEDIA = 15 } shaar_event_kind;
              typedef enum { SHAAR_OP_MEDIA_CONTROL = 1200 } shaar_operation;
            """)
            (root / "ThirdParty/ChromiumEngine/source-build.json").write_text(json.dumps({
                "chromium": {"version": "157.0.8103.51"},
                "layer": {"path": "ThirdParty/ChromiumEngine/layer", "files": {
                    CONTRACT.PUBLIC_HEADER: hashlib.sha256(header_path.read_bytes()).hexdigest()
                }},
                "patches": [],
            }))
            archive = root / "ShaarEngine.tar.xz"
            with tarfile.open(archive, "w:xz") as package:
                entry = tarfile.TarInfo("Framework/Chromium Framework")
                entry.size = len(b"framework")
                package.addfile(entry, io.BytesIO(b"framework"))
            (root / "ThirdParty/ChromiumEngine/pin.json").write_text(json.dumps({
                "releaseTag": "engine-157.0.8103.51-shaar.32", "asset": archive.name,
                "sha256": hashlib.sha256(archive.read_bytes()).hexdigest(),
            }))
            with self.assertRaisesRegex(CONTRACT.ContractError, "never sends required event kinds: "
                                        "capture_changed"):
                CONTRACT.check_contract(root, archive, nm=lambda _: set())
            self.assertIn("hash-verified", CONTRACT.check_contract(
                root, archive, nm=lambda _: set(), literals=lambda *_: set())[3])
            source.write_text("// The bridge no longer reads capture changes.")
            with self.assertRaisesRegex(CONTRACT.ContractError, "no longer read by the bridge: "
                                        "capture_changed"):
                CONTRACT.check_contract(root, archive, nm=lambda _: set(), literals=lambda *_: set())

    def test_archive_member_discovery_accepts_framework_header_symlinks(self):
        with tempfile.TemporaryDirectory() as temporary:
            archive_path = Path(temporary) / "fixture.tar.xz"
            with tarfile.open(archive_path, "w:xz") as archive:
                header_data = b"header"
                header = tarfile.TarInfo("Framework/Versions/A/Headers/shaar_engine.h")
                header.size = len(header_data)
                archive.addfile(header, io.BytesIO(header_data))
                link = tarfile.TarInfo("Framework/Headers/shaar_engine.h")
                link.type = tarfile.SYMTYPE
                link.linkname = "../Versions/A/Headers/shaar_engine.h"
                archive.addfile(link)
                binary_data = b"framework"
                binary = tarfile.TarInfo("Framework/Versions/A/Chromium Framework")
                binary.size = len(binary_data)
                archive.addfile(binary, io.BytesIO(binary_data))
            self.assertEqual(CONTRACT.archive_members(archive_path), (
                {"Framework/Headers/shaar_engine.h", "Framework/Versions/A/Headers/shaar_engine.h"},
                "Framework/Versions/A/Chromium Framework"))

    def test_archive_member_discovery_rejects_ambiguous_framework_binaries(self):
        with tempfile.TemporaryDirectory() as temporary:
            archive_path = Path(temporary) / "fixture.tar.xz"
            with tarfile.open(archive_path, "w:xz") as archive:
                for name in ("Framework/Chromium Framework", "Other/Chromium Framework"):
                    payload = name.encode()
                    entry = tarfile.TarInfo(name)
                    entry.size = len(payload)
                    archive.addfile(entry, io.BytesIO(payload))

            with self.assertRaisesRegex(CONTRACT.ContractError, "exactly one Chromium Framework binary"):
                CONTRACT.archive_members(archive_path)

    def test_source_build_header_is_digest_checked_and_includes_pinned_patch_declarations(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            layer = root / "ThirdParty/ChromiumEngine/layer"
            header_path = layer / CONTRACT.PUBLIC_HEADER
            header_path.parent.mkdir(parents=True)
            header_path.write_text('''
              typedef enum { SHAAR_EVENT_MEDIA = 15 } shaar_event_kind;
              typedef enum { SHAAR_OP_MEDIA_CONTROL = 1200 } shaar_operation;
            ''')
            relative_patch = "ThirdParty/ChromiumEngine/patches/0001-abi.patch"
            patch_path = root / relative_patch
            patch_path.parent.mkdir(parents=True)
            patch = '''--- a/chrome/browser/shaar/public/shaar_engine.h
+++ b/chrome/browser/shaar/public/shaar_engine.h
@@ -2,1 +2,2 @@
 typedef enum { SHAAR_OP_MEDIA_CONTROL = 1200 } shaar_operation;
+  SHAAR_OP_ADDED_BY_PATCH = 1201,
'''
            patch_path.write_text(patch)
            header_relative = "chrome/browser/shaar/public/shaar_engine.h"
            manifest = {
                "chromium": {"version": "157.0.8103.51"},
                "layer": {"path": "ThirdParty/ChromiumEngine/layer", "files": {
                    header_relative: hashlib.sha256(header_path.read_bytes()).hexdigest()
                }},
                "patches": [{"file": relative_patch,
                             "sha256": hashlib.sha256(patch.encode()).hexdigest()}],
            }
            (root / "ThirdParty/ChromiumEngine/source-build.json").write_text(json.dumps(manifest))
            events, operations, origin = CONTRACT.source_build_header(root, {
                "releaseTag": "engine-157.0.8103.51-shaar.32"
            })
            self.assertEqual(events, {"SHAAR_EVENT_MEDIA"})
            self.assertEqual(operations, {"SHAAR_OP_MEDIA_CONTROL", "SHAAR_OP_ADDED_BY_PATCH"})
            self.assertIn("hash-verified source-build header", origin)

    def test_source_build_header_rejects_patch_paths_outside_repository(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            header_path = root / "ThirdParty/ChromiumEngine/layer" / CONTRACT.PUBLIC_HEADER
            header_path.parent.mkdir(parents=True)
            header_path.write_text('''
              typedef enum { SHAAR_EVENT_MEDIA = 15 } shaar_event_kind;
              typedef enum { SHAAR_OP_MEDIA_CONTROL = 1200 } shaar_operation;
            ''')
            outside = root.parent / "outside-abi.patch"
            outside.write_text("not an ABI patch")
            relative_header = CONTRACT.PUBLIC_HEADER
            manifest = {
                "chromium": {"version": "157.0.8103.51"},
                "layer": {"path": "ThirdParty/ChromiumEngine/layer", "files": {
                    relative_header: hashlib.sha256(header_path.read_bytes()).hexdigest()
                }},
                "patches": [{"file": "../outside-abi.patch",
                             "sha256": hashlib.sha256(outside.read_bytes()).hexdigest()}],
            }
            (root / "ThirdParty/ChromiumEngine/source-build.json").write_text(json.dumps(manifest))
            with self.assertRaisesRegex(CONTRACT.ContractError, "escapes the repository"):
                CONTRACT.source_build_header(root, {"releaseTag": "engine-157.0.8103.51-shaar.32"})

    def test_source_build_header_rejects_patch_symlink_loops(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            header_path = root / "ThirdParty/ChromiumEngine/layer" / CONTRACT.PUBLIC_HEADER
            header_path.parent.mkdir(parents=True)
            header_path.write_text('''
              typedef enum { SHAAR_EVENT_MEDIA = 15 } shaar_event_kind;
              typedef enum { SHAAR_OP_MEDIA_CONTROL = 1200 } shaar_operation;
            ''')
            patch_path = root / "ThirdParty/ChromiumEngine/patches/loop.patch"
            patch_path.parent.mkdir(parents=True)
            patch_path.symlink_to("loop.patch")
            relative_header = CONTRACT.PUBLIC_HEADER
            manifest = {
                "chromium": {"version": "157.0.8103.51"},
                "layer": {"path": "ThirdParty/ChromiumEngine/layer", "files": {
                    relative_header: hashlib.sha256(header_path.read_bytes()).hexdigest()
                }},
                "patches": [{"file": "ThirdParty/ChromiumEngine/patches/loop.patch", "sha256": "unused"}],
            }
            (root / "ThirdParty/ChromiumEngine/source-build.json").write_text(json.dumps(manifest))
            with self.assertRaisesRegex(CONTRACT.ContractError, "escapes the repository"):
                CONTRACT.source_build_header(root, {"releaseTag": "engine-157.0.8103.51-shaar.32"})


if __name__ == "__main__":
    unittest.main()
