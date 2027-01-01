# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""The floating video opens above an app that is already in fullscreen (issue #4111)."""

import hashlib
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"
PATCH_REL = "ThirdParty/ChromiumEngine/patches/0200-shaar-video-over-fullscreen-apps.patch"
PATCH_PATH = ROOT / PATCH_REL
WINDOW = "chrome/browser/ui/views/overlay/video_overlay_window_native_widget_mac"
CONTROLS = "chrome/browser/ui/views/overlay/video_overlay_window_views.cc"


class VideoOverFullscreenAppsPatchTests(unittest.TestCase):
    def setUp(self):
        self.patch = PATCH_PATH.read_text()
        self.added = [line[1:].strip() for line in self.patch.splitlines()
                      if line.startswith("+") and not line.startswith("+++")]

    def test_patch_is_registered_with_matching_sha256(self):
        spec = json.loads(MANIFEST.read_text())
        matches = [entry for entry in spec["patches"] if entry["file"] == PATCH_REL]
        self.assertEqual(len(matches), 1)
        self.assertEqual(matches[0]["sha256"], hashlib.sha256(PATCH_PATH.read_bytes()).hexdigest())

    def test_only_the_video_window_changes(self):
        files = [line[len("+++ b/"):] for line in self.patch.splitlines() if line.startswith("+++ b/")]
        self.assertEqual(files, [f"{WINDOW}.h", f"{WINDOW}.mm", CONTROLS])
        native = self.patch.split(f"diff --git a/{CONTROLS}", 1)[0]
        removed = [line for line in native.splitlines()
                   if line.startswith("-") and not line.startswith("---")]
        self.assertEqual(removed, [])

    def test_shaar_hides_playback_controls_but_keeps_the_permission_title(self):
        controls = self.patch.split(f"diff --git a/{CONTROLS}", 1)[1]
        self.assertIn('HasSwitch("shaar-embedder")', controls)
        self.assertIn("!shaar && !IsOverlayViewShown()", controls)
        self.assertIn("title_is_visible = IsOverlayViewShown();", controls)

    def test_window_is_prepared_when_it_is_created_and_before_it_is_shown(self):
        self.assertIn("void OnWindowInitialized() override;", self.added)
        self.assertIn("void VideoOverlayWindowNativeWidgetMac::OnWindowInitialized() {", self.added)

    def test_other_embedders_keep_the_window_of_chromium(self):
        guard = self.added.index(
            'if (!base::CommandLine::ForCurrentProcess()->HasSwitch("shaar-embedder")) {')
        self.assertEqual(self.added[guard + 1:guard + 3], ["return;", "}"])
        self.assertLess(guard, self.added.index("SetActivationIndependence(true);"))

    def test_window_is_non_activating_auxiliary_and_still_hides_with_the_app(self):
        steps = [self.added.index(step) for step in (
            "SetActivationIndependence(true);",
            "SetCanAppearInExistingFullscreenSpaces(true);",
            # The first step turns hiding off, so this has to come after it.
            "GetNativeWindow().GetNativeNSWindow().canHide = YES;",
        )]
        self.assertEqual(steps, sorted(steps))


if __name__ == "__main__":
    unittest.main()
