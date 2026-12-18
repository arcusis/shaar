# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import contextlib
import importlib.util
import subprocess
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
    symbols: [ _CFRelease, _CFHidden, _CFShow, _objc_msgSend, _HIS_XPC_GetGlobeKeyAvailability ]
    objc-classes: [ NSThing ]
...
"""

HEADER = """\
void CFRelease(const void *cf);
void CFShow(const void *cf);
@interface NSThing
- (void)setFrame:(NSRect)frame display:(BOOL)flag API_AVAILABLE(macos(10.0));
- (void)performWithHandler:(void (^)(NSError *error))handler;
+ (instancetype)thing;
@property (readonly) NSString *name NS_SWIFT_NAME(title);
@property (nonatomic, getter = isEnabled) BOOL enabled;
@property (copy) void (NS_SWIFT_SENDABLE ^cancellationHandler)(void);
@property (nullable, copy) NSURL *URL;
@end
"""

PRIVATE_HEADER = """\
void CFSecretFunction(void);
@interface NSThing (Secret)
- (void)secretSelector;
@end
"""

# Real tool output from the Shaar 1.0 (9) Mac App Store bundle, trimmed to a
# few entries per section; lines are verbatim. Captured with
# `xcrun llvm-objdump --macho --arch=all --objc-meta-data` and `xcrun dyld_info
# -objc|-dlsyms|-exports|-segments` from Xcode 27.3 on `Chromium Framework`,
# `libvk_swiftshader.dylib` (complete, not trimmed) and `ArcusisBrowser`.
FIXTURES = Path(__file__).resolve().parent / "fixtures"


def fixture(name: str) -> str:
    return (FIXTURES / name).read_text()


FRAMEWORK_OBJDUMP = fixture("chromium-framework-objc-meta-data.txt")
FRAMEWORK_OBJC = fixture("chromium-framework-objc.txt")
FRAMEWORK_DLSYMS = fixture("chromium-framework-dlsyms.txt")
FRAMEWORK_EXPORTS = fixture("chromium-framework-exports.txt")
APP_OBJDUMP = fixture("arcusis-browser-objc-meta-data.txt")
APP_OBJC = fixture("arcusis-browser-objc.txt")
SWIFTSHADER_OBJDUMP = fixture("swiftshader-objc-meta-data.txt")
SWIFTSHADER_SEGMENTS = fixture("swiftshader-segments.txt")
FRAMEWORK_REFERENCES = [
    "init", "requestUserPermissionForScreenCapture", "drawInCGLContext:pixelFormat:forLayerTime:displayTime:",
    "dealloc", "onVideoError:", "initWithDomain:user:byHost:containerPath:containingPreferences:",
    "copyValueForKey:", "localizedStandardCompare:", "initWithContentRect:styleMask:backing:defer:",
    "noop:", "_lockMenuPosition", "_zoomFill:", "setContentsChanged", "liveResizeEdges", "stdString",
]
SWIFTSHADER_REFERENCES = [
    "bounds", "class", "contentsScale", "device", "drawableSize", "isKindOfClass:", "isMainThread",
    "layer", "nextDrawable", "present", "replaceRegion:mipmapLevel:withBytes:bytesPerRow:",
    "setDevice:", "setDrawableSize:", "setFramebufferOnly:", "texture",
]


def segments_with_selrefs(count: int) -> str:
    """The `__objc_selrefs` row of real `dyld_info -segments` output, sized for `count` slots."""
    return SWIFTSHADER_SEGMENTS.replace("__objc_selrefs      120", f"__objc_selrefs      {count * 8}")


def make_sdk(root: Path) -> Path:
    sdk = root / "SDK"
    framework = sdk / "System/Library/Frameworks/CoreFoundation.framework"
    framework.mkdir(parents=True)
    (framework / "CoreFoundation.tbd").write_text(TBD)
    (framework / "Headers").mkdir()
    (framework / "Headers/CoreFoundation.h").write_text(HEADER)
    private = framework / "Versions/A/PrivateHeaders"
    private.mkdir(parents=True)
    (private / "Secret.h").write_text(PRIVATE_HEADER)
    (framework / "PrivateHeaders").symlink_to("Versions/A/PrivateHeaders")
    (framework / "Modules").mkdir()
    (framework / "Modules/module.private.modulemap").write_text(
        "framework module CoreFoundation_Private { header \"CFSecretFunction.h\" }\n")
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


class SelectorParsingTests(unittest.TestCase):
    def test_header_selectors_read_methods_and_properties(self):
        self.assertEqual(scan.header_selectors(HEADER), {
            "setFrame:display:", "performWithHandler:", "thing",
            "name", "setName:", "isEnabled", "setEnabled:",
            "cancellationHandler", "setCancellationHandler:", "URL", "setURL:",
        })

    def test_header_selectors_ignore_c_functions(self):
        self.assertEqual(scan.header_selectors("int f(int x);\nstatic inline void g(void) {}\n"), set())

    def test_parse_objc_metadata_reads_real_llvm_objdump_output(self):
        references, protocol_methods = scan.parse_objc_metadata(FRAMEWORK_OBJDUMP)
        self.assertEqual(references, FRAMEWORK_REFERENCES)
        self.assertEqual(protocol_methods, {
            "commandDispatchParent", "setCommandHandler:", "commandDispatcher",
            "defaultPerformKeyEquivalent:", "defaultValidateUserInterfaceItem:", "commandDispatch:",
            "commandDispatchUsingKeyModifiers:", "addNativeEventProcessorObserver:",
            "removeNativeEventProcessorObserver:",
        })

    def test_parse_objc_metadata_skips_relative_method_lists(self):
        references, protocol_methods = scan.parse_objc_metadata(APP_OBJDUMP)
        self.assertEqual(references, ["dealloc", "compare:", "commandDispatcher"])
        self.assertEqual(protocol_methods, set())

    def test_selector_reference_slots_match_the_parsed_references(self):
        references, _ = scan.parse_objc_metadata(SWIFTSHADER_OBJDUMP)
        self.assertEqual(references, SWIFTSHADER_REFERENCES)
        self.assertEqual(scan.selector_reference_slots(SWIFTSHADER_SEGMENTS), len(SWIFTSHADER_REFERENCES))

    def test_parse_dyld_objc_reads_classes_categories_and_root_classes(self):
        containers = {(c.owner, c.category): c for c in scan.parse_dyld_objc(FRAMEWORK_OBJC)}
        window = containers[("NativeWidgetMacNSWindow", None)]
        self.assertEqual(window.superclass, "NSWindow")
        self.assertEqual(window.selectors, {
            "initWithContentRect:styleMask:backing:defer:", "isHeadless", "setIsHeadless:",
            "_usesCustomDrawing", "_canMiniaturize",
        })
        self.assertIsNone(containers[("CrZombie", None)].superclass)
        self.assertEqual(containers[("CrFatZombie", None)].superclass, "CrZombie")
        self.assertEqual(containers[("NSString", "StdString")].selectors,
                         {"stdString", "stdStringForString:", "stringForStdString:"})
        self.assertIsNone(containers[("NSString", "StdString")].superclass)
        self.assertNotIn("CommandDispatchingWindow", {owner for owner, _ in containers})

    def test_parse_dyld_objc_reads_swift_classes(self):
        [view] = scan.parse_dyld_objc(APP_OBJC)
        self.assertEqual(view.owner, "_TtC14ArcusisBrowser25ChromiumPageContainerView")
        self.assertEqual(view.superclass, "NSView")
        self.assertEqual(view.selectors, {"dealloc", "acceptsFirstMouse:", "viewDidMoveToWindow"})

    def test_parse_dlsyms_skips_unknown_names(self):
        dlsyms = scan.parse_dlsyms(FRAMEWORK_DLSYMS)
        self.assertIn("HIS_XPC_GetGlobeKeyAvailability", dlsyms)
        self.assertIn("_ZNSs4_Rep20_S_empty_rep_storageE", dlsyms)
        self.assertEqual(len(dlsyms), 13)
        self.assertFalse(any(name.startswith("<") for name in dlsyms))

    def test_parse_exports_reads_symbols(self):
        self.assertEqual(scan.parse_exports(FRAMEWORK_EXPORTS),
                         {"_ChromeAppModeStart_v8", "_ChromeWebAppShortcutCopierMain", "_ChromeMain"})


class SdkHeaderTests(unittest.TestCase):
    def test_private_headers_and_private_module_maps_are_skipped(self):
        with tempfile.TemporaryDirectory() as temp:
            identifiers, selectors = scan.scan_sdk_headers(make_sdk(Path(temp)))
        self.assertIn("CFRelease", identifiers)
        self.assertIn("setFrame:display:", selectors)
        self.assertNotIn("CFSecretFunction", identifiers)
        self.assertNotIn("CoreFoundation_Private", identifiers)
        self.assertNotIn("secretSelector", selectors)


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

    def test_allowlist_accepts_an_import_only_with_the_import_kind(self):
        self.assertIsNone(self.classify("_CGSSetWindowAlpha", allowlist={"import:_CGSSetWindowAlpha"}))
        self.assertEqual(self.classify("_CGSSetWindowAlpha", allowlist={"dlsym:_CGSSetWindowAlpha"}),
                         "not-in-sdk")

    def test_swift_and_cxx_runtime_symbols_skip_header_check(self):
        sdk = scan.SdkIndex(frozenset({"_$sSS", "__ZNSt3__1"}), frozenset())
        self.assertIsNone(scan.classify_import("_$sSS", "libswiftCore", sdk, set(), set()))
        self.assertIsNone(scan.classify_import("__ZNSt3__1", "libc++", sdk, set(), set()))

    def classify_selector(self, selector, allowlist=(), bundle=()):
        return scan.classify_selector(selector, self.sdk, set(allowlist), frozenset(bundle))

    def test_public_and_compiler_selectors_are_accepted(self):
        for selector in ("setFrame:display:", "isEnabled", "setCancellationHandler:", ".cxx_destruct",
                         "__swift_objectForKeyedSubscript:"):
            self.assertIsNone(self.classify_selector(selector), selector)

    def test_underscore_selector_is_private_even_when_the_bundle_defines_it(self):
        self.assertEqual(self.classify_selector("_usesCustomDrawing", bundle={"_usesCustomDrawing"}),
                         "private-selector")

    def test_undeclared_selector_is_accepted_only_when_the_bundle_defines_it(self):
        self.assertEqual(self.classify_selector("hasKeyAppearance"), "undeclared-selector")
        self.assertIsNone(self.classify_selector("appDidLaunch:", bundle={"appDidLaunch:"}))

    def test_allowlist_accepts_a_selector_only_with_the_selector_kind(self):
        self.assertIsNone(self.classify_selector("_zoomFill:", allowlist={"selector:_zoomFill:"}))
        self.assertEqual(self.classify_selector("_zoomFill:", allowlist={"override:NSWindow _zoomFill:"}),
                         "private-selector")

    def test_dlsym_names_are_checked_like_imports(self):
        classify = lambda name, allowlist=(), exports=(): scan.classify_dlsym(
            name, self.sdk, frozenset(allowlist), frozenset(exports))
        self.assertIsNone(classify("CFRelease"))
        self.assertIsNone(classify("app_entry_point", exports={"_app_entry_point"}))
        self.assertIsNone(classify("TF_AcquireFlexDelegate", allowlist={"dlsym:TF_AcquireFlexDelegate"}))
        self.assertEqual(classify("TF_AcquireFlexDelegate", allowlist={"selector:TF_AcquireFlexDelegate",
                                                                       "import:_TF_AcquireFlexDelegate"}),
                         "not-in-sdk")
        self.assertEqual(classify("HIS_XPC_GetGlobeKeyAvailability"), "not-in-headers")

    def test_load_allowlist_reads_scoped_entries(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "allow.txt"
            path.write_text("# header\nselector:noop:  # why\n\ndlsym:TF_AcquireFlexDelegate\n"
                            "override:NSWindow   _canMiniaturize\nimport:_CGSSetWindowAlpha\n")
            self.assertEqual(scan.load_allowlist(path), {
                "selector:noop:", "dlsym:TF_AcquireFlexDelegate", "override:NSWindow _canMiniaturize",
                "import:_CGSSetWindowAlpha",
            })
        self.assertEqual(scan.load_allowlist(None), frozenset())

    def test_load_allowlist_rejects_entries_without_a_kind(self):
        for entry in ("_zoomFill:", "noop:", "symbol:_CFHidden", "selector:"):
            with tempfile.TemporaryDirectory() as temp, self.subTest(entry=entry):
                path = Path(temp) / "allow.txt"
                path.write_text(f"# header\n{entry}\n")
                with self.assertRaisesRegex(scan.ScanError, r"allow\.txt:2: .*kind prefix"):
                    scan.load_allowlist(path)

    def test_repository_allowlist_entries_are_scoped(self):
        path = SCRIPT.parents[1] / "ThirdParty/ChromiumEngine/mas-private-api-allowlist.txt"
        kinds = {entry.split(":", 1)[0] for entry in scan.load_allowlist(path)}
        self.assertEqual(kinds, {"selector", "dlsym", "override", "category"})

    def test_repository_allowlist_omits_names_patch_0185_removes(self):
        # The App Store engine compiles these out (#3825); finding one again must fail the package.
        removed = {
            "selector:setContentsChanged", "selector:addCommitHandler:forPhase:",
            "selector:_setExpirationDate:", "selector:liveResizeEdges", "selector:revealAmount",
            "selector:speakString:", "selector:platformKeyCredentialAssertionOptions",
            "selector:platformKeyCredentialCreationOptions",
            "selector:setPlatformKeyCredentialAssertionOptions:",
            "selector:setShouldRequireResidentKey:", "selector:setSupportedAlgorithmIdentifiers:",
            "selector:_requestContextWithRequests:error:", "selector:_hitTestForEvent:",
            "override:ASAuthorizationController _requestContextWithRequests:error:",
            "dlsym:HIS_XPC_GetGlobeKeyAvailability",
        }
        path = SCRIPT.parents[1] / "ThirdParty/ChromiumEngine/mas-private-api-allowlist.txt"
        self.assertEqual(scan.load_allowlist(path) & removed, set())


class DefinitionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.sdk = scan.load_sdk_index(make_sdk(Path(temp.name)))
        self.containers = scan.parse_dyld_objc(FRAMEWORK_OBJC) + scan.parse_dyld_objc(APP_OBJC)
        self.classes = scan.bundle_classes(self.containers)

    def definitions(self, allowlist=()):
        findings = scan.scan_definitions("Framework", self.containers, self.sdk, frozenset(allowlist),
                                         self.classes)
        return {(f.kind, f.library, f.symbol) for f in findings}

    def test_sdk_ancestor_follows_bundle_superclasses(self):
        self.assertEqual(scan.sdk_ancestor("NativeWidgetMacNSWindow", self.classes), "NSWindow")
        self.assertIsNone(scan.sdk_ancestor("CrFatZombie", self.classes))
        self.assertEqual(scan.sdk_ancestor("NSString", self.classes), "NSString")

    def test_categories_on_sdk_classes_and_private_overrides_are_flagged(self):
        self.assertEqual(self.definitions(), {
            ("private-override", "NSWindow", "_usesCustomDrawing"),
            ("private-override", "NSWindow", "_canMiniaturize"),
            ("sdk-category-method", "NSWindow", "isOccluded"),
            ("sdk-category-method", "NSWindow", "setOccluded:"),
            ("sdk-category-method", "NSWindow", "_addWebContentsViewCocoasFromView:toArray:haltAfterFirst:"),
            ("sdk-category-method", "NSWindow", "webContentsViewCocoa"),
            ("sdk-category-method", "NSWindow", "containsWebContentsViewCocoa"),
            ("sdk-category-method", "NSString", "stdString"),
            ("sdk-category-method", "NSString", "stdStringForString:"),
            ("sdk-category-method", "NSString", "stringForStdString:"),
        })

    def test_category_methods_that_the_sdk_declares_are_accepted(self):
        containers = [scan.ObjcContainer("NSThing", "Extras", None, frozenset({"setFrame:display:"}))]
        self.assertEqual(scan.scan_definitions("Framework", containers, self.sdk, frozenset(), {}), [])

    def test_allowlist_accepts_definitions_by_sdk_class(self):
        allowlist = {"override:NSWindow _usesCustomDrawing", "category:NSString stdString",
                     "selector:_canMiniaturize", "category:NSWindow _canMiniaturize"}
        findings = self.definitions(allowlist)
        self.assertNotIn(("private-override", "NSWindow", "_usesCustomDrawing"), findings)
        self.assertNotIn(("sdk-category-method", "NSString", "stdString"), findings)
        self.assertIn(("private-override", "NSWindow", "_canMiniaturize"), findings)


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
        outputs = {"-imports": IMPORTS, "-linked_dylibs": DEPENDENTS, "-objc": FRAMEWORK_OBJC,
                   "-dlsyms": FRAMEWORK_DLSYMS, "-exports": FRAMEWORK_EXPORTS,
                   "-segments": segments_with_selrefs(len(FRAMEWORK_REFERENCES))}
        return outputs[mode]

    def fake_tools(self, dyld_info=None, objc_metadata=FRAMEWORK_OBJDUMP):
        stack = contextlib.ExitStack()
        stack.enter_context(mock.patch.object(scan, "run_dyld_info", dyld_info or self.fake_dyld_info))
        stack.enter_context(mock.patch.object(scan, "run_objc_metadata_dump", lambda binary: objc_metadata))
        stack.enter_context(mock.patch.object(scan, "check_tools", lambda: None))
        return stack

    def test_find_machos_skips_text_files_and_symlinks(self):
        self.assertEqual([p.name for p in scan.find_machos(self.bundle)], ["App"])

    def test_scan_bundle_reports_every_finding_kind(self):
        with self.fake_tools():
            binaries, findings = scan.scan_bundle(self.bundle, self.sdk, frozenset())
        self.assertEqual(len(binaries), 1)
        kinds = {(f.kind, f.symbol or f.library) for f in findings}
        self.assertIn(("private-framework",
                       "/System/Library/PrivateFrameworks/SkyLight.framework/Versions/A/SkyLight"), kinds)
        self.assertIn(("private-framework-reference",
                       "/System/Library/PrivateFrameworks/ViewBridge.framework/x"), kinds)
        self.assertIn(("not-in-sdk", "_SLSGetDisplayLink"), kinds)
        self.assertIn(("private-selector", "_zoomFill:"), kinds)
        self.assertIn(("undeclared-selector", "setContentsChanged"), kinds)
        self.assertIn(("not-in-headers", "HIS_XPC_GetGlobeKeyAvailability"), kinds)
        self.assertIn(("private-override", "_canMiniaturize"), kinds)
        self.assertIn(("sdk-category-method", "isOccluded"), kinds)
        # Defined by a bundle class, a bundle category or a bundle protocol.
        accepted = {"initWithContentRect:styleMask:backing:defer:", "stdString", "commandDispatcher",
                    "CFRelease", "NSFontWeightBold"}
        self.assertFalse(accepted & {symbol for kind, symbol in kinds if kind.endswith("selector")})

    def test_scan_fails_when_the_parse_misses_selector_references(self):
        otool_style = FRAMEWORK_OBJDUMP.replace("     0xe0dbf05 init\n", "     0xe0dbf05\n")
        no_references = FRAMEWORK_OBJDUMP.split("Contents of (__DATA,__objc_selrefs) section")[0]
        for output in (otool_style, no_references):
            with self.fake_tools(objc_metadata=output), self.subTest(length=len(output)):
                with self.assertRaisesRegex(scan.ScanError, r"__objc_selrefs holds 15 selector references"):
                    scan.scan_bundle(self.bundle, self.sdk, frozenset())

    def test_main_fails_on_findings_and_passes_with_an_allowlist(self):
        sdk = str(self.root / "SDK")
        with self.fake_tools():
            self.assertEqual(scan.main([str(self.bundle), "--sdk", sdk]), 1)
        clean = lambda mode, binary: {
            "-imports": "    -imports:\n      0x0000  _CFRelease  (from CoreFoundation)\n",
            "-segments": SWIFTSHADER_SEGMENTS,
        }.get(mode, "")
        (self.bundle / "Contents/MacOS/App").write_bytes(bytes.fromhex("cffaedfe"))
        allowlist = self.root / "allow.txt"
        allowlist.write_text("".join(f"selector:{name}  # reviewed\n" for name in SWIFTSHADER_REFERENCES))
        with self.fake_tools(clean, SWIFTSHADER_OBJDUMP):
            self.assertEqual(scan.main([str(self.bundle), "--sdk", sdk]), 1)
            self.assertEqual(scan.main([str(self.bundle), "--sdk", sdk, "--allowlist", str(allowlist)]), 0)

    def test_main_reports_an_unscoped_allowlist_entry(self):
        allowlist = self.root / "allow.txt"
        allowlist.write_text("_zoomFill:\n")
        with self.fake_tools():
            self.assertEqual(scan.main([str(self.bundle), "--sdk", str(self.root / "SDK"),
                                        "--allowlist", str(allowlist)]), 2)

    def test_main_rejects_a_missing_bundle(self):
        self.assertEqual(scan.main([str(self.root / "missing")]), 2)


class ToolCheckTests(unittest.TestCase):
    DYLD_USAGE = "Usage: dyld_info <options>* <mach-o file>+\n" + "".join(
        f"\t{mode:<28}print something\n" for mode in scan.DYLD_INFO_MODES)
    OBJDUMP_HELP = "  --objc-meta-data       Print the Objective-C runtime meta data\n"

    def fake_run_tool(self, dyld_usage, objdump_help=OBJDUMP_HELP):
        def run(command):
            text = dyld_usage if command[1] == "dyld_info" else objdump_help
            return subprocess.CompletedProcess(command, 1, stdout=text, stderr="")
        return mock.patch.object(scan, "run_tool", run)

    def test_supported_modes_pass(self):
        with self.fake_run_tool(self.DYLD_USAGE):
            scan.check_tools()

    def test_missing_dyld_info_mode_names_the_mode(self):
        usage = self.DYLD_USAGE.replace("-dlsyms", "-dylibs")
        with self.fake_run_tool(usage), self.assertRaisesRegex(scan.ScanError, r"does not support -dlsyms;"):
            scan.check_tools()

    def test_missing_objc_meta_data_option_is_reported(self):
        with self.fake_run_tool(self.DYLD_USAGE, "  --macho\n"), \
                self.assertRaisesRegex(scan.ScanError, "llvm-objdump does not support --objc-meta-data"):
            scan.check_tools()

    def test_main_returns_2_when_a_tool_is_missing(self):
        with tempfile.TemporaryDirectory() as temp, self.fake_run_tool(""):
            self.assertEqual(scan.main([temp, "--sdk", temp]), 2)


if __name__ == "__main__":
    unittest.main()
