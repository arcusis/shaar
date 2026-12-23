# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The bridge reports engine failures instead of hiding them (issue #3849)."""

from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[2]
BRIDGE = ROOT / "Sources/ChromiumBridge"
BACKEND = (BRIDGE / "ChromiumShaarBackend.mm").read_text()


def method_body(source, signature):
    # The last match is the implementation; earlier ones are forward declarations or overloads.
    start = source.rindex(signature)
    end = source.index("\n}\n", start)
    return source[start:end]


class MalformedReplyTests(unittest.TestCase):
    def test_private_and_feature_transports_do_not_turn_bad_payloads_into_success(self):
        private = (BRIDGE / "ChromiumShaarPrivateSupport.mm").read_text()
        feature = (BRIDGE / "ChromiumShaarFeatureTransport.inc").read_text()
        self.assertNotIn('@{@"ok": @YES}', private)
        self.assertIn("ShaarPayloadObject(result)", private)
        self.assertIn('@{@"error":', private[private.index("ShaarPayloadObject(result)"):])
        self.assertNotIn(": @{}", feature)
        self.assertIn("ShaarPayloadObject(result)", feature)
        self.assertIn("returned an invalid reply", feature)

    def test_tab_and_profile_submits_share_the_payload_parser(self):
        for signature in ("- (void)submitTabID:(NSString *)tabID operation:(shaar_operation)operation\n            payload:(NSDictionary *)payload\n         completion:",
                          "- (void)submitProfileID:(NSString *)profileID operation:(shaar_operation)operation\n                payload:(NSDictionary *)payload\n             completion:"):
            body = method_body(BACKEND, signature)
            self.assertIn("ShaarPayloadObject(result)", body)
            self.assertNotIn(": @{}", body)


TAB_SUBMIT = "- (void)submitTabID:(NSString *)tabID operation:(shaar_operation)operation\n            payload:(NSDictionary *)payload\n         completion:"
PROFILE_SUBMIT = "- (void)submitProfileID:(NSString *)profileID operation:(shaar_operation)operation\n                payload:(NSDictionary *)payload\n             completion:"
EXTENSION_SUBMIT = "- (BOOL)shaarSubmitExtensionOperation:(shaar_operation)operation\n                           profileID:(NSString *)profileID tabID:(NSString *)tabID\n                  allowsProfileOnly:(BOOL)allowsProfileOnly"
FIRE_AND_FORGET = (
    "- (BOOL)submitTabID:(NSString *)tabID operation:(shaar_operation)operation\n            payload:(NSDictionary *)payload {",
    "- (BOOL)submitWindowID:(NSString *)windowID profileID:(NSString *)profileID\n             operation:(shaar_operation)operation payload:(NSDictionary *)payload {",
)


class NilCompletionTests(unittest.TestCase):
    def test_every_runtime_submit_goes_through_the_one_submit_path(self):
        for signature in (TAB_SUBMIT, PROFILE_SUBMIT, EXTENSION_SUBMIT, *FIRE_AND_FORGET):
            body = method_body(BACKEND, signature)
            self.assertNotRegex(body, r"if \(!completion\) return( YES)?;")
            self.assertIn("[self submitScope:scope window:", body)
            self.assertNotIn("_symbols.submit(", body)
        feature = (BRIDGE / "ChromiumShaarFeatureTransport.inc").read_text()
        self.assertIn("[self submitScope:scope window:window tab:tab", feature)
        self.assertNotIn("_symbols.submit(", feature)
        self.assertNotIn("IgnoreReply", BACKEND)

    def test_a_request_without_a_reply_handler_still_reports_its_failure(self):
        body = method_body(BACKEND, "- (shaar_error_code)submitScope:(shaar_scope)scope window:")
        self.assertIn(": [self unansweredReplyTokenForOperation:operation];", body)
        self.assertIn("ARCShaarRepliesInternal::ShaarReplyCallback, reinterpret_cast<void *>(token)", body)
        rejected = body[body.index("if (status == SHAAR_OK) return SHAAR_OK;"):]
        self.assertIn("ARCShaarRepliesInternal::ShaarReplies().Take(token);", rejected)
        self.assertIn("if (!reply) [self reportUnansweredOperation:operation code:status message:error->message];", rejected)

        token = method_body(BACKEND, "- (uintptr_t)unansweredReplyTokenForOperation:")
        self.assertIn("code:ARCShaarRepliesInternal::ShaarResultCode(result)", token)
        report = method_body(BACKEND, "- (void)reportUnansweredOperation:")
        self.assertIn("if (code == SHAAR_OK) return;", report)
        self.assertIn("os_log_error(ShaarRequestLog()", report)
        self.assertIn("self.onRequestFailure", report)

    def test_private_submits_without_a_completion_report_failures(self):
        private = (BRIDGE / "ChromiumShaarPrivateSupport.mm").read_text()
        self.assertIn(": [runtime unansweredReplyTokenForOperation:operation];", private)
        self.assertIn("if (!completion) [runtime reportUnansweredOperation:operation code:code message:error.message];", private)
        self.assertNotIn("IgnoreReply", private)
        browsing = (BRIDGE / "ChromiumPrivateBrowsing.mm").read_text()
        self.assertNotIn("^(NSDictionary *reply) {}", browsing)

    def test_no_submit_hides_its_failure_behind_an_empty_completion(self):
        # An empty block takes the reply branch, so neither the log nor onRequestFailure fires.
        empty = re.compile(r"completion:\s*\^\((NSString \*json, shaar_error_code code|"
                           r"NSDictionary \*result, NSError \*error|NSDictionary \*reply)\)\s*\{\s*\}")
        for path in BRIDGE.rglob("*"):
            if path.suffix in {".mm", ".inc"}:
                self.assertIsNone(empty.search(path.read_text()), str(path))

    def test_the_failure_callback_is_public(self):
        header = (BRIDGE / "include/ChromiumBridge.h").read_text()
        self.assertIn("(NSInteger operation, NSInteger code)", header)
        self.assertIn("^onRequestFailure)", header)


class EngineCodeTests(unittest.TestCase):
    def test_reply_failures_keep_the_engine_code(self):
        for signature in (TAB_SUBMIT, PROFILE_SUBMIT):
            body = method_body(BACKEND, signature)
            self.assertIn("ShaarResultError(result, @", body)
        feature = (BRIDGE / "ChromiumShaarFeatureTransport.inc").read_text()
        self.assertIn('ShaarResultError(result, @"Shaar feature operation failed.")', feature)
        helper = BACKEND[BACKEND.index("static NSError *ShaarResultError("):]
        helper = helper[:helper.index("\n}\n")]
        self.assertIn("ShaarResultCode(result)", helper)
        self.assertIn("code:code userInfo:info", helper)
        self.assertIn("NSDebugDescriptionErrorKey", helper)

    def test_synchronous_rejections_keep_the_engine_code(self):
        self.assertIn('ShaarStatusError(@"Shaar rejected the tab operation.", status)',
                      method_body(BACKEND, TAB_SUBMIT))
        self.assertIn('ShaarStatusError(@"Shaar rejected the profile operation.", status)',
                      method_body(BACKEND, PROFILE_SUBMIT))

    def test_a_not_ready_feature_reply_reaches_the_download_retry(self):
        # Feature replies keep the engine code, so a SHAAR_NOT_READY reply now retries the
        # download list and folder calls instead of failing at once.
        helper = BACKEND[BACKEND.index("static NSError *ShaarResultError("):]
        helper = helper[:helper.index("\n}\n")]
        self.assertIn('errorWithDomain:@"org.arcusis.shaar.engine" code:code', helper)
        services = (BRIDGE / "ChromiumEngineServices.mm").read_text()
        self.assertIn('[error.domain isEqualToString:@"org.arcusis.shaar.engine"] '
                      "&& error.code == SHAAR_NOT_READY", services)

    def test_one_result_code_reader(self):
        registry = (BRIDGE / "ChromiumShaarReplyRegistry.h").read_text()
        self.assertIn("inline shaar_error_code ShaarResultCode(const shaar_result *result)", registry)
        body = method_body(BACKEND, EXTENSION_SUBMIT)
        self.assertIn("ARCShaarRepliesInternal::ShaarResultCode(result)", body)
        self.assertNotIn("BOOL valid = result &&", body)


class UnroutedCaptureProbeTests(unittest.TestCase):
    def test_platform_prompt_probe_requires_the_reported_refusal(self):
        probe = (ROOT / "Sources/ShaarVerification/PlatformPromptProbe.swift").read_text()
        self.assertIn('"unroutedCancelReported": false', probe)
        self.assertIn("runtime.probeDeliverUnroutedCaptureRequestID(promptID", probe)
        self.assertIn("private static let captureCancelOperation = 1109", probe)
        self.assertIn("private static let notFoundCode = 4", probe)
        self.assertIn("cancels == [expected] && store.sheet == nil", probe)
        self.assertIn("if operation == Self.captureCancelOperation", probe)
        self.assertNotIn("checks[\"unroutedCancelReported\"] = true", probe)
        header = (ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h").read_text()
        self.assertIn("SHAAR_OP_MEDIA_CAPTURE_CANCEL = 1109,", header)
        self.assertIn("SHAAR_NOT_FOUND = 4,", header)

    def test_the_probe_event_names_a_tab_the_runtime_does_not_know(self):
        verification = (ROOT / "Sources/ChromiumBridgeVerification/ChromiumBridgeVerification.mm").read_text()
        body = method_body(verification, "- (BOOL)probeDeliverUnroutedCaptureRequestID:")
        self.assertIn("if (!ProbeCaptureAllowed()", body)
        self.assertIn("NSString *tabID = NSUUID.UUID.UUIDString;", body)
        self.assertIn("[self receiveEvent:&event];", body)


class ExtensionsSyncCodeTests(unittest.TestCase):
    def test_extensions_operation_passes_the_synchronous_code_through(self):
        extensions = (BRIDGE / "ChromiumExtensions.mm").read_text()
        body = method_body(extensions, "- (void)submitExtensionsOperation:(uint32_t)operation")
        self.assertIn("syncCode:&syncCode", body)
        self.assertIn("completion(nil, syncCode == SHAAR_OK ? SHAAR_CHROMIUM_ERROR : syncCode);", body)
        self.assertNotIn("completion(nil, SHAAR_CHROMIUM_ERROR);", body)

    def test_submit_reports_the_engine_status_not_a_blanket_error(self):
        body = method_body(BACKEND, "- (BOOL)shaarSubmitExtensionOperation:(shaar_operation)operation\n                           profileID:(NSString *)profileID tabID:(NSString *)tabID\n                  allowsProfileOnly:(BOOL)allowsProfileOnly")
        self.assertIn("if (syncCode) *syncCode = status;", body)

    def test_the_profile_only_variant_with_a_sync_code_is_declared_for_extensions(self):
        header = (BRIDGE / "ChromiumShaarExtensionsInternal.h").read_text()
        self.assertRegex(header, r"allowsProfileOnly:\(BOOL\)allowsProfileOnly[^;]*syncCode:")


class QuitFailsafeTests(unittest.TestCase):
    def test_failsafe_timer_is_tied_to_its_own_quit_attempt(self):
        body = method_body(BACKEND, "- (void)armQuitFailSafe {")
        self.assertIn("const NSUInteger quitGeneration = ++_shaarQuitGeneration;", body)
        self.assertIn("[weakSelf endQuitIfStalled:quitGeneration]", body)
        timer = method_body(BACKEND, "- (void)endQuitIfStalled:")
        self.assertLess(timer.index("_shaarQuitGeneration != quitGeneration"),
                        timer.index("[self endStalledQuit]"))

    def test_cancelling_a_quit_invalidates_its_timer(self):
        cancelled = BACKEND[BACKEND.index('[kind isEqualToString:@"engine.quitCancelled"]'):]
        self.assertIn("[self stopQuitFailSafe];", cancelled[:200])
        self.assertIn("_shaarQuitGeneration += 1;",
                      method_body(BACKEND, "- (void)stopQuitFailSafe {"))


class ShutdownGuardRemovedTests(unittest.TestCase):
    def test_unused_guard_and_its_always_no_probe_are_gone(self):
        self.assertFalse((BRIDGE / "ChromiumShutdownGuard.h").exists())
        self.assertFalse((BRIDGE / "ChromiumShutdownGuard.mm").exists())
        pattern = re.compile(r"ARCEngineShutdownGuard|probeQuitStoppedEventLoop|quitEventLoopStopped")
        for directory in ("Sources", "scripts", "Tests"):
            for path in (ROOT / directory).rglob("*"):
                if path.suffix in {".mm", ".h", ".swift", ".py"} and path != Path(__file__).resolve():
                    self.assertIsNone(pattern.search(path.read_text()), str(path))


if __name__ == "__main__":
    unittest.main()
