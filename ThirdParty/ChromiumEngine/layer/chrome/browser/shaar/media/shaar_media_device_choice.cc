// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/media/shaar_media_device_choice.h"

#include <algorithm>
#include <string_view>
#include <utility>

#include "chrome/browser/media/prefs/capture_device_ranking.h"
#include "chrome/browser/media/prefs/pref_names.h"
#include "components/prefs/pref_service.h"

namespace shaar::media {
namespace {

// Returns false for a present field that is not a valid device ID.
bool ReadDeviceID(const base::DictValue& args, std::string_view key,
                  std::string* out) {
  const base::Value* value = args.Find(key);
  if (!value)
    return true;
  const std::string* id = value->GetIfString();
  if (!id || id->empty() || id->size() > kMaxMediaDeviceIDBytes)
    return false;
  *out = *id;
  return true;
}

}  // namespace

std::optional<MediaDeviceChoice> ParseMediaDeviceChoice(
    const base::DictValue& args) {
  MediaDeviceChoice choice;
  if (!ReadDeviceID(args, "audioDeviceID", &choice.audio_device_id) ||
      !ReadDeviceID(args, "videoDeviceID", &choice.video_device_id))
    return std::nullopt;
  return choice;
}

ScopedPreferredCaptureDevices::ScopedPreferredCaptureDevices(
    PrefService& prefs, const MediaDeviceChoice& choice,
    const blink::MediaStreamDevices& audio_devices,
    const blink::MediaStreamDevices& video_devices)
    : prefs_(prefs) {
  Prefer(kAudioInputUserPreferenceRanking, choice.audio_device_id,
         audio_devices);
  Prefer(kVideoInputUserPreferenceRanking, choice.video_device_id,
         video_devices);
}

ScopedPreferredCaptureDevices::~ScopedPreferredCaptureDevices() {
  for (auto saved = saved_.rbegin(); saved != saved_.rend(); ++saved) {
    if (saved->user_value)
      prefs_->SetList(saved->pref_name, std::move(*saved->user_value));
    else
      prefs_->ClearPref(saved->pref_name);
  }
}

void ScopedPreferredCaptureDevices::Prefer(
    const char* pref_name, const std::string& device_id,
    const blink::MediaStreamDevices& devices) {
  const PrefService::Preference* preference = prefs_->FindPreference(pref_name);
  if (device_id.empty() || !preference)
    return;
  auto chosen = std::ranges::find(devices, device_id,
                                  &blink::MediaStreamDevice::id);
  if (chosen == devices.end())
    return;
  // Chromium ranks by its stable device key (the device name, or "default"),
  // so two devices with the same name share a rank and keep enumeration order.
  const std::string stable_id =
      media_prefs::internal::DeviceInfoToStableId(*chosen);
  const base::ListValue& current = prefs_->GetList(pref_name);
  saved_.push_back(
      {pref_name, preference->HasUserSetting()
                      ? std::optional<base::ListValue>(current.Clone())
                      : std::nullopt});
  base::ListValue ranking;
  ranking.Append(stable_id);
  for (const base::Value& entry : current) {
    const std::string* id = entry.GetIfString();
    if (!id || *id != stable_id)
      ranking.Append(entry.Clone());
  }
  prefs_->SetList(pref_name, std::move(ranking));
}

}  // namespace shaar::media
