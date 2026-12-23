# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Keep the display-capture picker hook pinned to the Chromium source build."""

import hashlib
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
LAYER = ROOT / "ThirdParty/ChromiumEngine/layer"
MODULE = LAYER / "chrome/browser/shaar"
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"
PATCHES = ROOT / "ThirdParty/ChromiumEngine/patches"
PATCH = PATCHES / "0110-shaar-display-media-picker-delegate.patch"
NEXT_REQUEST = PATCHES / "0216-shaar-next-media-request.patch"


def layer_digest(files):
    digest = hashlib.sha256()
    for name, file_digest in sorted(files.items()):
        digest.update(name.encode("utf-8") + b"\0" + file_digest.encode("ascii") + b"\n")
    return digest.hexdigest()


class DesktopCapturePickerPatchTests(unittest.TestCase):
    def test_picker_factory_routes_display_capture_requests(self):
        source = PATCH.read_text()
        self.assertIn("desktop_capture::IsActive()", source)
        self.assertIn("DISPLAY_VIDEO_CAPTURE", source)
        self.assertIn("DISPLAY_VIDEO_CAPTURE_SET", source)
        self.assertIn("DISPLAY_VIDEO_CAPTURE_THIS_TAB", source)
        self.assertIn("desktop_capture::CreatePicker(*request)", source)
        self.assertIn("#if BUILDFLAG(IS_MAC)", source)

    def test_layer_sources_are_pinned(self):
        layer = json.loads(MANIFEST.read_text())["layer"]
        files = layer["files"]
        for relative in (
            "chrome/browser/shaar/media/shaar_desktop_capture.cc",
            "chrome/browser/shaar/media/shaar_desktop_capture.h",
        ):
            self.assertIn(relative, files)
            self.assertEqual(
                files[relative], hashlib.sha256((LAYER / relative).read_bytes()).hexdigest()
            )
        self.assertEqual(layer["sha256"], layer_digest(files))

    def test_the_question_is_bound_to_its_document_and_not_to_the_shown_tab(self):
        picker = (MODULE / "media/shaar_desktop_capture.cc").read_text()
        self.assertIn("AskingPage::For(frame", picker)
        self.assertNotIn("FindSelectedRegularTab", picker)
        self.assertNotIn("GetLastCommittedURL", picker)
        media = (MODULE / "media/shaar_media.cc").read_text()
        self.assertIn("SHAAR_OP_MEDIA_CAPTURE_REPLY", media)
        self.assertIn("desktop_capture::Resolve", media)

    def test_a_waiting_request_starts_when_the_one_before_goes_away(self):
        """For the screen, and for the camera and the microphone."""
        patches = [Path(entry["file"]).name for entry in json.loads(MANIFEST.read_text())["patches"]]
        self.assertLess(patches.index("0045-shaar-website-media-consent.patch"), patches.index(NEXT_REQUEST.name))
        source = NEXT_REQUEST.read_text()
        self.assertEqual(source.count("has_started = false;"), 2)
        self.assertEqual(source.count("has_started = true;"), 2)
        self.assertEqual(source.count("GetUIThreadTaskRunner({})->PostTask("), 2)

    def test_the_mark_of_a_tab_ends_questions_and_recordings(self):
        rule = (MODULE / "local_network/shaar_local_network_rule.cc").read_text()
        mark = rule[rule.index("bool SetRefused("):rule.index("bool AllowHostOf(")]
        self.assertIn("permissions::AskingPage::EndAllOf(contents);", mark)
        self.assertIn("media::StopCapturing(contents);", mark)

    def test_the_app_decides_about_the_picker_of_macos(self):
        header = (MODULE / "public/shaar_engine.h").read_text()
        config = header[:header.index("} shaar_config;")]
        self.assertTrue(config.rstrip().endswith("uint32_t use_system_capture_picker;"))
        lifecycle = (MODULE / "lifecycle/shaar_lifecycle.cc").read_text()
        self.assertIn("engine->use_system_capture_picker);", lifecycle)
        self.assertEqual(lifecycle.count("UseSCContentSharingPicker"), 1)

    def test_every_new_unit_test_file_is_built(self):
        build = (MODULE / "BUILD.gn").read_text()
        for name in ("media/shaar_desktop_capture_unittest.cc",
                     "permissions/shaar_asking_page_unittest.cc"):
            self.assertIn(f'"{name}"', build)
            self.assertTrue((MODULE / name).is_file())


if __name__ == "__main__":
    unittest.main()
