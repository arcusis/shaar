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


class NilCompletionTests(unittest.TestCase):
    def test_submits_without_a_completion_still_reach_the_engine(self):
        signatures = (
            "- (void)submitTabID:(NSString *)tabID operation:(shaar_operation)operation\n            payload:(NSDictionary *)payload\n         completion:",
            "- (void)submitProfileID:(NSString *)profileID operation:(shaar_operation)operation\n                payload:(NSDictionary *)payload\n             completion:",
            "- (BOOL)shaarSubmitExtensionOperation:(shaar_operation)operation\n                           profileID:(NSString *)profileID tabID:(NSString *)tabID\n                  allowsProfileOnly:(BOOL)allowsProfileOnly",
        )
        for signature in signatures:
            body = method_body(BACKEND, signature)
            self.assertNotRegex(body, r"if \(!completion\) return( YES)?;")
            self.assertIn("completion ? ARCShaarRepliesInternal::ShaarReplyCallback : IgnoreReply", body)
            self.assertIn("if (token) ARCShaarRepliesInternal::ShaarReplies().Take(token);", body)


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
        timer = body[body.index("dispatch_after"):]
        self.assertIn("_shaarQuitGeneration != quitGeneration", timer)
        self.assertLess(timer.index("_shaarQuitGeneration != quitGeneration"), timer.index("_exit(0)"))

    def test_cancelling_a_quit_invalidates_its_timer(self):
        cancelled = BACKEND[BACKEND.index('[kind isEqualToString:@"engine.quitCancelled"]'):]
        self.assertIn("_shaarQuitGeneration += 1;", cancelled[:200])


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
