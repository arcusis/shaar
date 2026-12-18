# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""A screen-sharing request for a tab the app does not know is cancelled at once (#3849).

The bridge replies to a capture request through the requesting tab's handle, so a request for an
unknown tab used to get no reply until the engine's two-minute expiry. ABI 1.22 adds a profile
scoped cancel that takes only the prompt ID, and the bridge sends it to engines that have it.
"""

import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar"
BRIDGE = ROOT / "Sources/ChromiumBridge/ChromiumShaarBackend.mm"


def function_body(source, signature):
    """The body of the last match, which skips an Objective-C method's earlier declaration."""
    start = source.rindex(signature)
    open_brace = source.index("{", start)
    depth = 0
    for index in range(open_brace, len(source)):
        if source[index] == "{":
            depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0:
                return source[open_brace:index + 1]
    raise AssertionError(f"unterminated {signature}")


class UnroutedCaptureCancelTests(unittest.TestCase):
    def test_header_and_registration_cover_the_new_operation(self):
        header = (LAYER / "public/shaar_engine.h").read_text()
        self.assertIn("SHAAR_OP_MEDIA_CAPTURE_CANCEL = 1109,", header)
        adapter = (LAYER / "media/shaar_media_lifecycle_adapter.cc").read_text()
        self.assertIn(
            "Register(SHAAR_OP_MEDIA_GET_STATE, SHAAR_OP_MEDIA_CAPTURE_CANCEL", adapter)
        manifest = json.loads((ROOT / "ThirdParty/ChromiumEngine/source-build.json").read_text())
        self.assertEqual(manifest["moduleBlocks"]["media"]["operationRange"], [1100, 1109])

    def test_cancel_is_profile_scoped_and_takes_no_tab(self):
        media = (LAYER / "media/shaar_media.cc").read_text()
        cancel = function_body(media, "shaar_error_code CancelUnroutedCapture(")
        self.assertIn("if (window || tab || !scope.profile", cancel)
        self.assertIn("profile->IsOffTheRecord()", cancel)
        self.assertIn('HasOnlyKeys(*args, {"schemaVersion", "promptID"})', cancel)
        self.assertIn("ProfileID(engine, scope.profile)", cancel)
        handler = function_body(media, "shaar_error_code HandleMediaOperation(")
        self.assertLess(handler.index("SHAAR_OP_MEDIA_CAPTURE_CANCEL"),
                        handler.index("ValidScopeForTab("))

    def test_only_the_requesting_profile_can_cancel(self):
        capture = (LAYER / "media/shaar_desktop_capture.cc").read_text()
        cancel = function_body(capture, "bool CancelForProfile(shaar_engine* engine")
        self.assertIn("found->second.engine != engine", cancel)
        self.assertIn("found->second.profile_id != profile_id", cancel)
        self.assertIn("Cancel(std::string(prompt_id));", cancel)

    def test_bridge_cancels_an_unknown_tab_request_through_the_profile(self):
        bridge = BRIDGE.read_text()
        self.assertIn("kShaarUnroutedCaptureCancelABIMinor = 22", bridge)
        receive = function_body(bridge, "- (void)receiveDesktopCaptureRequest:(const shaar_event *)event")
        self.assertIn("[self cancelUnroutedCaptureRequestID:requestID profileID:profileID];", receive)
        cancel = function_body(
            bridge, "- (void)cancelUnroutedCaptureRequestID:(NSString *)requestID profileID:")
        self.assertIn("_symbols.abi_minor() < kShaarUnroutedCaptureCancelABIMinor", cancel)
        self.assertIn("submitProfileID:profileID operation:SHAAR_OP_MEDIA_CAPTURE_CANCEL", cancel)


if __name__ == "__main__":
    unittest.main()
