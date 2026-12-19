# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

"""Input channel probing must not open an input AudioUnit before site consent (issue #4020)."""

import hashlib
import json
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[2]
MANIFEST = ROOT / "ThirdParty/ChromiumEngine/source-build.json"
PATCH_REL = "ThirdParty/ChromiumEngine/patches/0191-shaar-mic-channels-without-audio-unit.patch"
PATCH_PATH = ROOT / PATCH_REL


class MicChannelsWithoutAudioUnitPatchTests(unittest.TestCase):
    def test_patch_is_registered_with_matching_sha256(self):
        spec = json.loads(MANIFEST.read_text())
        entries = {entry["file"]: entry["sha256"] for entry in spec["patches"]}
        self.assertIn(PATCH_REL, entries)
        digest = hashlib.sha256(PATCH_PATH.read_bytes()).hexdigest()
        self.assertEqual(entries[PATCH_REL], digest)

    def test_get_input_device_channels_avoids_input_audio_unit(self):
        patch = PATCH_PATH.read_text()
        self.assertIn("+++ b/media/audio/mac/audio_manager_mac.cc", patch)
        self.assertIn("-  ScopedAudioUnit au(device, AUElement::INPUT);", patch)
        self.assertNotIn("+  ScopedAudioUnit", patch)
        self.assertIn(
            "+  if (!GetDeviceTotalChannelCount(device, kAudioDevicePropertyScopeInput,",
            patch,
        )
        self.assertIn("+      total_channels <= 0) {", patch)
        self.assertIn("+  *channels = total_channels;", patch)

    def test_unused_audio_unit_channel_helper_is_removed(self):
        patch = PATCH_PATH.read_text()
        self.assertIn(
            "-static bool GetAudioUnitStreamFormatChannelCount(AudioUnit audio_unit,",
            patch,
        )


if __name__ == "__main__":
    unittest.main()
