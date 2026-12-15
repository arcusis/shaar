// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_MEDIA_SHAAR_MEDIA_DEVICE_CHOICE_H_
#define CHROME_BROWSER_SHAAR_MEDIA_SHAAR_MEDIA_DEVICE_CHOICE_H_

#include <optional>
#include <string>
#include <vector>

#include "base/memory/raw_ref.h"
#include "base/values.h"
#include "third_party/blink/public/common/mediastream/media_stream_request.h"

class PrefService;

namespace shaar::media {

// Raw Chromium capture device IDs the user chose for one website media grant.
// On macOS these are the AVCaptureDevice uniqueID for cameras and the
// CoreAudio device UID for microphones. Empty means the system default.
struct MediaDeviceChoice {
  std::string audio_device_id;
  std::string video_device_id;
};

// Reads the optional audioDeviceID and videoDeviceID reply fields (ABI 1.21).
// Returns nullopt when a present field is not a nonempty string of at most
// kMaxMediaDeviceIDBytes bytes.
inline constexpr size_t kMaxMediaDeviceIDBytes = 512;
std::optional<MediaDeviceChoice> ParseMediaDeviceChoice(
    const base::DictValue& args);

// Chromium grants the most preferred device among the devices a page's
// constraints allow (MediaCaptureDevicesDispatcher::GetPreferred*Device). For
// its lifetime this ranks the chosen devices first in the profile's
// capture-device preference, then restores the previous ranking, so the choice
// applies to one grant and never changes the profile's setting. A page that
// asked for a specific deviceId keeps it because only that device is
// eligible. A chosen ID Chromium does not currently enumerate is ignored, so an
// unplugged device falls back to the system default. Never logs device names or
// IDs.
class ScopedPreferredCaptureDevices {
 public:
  ScopedPreferredCaptureDevices(PrefService& prefs,
                                const MediaDeviceChoice& choice,
                                const blink::MediaStreamDevices& audio_devices,
                                const blink::MediaStreamDevices& video_devices);
  ScopedPreferredCaptureDevices(const ScopedPreferredCaptureDevices&) = delete;
  ScopedPreferredCaptureDevices& operator=(
      const ScopedPreferredCaptureDevices&) = delete;
  ~ScopedPreferredCaptureDevices();

 private:
  struct SavedRanking {
    const char* pref_name;
    std::optional<base::ListValue> user_value;
  };

  void Prefer(const char* pref_name, const std::string& device_id,
              const blink::MediaStreamDevices& devices);

  const raw_ref<PrefService> prefs_;
  std::vector<SavedRanking> saved_;
};

}  // namespace shaar::media

#endif  // CHROME_BROWSER_SHAAR_MEDIA_SHAAR_MEDIA_DEVICE_CHOICE_H_
