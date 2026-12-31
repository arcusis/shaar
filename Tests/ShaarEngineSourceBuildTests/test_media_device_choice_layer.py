# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

import json
import re
import unittest

from Tests.ShaarEngineSourceBuildTests.abi_helper import parse_abi_minor
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
MEDIA = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/media"
HEADER = ROOT / "ThirdParty/ChromiumEngine/layer/chrome/browser/shaar/public/shaar_engine.h"
PATCH = ROOT / "ThirdParty/ChromiumEngine/patches/0045-shaar-website-media-consent.patch"
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"
BRIDGE = ROOT / "Sources/ChromiumBridge/ChromiumShaarBackend.mm"


class MediaDeviceChoiceLayerTests(unittest.TestCase):
    def test_decision_accepts_optional_devices_from_abi_minor_21(self):
        header = HEADER.read_text()
        self.assertGreaterEqual(parse_abi_minor(header), 21)
        self.assertIn("ABI 1.21 adds optional audioDeviceID", header)
        handler = (MEDIA / "shaar_media.cc").read_text()
        self.assertIn('"audioDeviceID", "videoDeviceID"}', handler)
        self.assertIn("ParseMediaDeviceChoice(*args)", handler)
        bridge = BRIDGE.read_text()
        self.assertIn("kShaarMediaDeviceChoiceABIMinor = 21", bridge)
        self.assertIn("ARCWebsiteMediaDecisionPayload(requestID, accepted", bridge)

    def test_choice_is_scoped_to_the_synchronous_grant(self):
        source = (MEDIA / "shaar_media_permission.cc").read_text()
        resolve = source.split("std::optional<bool> ResolveWebsiteMediaPermission(", 1)[1]
        scope = resolve.index("ScopedPreferredCaptureDevices preferred(")
        self.assertLess(scope, resolve.index("Finish(request_id, true);"))
        self.assertIn("if (pending.audio)", resolve)
        self.assertIn("if (pending.video)", resolve)
        # The scope only works while Chromium picks devices inside the decision callback.
        patch = PATCH.read_text()
        decision = patch.split("::OnShaarMediaPermissionDecision(", 1)[1]
        self.assertIn("RequestPermissionsWithShaarDecision(", decision.split("\n+}", 1)[0])
        shaar_decision = patch.split("void MediaStreamDevicesController::RequestPermissionsWithShaarDecision(", 1)[1]
        shaar_decision = shaar_decision.split("\n+}", 1)[0]
        self.assertIn("controller->RunCallback(blocked_by_policy);", shaar_decision)
        self.assertNotIn("PostTask", shaar_decision)

    def test_choice_validates_against_enumerated_devices_and_restores_the_ranking(self):
        source = (MEDIA / "shaar_media_device_choice.cc").read_text()
        self.assertIn("std::ranges::find(devices, device_id", source)
        self.assertIn("prefs_->ClearPref(saved->pref_name)", source)
        self.assertIn("kMaxMediaDeviceIDBytes", source)
        for name in ("shaar_media_device_choice.cc", "shaar_media_device_choice.h",
                     "shaar_media_permission.cc"):
            text = (MEDIA / name).read_text()
            self.assertIsNone(re.search(r"\b(D?V?LOG|DVLOG|PLOG)\s*\(", text), name)

    def test_manifest_lists_the_new_layer_files(self):
        manifest = json.loads(MANIFEST.read_text())
        media = manifest["moduleBlocks"]["media"]["layerFiles"]
        for name in ("shaar_media_device_choice.cc", "shaar_media_device_choice.h"):
            self.assertIn(f"chrome/browser/shaar/media/{name}", media)
            self.assertIn(f"chrome/browser/shaar/media/{name}", manifest["layer"]["files"])


if __name__ == "__main__":
    unittest.main()
