# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Show pages opened in a private window as private tabs and close all pages when closing a browser window."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
ENGINE = ROOT / "ThirdParty/ChromiumEngine"
LAYER = ENGINE / "layer/chrome/browser/shaar"
MANIFEST = ENGINE / "source-build.json"
OPTIONAL_SYMBOLS = ENGINE / "abi-optional-symbols.json"
HEADER = LAYER / "public/shaar_engine.h"
EXPORTS = LAYER / "shaar_engine.exports"
WINDOWS_TABS_H = LAYER / "windows_tabs/shaar_windows_tabs.h"
WINDOWS_TABS_CC = LAYER / "windows_tabs/shaar_windows_tabs.cc"
LIFECYCLE_CC = LAYER / "windows_tabs/shaar_windows_tabs_lifecycle.cc"
UNITTEST_CC = LAYER / "windows_tabs/shaar_windows_tabs_handlers_unittest.cc"
PRIVATE_SESSIONS_CC = LAYER / "private_sessions/shaar_private_sessions.cc"
BRIDGE_VERIFICATION_H = ROOT / "Sources/ChromiumBridgeVerification/include/ChromiumBridgeVerification.h"
BRIDGE_VERIFICATION_MM = ROOT / "Sources/ChromiumBridgeVerification/ChromiumBridgeVerification.mm"
PRIVATE_WINDOW_PROBE = ROOT / "Sources/ShaarVerification/PrivateWindowProbe.swift"
PRIVATE_RUNTIME_AUDIT_TESTS = ROOT / "Tests/ShaarVerificationTests/PrivateWindowRuntimeAuditTests.swift"

AUDIT_KEYS = (
    "schemaVersion",
    "hasPrimaryOTR",
    "otrProfileCount",
    "otrBrowserCount",
    "otrTabStripWebContentsCount",
    "otrWebContentsCount",
    "otrRenderProcessHostCount",
    "otrLiveRendererProcessCount",
)


def function_body(source: str, signature: str) -> str:
    start = source.index(signature)
    depth = 0
    started = False
    for index in range(start, len(source)):
        ch = source[index]
        if ch == "{":
            depth += 1
            started = True
        elif ch == "}":
            depth -= 1
            if started and depth == 0:
                return source[start:index + 1]
    raise AssertionError(f"Unclosed function body for {signature}")


class PrivateWindowTabsLayerTests(unittest.TestCase):
    def test_private_and_regular_engine_created_tabs_adopt_or_close(self):
        lifecycle = LIFECYCLE_CC.read_text(encoding="utf-8")
        adopt_engine = function_body(
            lifecycle,
            "void AdoptEngineCreatedTab(Browser* browser, content::WebContents* contents) {",
        )
        self.assertIn("window->kind == SHAAR_WINDOW_PRIVATE", adopt_engine)
        self.assertIn("state->browser != browser", adopt_engine)
        self.assertIn("DecideEngineCreatedTabAction(", adopt_engine)
        self.assertIn("PostCloseWebContents(contents);", adopt_engine)
        self.assertIn("DetachAndRetireTabSilently(raw);", adopt_engine)
        self.assertIn("CloseUnclaimedAdoptedTab", adopt_engine)
        self.assertEqual(adopt_engine.count("EmitEventWithAfterDelivery("), 2)
        self.assertNotIn("shaar::EmitEvent(", adopt_engine)
        self.assertIn("CanAdoptRegularEngineCreatedTab(", adopt_engine)
        self.assertIn("FindProfileByID(", adopt_engine)
        self.assertIn('if (has_opener)\n      payload.Set("openerTabID", opener_tab_id);', adopt_engine)
        self.assertIn('payload.Set("kind", "opened")', adopt_engine)
        self.assertTrue(
            adopt_engine.rstrip().endswith("PostCloseWebContents(contents);\n}"),
            "AdoptEngineCreatedTab must post closing any page that does not match a window",
        )

    def test_page_adoption_adopts_chromium_approved_popups_and_enforces_url_policy(self):
        lifecycle = LIFECYCLE_CC.read_text(encoding="utf-8")
        adopt_page = function_body(lifecycle, "bool AdoptPageWebContents(")
        self.assertNotIn("if (!user_gesture", adopt_page)
        self.assertIn("IsAllowedPrivateAdoptionURL(target_url)", adopt_page)
        self.assertIn("DecidePageAdoptionAction(", adopt_page)
        self.assertIn("DetachAndRetireTabSilently(adopted);", adopt_page)
        self.assertIn("CloseWebContentsNow(raw_contents);", adopt_page)
        self.assertIn("CloseUnclaimedAdoptedTab", adopt_page)
        self.assertIn("EmitEventWithAfterDelivery(", adopt_page)
        self.assertNotIn("shaar::EmitEvent(", adopt_page)

        tabs_cc = WINDOWS_TABS_CC.read_text(encoding="utf-8")
        decide_page = function_body(tabs_cc, "TabAdoptionAction DecidePageAdoptionAction(")
        self.assertNotIn("!user_gesture", decide_page)

        url_check = function_body(tabs_cc, "bool IsAllowedPrivateAdoptionURL(const GURL& url) {")
        self.assertIn("url.is_empty()", url_check)
        self.assertIn("c <= 0x20 || c == 0x7f", url_check)
        self.assertIn("SchemeIsHTTPOrHTTPS()", url_check)
        self.assertIn("url.SchemeIs(url::kBlobScheme)", url_check)
        self.assertIn("GURL inner(url.GetContentPiece())", url_check)
        self.assertIn("!inner.has_username()", url_check)
        self.assertIn("!inner.has_password()", url_check)
        self.assertIn("inner.path().front() == '/'", url_check)
        self.assertIn('"about:blank"', url_check)
        self.assertNotIn("SchemeIsFile", url_check)
        self.assertNotIn("data:", url_check)

    def test_tab_find_validates_private_session_and_marks_host_claim(self):
        lifecycle = LIFECYCLE_CC.read_text(encoding="utf-8")
        tab_find = function_body(lifecycle, "shaar_error_code shaar_tab_find(")
        self.assertIn("SHAAR_WINDOW_PRIVATE", tab_find)
        self.assertIn("tab->private_session != owner->private_session", tab_find)
        self.assertIn("tab->session_id != owner->session_id", tab_find)
        self.assertIn("private_sessions->Resolve(", tab_find)
        self.assertIn("tab->claimed_by_host = true;", tab_find)

    def test_window_close_and_tab_destroy_close_entire_tab_strip_before_otr_retire(self):
        lifecycle = LIFECYCLE_CC.read_text(encoding="utf-8")
        destroyed = function_body(lifecycle, "void WebContentsDestroyed() override {")
        self.assertIn("ShouldRetireBrowserOnTabDestroy(", destroyed)
        self.assertIn("TabStripWillBeEmptyAfterDestroy(", destroyed)

        window_close = function_body(lifecycle, "shaar_error_code shaar_window_close(")
        self.assertIn("CloseBrowser(browser);", window_close)
        close = function_body(lifecycle, "void CloseBrowser(Browser* browser) {")
        self.assertLess(close.index("model->CloseAllTabs();"), close.index("native_window->Close();"))

        tabs_cc = WINDOWS_TABS_CC.read_text(encoding="utf-8")
        begin_close = function_body(tabs_cc, "bool BrowserTabRegistryImpl::BeginWindowClose(")
        self.assertIn("state->draining_browsers", begin_close)

        private_sessions = PRIVATE_SESSIONS_CC.read_text(encoding="utf-8")
        retire = function_body(private_sessions, "void PrivateSessionRegistry::MaybeRetire(")
        self.assertIn("session->open_handles != 0", retire)
        self.assertIn("session->children != 0", retire)
        self.assertIn("HasLiveOTRBrowserOrWebContents(otr)", retire)

    def test_private_runtime_audit_is_numeric_only_gated_and_exported(self):
        header = HEADER.read_text(encoding="utf-8")
        exports = EXPORTS.read_text(encoding="utf-8").split()
        optional = json.loads(OPTIONAL_SYMBOLS.read_text(encoding="utf-8"))
        lifecycle = LIFECYCLE_CC.read_text(encoding="utf-8")
        tabs_cc = WINDOWS_TABS_CC.read_text(encoding="utf-8")

        self.assertIn("shaar_test_private_runtime_audit(", header)
        self.assertIn("_shaar_test_private_runtime_audit", exports)
        self.assertEqual(
            optional["symbols"]["shaar_test_private_runtime_audit"],
            "engine-157.0.8103.51-shaar.70",
        )

        audit_fn = function_body(lifecycle, "shaar_error_code shaar_test_private_runtime_audit(")
        self.assertIn("EngineAcceptsProbe(engine, error)", audit_fn)
        self.assertIn("FormatPrivateRuntimeAuditJSON(snapshot)", audit_fn)

        probe_gate = function_body(lifecycle, "shaar_error_code EngineAcceptsProbe(")
        self.assertIn("TestingEnabled()", probe_gate)
        self.assertIn("MarkedProbeRoot(engine)", probe_gate)

        marked_root = function_body(lifecycle, "bool MarkedProbeRoot(")
        self.assertIn('"arcusis-engine-probe-"', marked_root)
        self.assertIn('".arcusis-probe"', marked_root)
        self.assertIn('"arcusis-engine-probe-v1\\n"', marked_root)
        self.assertIn('"SHAAR_ENGINE_TESTING"', lifecycle)

        formatter = function_body(tabs_cc, "std::string FormatPrivateRuntimeAuditJSON(")
        found_keys = re.findall(r'\\"([A-Za-z0-9_]+)\\":', formatter)
        self.assertEqual(tuple(found_keys), AUDIT_KEYS)
        for forbidden in ("url", "title", "origin", "path"):
            self.assertNotIn(forbidden, formatter.lower())

    def test_verification_bridge_and_probe_wire_private_runtime_audit_via_dlsym(self):
        bridge_h = BRIDGE_VERIFICATION_H.read_text(encoding="utf-8")
        bridge_mm = BRIDGE_VERIFICATION_MM.read_text(encoding="utf-8")
        probe_swift = PRIVATE_WINDOW_PROBE.read_text(encoding="utf-8")
        audit_tests = PRIVATE_RUNTIME_AUDIT_TESTS.read_text(encoding="utf-8")

        self.assertIn("- (nullable NSDictionary<NSString *, id> *)probePrivateRuntimeAudit;", bridge_h)
        self.assertIn("- (uint32_t)probeEngineABIMinor;", bridge_h)
        self.assertIn('dlsym(library, "shaar_test_private_runtime_audit")', bridge_mm)
        self.assertIn('dlsym(library, "shaar_abi_minor")', bridge_mm)
        self.assertIn("runtime.probePrivateRuntimeAudit()", probe_swift)
        self.assertIn("runtime.probeEngineABIMinor()", probe_swift)
        self.assertIn("privateRuntimeAuditRequiredABIMinor: UInt32 = 29", probe_swift)
        self.assertIn("waitForPrivateRuntimeAuditCleared()", probe_swift)
        for key in AUDIT_KEYS[1:]:
            self.assertIn(f'"{key}"', probe_swift)
        self.assertIn("missingAuditFailsOnABI29AndHigher", audit_tests)
        self.assertIn("missingAuditSkipsCleanlyBelowABI29", audit_tests)

    def test_layer_unit_tests_cover_private_adoption_and_close_orders(self):
        tests = UNITTEST_CC.read_text(encoding="utf-8")
        for test_name in (
            "PrivateWindowAdoptsWebAddressesInForegroundAndBackground",
            "PrivateWindowClosesFileAndDataURLs",
            "PopupsApprovedByChromiumWithoutGestureAreAdopted",
            "OpenerWrittenAboutBlankPagesAreAdoptedInRegularAndPrivateWindows",
            "PrivateWindowAdoptsHttpAndHttpsOriginBlobURLsAndRejectsOthers",
            "FailedAdoptionClosesPageImmediately",
            "TabDestroyKeepsBrowserBoundUntilTabStripIsEmpty",
            "ClosingAllTrackedTabsThenClosingWindowWaitsForBrowserClose",
            "ClosingOnePrivateWindowKeepsSecondOpenAndLastCloseClearsAll",
            "PrivateRuntimeAuditFormatsNumericPayloadAndEnforcesGate",
            "QueuedOpenedEventDefersUnclaimedCloseAcrossNestedRunLoopWhenClaimed",
            "QueuedOpenedEventClosesUnclaimedTabOnlyAfterDelivery",
            "EmitEventWithAfterDeliveryDropsHookOnQueueFullAndEngineRelease",
            "EmptyRegularWindowWithKnownProfileAdoptsWithoutOpener",
        ):
            self.assertIn(test_name, tests)

    def test_source_build_manifest_digests_match_layer_files(self):
        manifest = json.loads(MANIFEST.read_text(encoding="utf-8"))
        layer = manifest["layer"]
        files = layer["files"]
        for relative in (
            "chrome/browser/shaar/public/shaar_engine.h",
            "chrome/browser/shaar/shaar_engine.exports",
            "chrome/browser/shaar/engine/shaar_engine_context.h",
            "chrome/browser/shaar/engine/shaar_event_bridge.h",
            "chrome/browser/shaar/engine/shaar_event_bridge.cc",
            "chrome/browser/shaar/profiles/shaar_profiles.cc",
            "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h",
            "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.cc",
            "chrome/browser/shaar/windows_tabs/shaar_windows_tabs_lifecycle.cc",
            "chrome/browser/shaar/windows_tabs/shaar_windows_tabs_handlers_unittest.cc",
            "chrome/browser/shaar/private_sessions/shaar_private_sessions.cc",
        ):
            actual = hashlib.sha256((ENGINE / "layer" / relative).read_bytes()).hexdigest()
            self.assertEqual(files[relative], actual, f"digest mismatch for {relative}")
        digest = hashlib.sha256("".join(
            f"{name}\0{value}\n" for name, value in sorted(files.items())
        ).encode()).hexdigest()
        self.assertEqual(layer["sha256"], digest)


if __name__ == "__main__":
    unittest.main()
