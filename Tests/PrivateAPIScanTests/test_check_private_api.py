# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock


SCRIPT = Path(__file__).resolve().parents[2] / "scripts/check-private-api.py"
spec = importlib.util.spec_from_file_location("check_private_api", SCRIPT)
scan = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = scan
spec.loader.exec_module(scan)

IMPORTS = """\
/tmp/App.app/Contents/MacOS/App [arm64]:
    -imports:
      0x0000  _objc_msgSend  (from libobjc)
      0x0001  _CFRelease  (from CoreFoundation)
      0x0002  _SLSGetDisplayLink  (from SkyLight)
      0x0003  _dispatch_once_f [weak-import] (from libSystem)
      0x0004  _ChromeMain  (from Chromium Framework)
"""

DEPENDENTS = """\
/tmp/App.app/Contents/MacOS/App [arm64]:
    -linked_dylibs:
        attributes       load path
                         /System/Library/Frameworks/AppKit.framework/Versions/A/AppKit
        weak-link        /System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight
                         @rpath/Chromium Framework.framework/Chromium Framework
"""

TBD = """\
--- !tapi-tbd
install-name: '/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation'
exports:
  - archs: [ arm64 ]
    symbols: [ _CFRelease, _CFHidden, _objc_msgSend ]
    objc-classes: [ NSThing ]
...
"""

HEADER = "void CFRelease(const void *cf);\n@interface NSThing @end\n"


def make_sdk(root: Path) -> Path:
    sdk = root / "SDK"
    framework = sdk / "System/Library/Frameworks/CoreFoundation.framework"
    framework.mkdir(parents=True)
    (framework / "CoreFoundation.tbd").write_text(TBD)
    (framework / "Headers").mkdir()
    (framework / "Headers/CoreFoundation.h").write_text(HEADER)
    (sdk / "usr/lib").mkdir(parents=True)
    (sdk / "usr/include").mkdir(parents=True)
    return sdk


class ParsingTests(unittest.TestCase):
    def test_parse_imports_reads_symbols_libraries_and_weak_attribute(self):
        self.assertEqual(scan.parse_imports(IMPORTS), [
            ("_objc_msgSend", "libobjc"),
            ("_CFRelease", "CoreFoundation"),
            ("_SLSGetDisplayLink", "SkyLight"),
            ("_dispatch_once_f", "libSystem"),
            ("_ChromeMain", "Chromium Framework"),
        ])

    def test_parse_dependents_keeps_paths_with_spaces(self):
        paths = scan.parse_dependents(DEPENDENTS)
        self.assertEqual(paths[-1], "@rpath/Chromium Framework.framework/Chromium Framework")
        self.assertEqual(len(paths), 3)

    def test_private_framework_loads_filters_load_paths(self):
        paths = scan.parse_dependents(DEPENDENTS)
        self.assertEqual(scan.private_framework_loads(paths),
                         ["/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight"])

    def test_parse_tbd_symbols_prefixes_objc_classes(self):
        symbols = scan.parse_tbd_symbols(TBD)
        self.assertIn("_CFRelease", symbols)
        self.assertIn("_OBJC_CLASS_$_NSThing", symbols)
        self.assertIn("_OBJC_METACLASS_$_NSThing", symbols)

    def test_private_framework_references_finds_dlopen_literals(self):
        data = b"\0junk\0/System/Library/PrivateFrameworks/login.framework/Versions/A/login\0more"
        self.assertEqual(scan.private_framework_references(data),
                         ["/System/Library/PrivateFrameworks/login.framework/Versions/A/login"])
        self.assertEqual(scan.private_framework_references(b"/System/Library/Frameworks/A"), [])


class ClassificationTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.sdk = scan.load_sdk_index(make_sdk(Path(temp.name)))

    def classify(self, symbol, library="CoreFoundation", allowlist=(), bundle=()):
        return scan.classify_import(symbol, library, self.sdk, set(allowlist), set(bundle))

    def test_public_symbol_is_accepted(self):
        self.assertIsNone(self.classify("_CFRelease"))
        self.assertIsNone(self.classify("_OBJC_CLASS_$_NSThing", "AppKit"))

    def test_symbol_missing_from_sdk_is_flagged(self):
        self.assertEqual(self.classify("_CGSSetWindowAlpha", "CoreGraphics"), "not-in-sdk")

    def test_exported_symbol_without_header_declaration_is_flagged(self):
        self.assertEqual(self.classify("_CFHidden"), "not-in-headers")

    def test_compiler_abi_symbols_are_accepted(self):
        for symbol in ("___stack_chk_fail", "___memcpy_chk", "_open$NOCANCEL",
                       "_OBJC_CLASS_$_NSConstantArray", "__Unwind_Resume"):
            self.assertIsNone(self.classify(symbol, "libSystem"), symbol)

    def test_bundle_internal_libraries_are_accepted(self):
        self.assertIsNone(self.classify("_ChromeMain", "Chromium Framework",
                                        bundle={"Chromium Framework"}))
        self.assertEqual(self.classify("_ChromeMain", "Chromium Framework"), "not-in-sdk")

    def test_allowlist_accepts_a_symbol(self):
        self.assertIsNone(self.classify("_CGSSetWindowAlpha", allowlist={"_CGSSetWindowAlpha"}))

    def test_swift_and_cxx_runtime_symbols_skip_header_check(self):
        sdk = scan.SdkIndex(frozenset({"_$sSS", "__ZNSt3__1"}), frozenset())
        self.assertIsNone(scan.classify_import("_$sSS", "libswiftCore", sdk, set(), set()))
        self.assertIsNone(scan.classify_import("__ZNSt3__1", "libc++", sdk, set(), set()))

    def test_load_allowlist_ignores_comments_and_blank_lines(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "allow.txt"
            path.write_text("# header\n_one  # why\n\n_two\n")
            self.assertEqual(scan.load_allowlist(path), {"_one", "_two"})
        self.assertEqual(scan.load_allowlist(None), set())


class BundleScanTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.sdk = scan.load_sdk_index(make_sdk(self.root))
        self.bundle = self.root / "App.app"
        macos = self.bundle / "Contents/MacOS"
        macos.mkdir(parents=True)
        (macos / "App").write_bytes(bytes.fromhex("cffaedfe") + b"/System/Library/PrivateFrameworks/ViewBridge.framework/x\0")
        (macos / "notes.txt").write_text("not a Mach-O")
        (macos / "link").symlink_to("App")

    def fake_dyld_info(self, mode, binary):
        return IMPORTS if mode == "-imports" else DEPENDENTS

    def test_find_machos_skips_text_files_and_symlinks(self):
        self.assertEqual([p.name for p in scan.find_machos(self.bundle)], ["App"])

    def test_scan_bundle_reports_every_finding_kind(self):
        with mock.patch.object(scan, "run_dyld_info", self.fake_dyld_info):
            binaries, findings = scan.scan_bundle(self.bundle, self.sdk, set())
        self.assertEqual(len(binaries), 1)
        kinds = {(f.kind, f.symbol or f.library) for f in findings}
        self.assertIn(("private-framework",
                       "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight"), kinds)
        self.assertIn(("private-framework-reference",
                       "/System/Library/PrivateFrameworks/ViewBridge.framework/x"), kinds)
        self.assertIn(("not-in-sdk", "_SLSGetDisplayLink"), kinds)

    def test_main_fails_on_findings_and_passes_when_clean(self):
        sdk = str(self.root / "SDK")
        with mock.patch.object(scan, "run_dyld_info", self.fake_dyld_info):
            self.assertEqual(scan.main([str(self.bundle), "--sdk", sdk]), 1)
        clean = lambda mode, binary: "    -imports:\n      0x0000  _CFRelease  (from CoreFoundation)\n"
        (self.bundle / "Contents/MacOS/App").write_bytes(bytes.fromhex("cffaedfe"))
        with mock.patch.object(scan, "run_dyld_info", clean):
            self.assertEqual(scan.main([str(self.bundle), "--sdk", sdk]), 0)

    def test_main_rejects_a_missing_bundle(self):
        self.assertEqual(scan.main([str(self.root / "missing")]), 2)


if __name__ == "__main__":
    unittest.main()
