// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/media/shaar_media.h"

#include <algorithm>
#include <cmath>
#include <string>
#include <vector>

#include "chrome/browser/media/prefs/capture_device_ranking.h"
#include "chrome/browser/media/prefs/pref_names.h"
#include "chrome/browser/shaar/media/shaar_media_device_choice.h"
#include "components/prefs/testing_pref_service.h"
#include "content/public/browser/media_session.h"
#include "content/public/browser/web_contents.h"
#include "content/public/test/test_renderer_host.h"
#include "services/media_session/public/mojom/media_session.mojom.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "third_party/blink/public/mojom/mediastream/media_stream.mojom.h"

TEST(ShaarMediaTest, NativePiPOverridesStaleElementSamplesInBothDirections) {
  base::DictValue state;
  state.Set("pipVideoState", "none");
  state.Set("pipVideoIsLive", false);
  shaar::media::ApplyPictureInPictureState(state, true);
  ASSERT_TRUE(state.FindString("pipVideoState"));
  EXPECT_EQ(*state.FindString("pipVideoState"), "inPictureInPicture");
  EXPECT_EQ(state.FindBool("hasVideo"), true);
  EXPECT_FALSE(state.FindBool("pipVideoIsLive").has_value());

  state.Set("pipVideoIsLive", false);
  shaar::media::ApplyPictureInPictureState(state, true);
  EXPECT_EQ(state.FindBool("pipVideoIsLive"), false);
  shaar::media::ApplyPictureInPictureState(state, false);
  ASSERT_TRUE(state.FindString("pipVideoState"));
  EXPECT_EQ(*state.FindString("pipVideoState"), "none");
  EXPECT_FALSE(state.FindBool("pipVideoIsLive").has_value());
}

TEST(ShaarMediaTest, NativePiPDoesNotRequireAnElementOrMediaSession) {
  base::DictValue state;
  shaar::media::ApplyPictureInPictureState(state, true);
  ASSERT_TRUE(state.FindString("pipVideoState"));
  EXPECT_EQ(*state.FindString("pipVideoState"), "inPictureInPicture");
  EXPECT_EQ(state.FindBool("hasVideo"), true);
  EXPECT_FALSE(state.FindBool("pipVideoIsLive").has_value());
  EXPECT_FALSE(state.contains("supportedActions"));
}

TEST(ShaarMediaTest, ValidatesValueBoundsAndPresenceByCommand) {
  EXPECT_TRUE(shaar::media::IsValidControl(SHAAR_MEDIA_SET_ELEMENT_VOLUME, 0.5, true));
  EXPECT_FALSE(shaar::media::IsValidControl(SHAAR_MEDIA_SET_ELEMENT_VOLUME, 1.1, true));
  EXPECT_FALSE(shaar::media::IsValidControl(SHAAR_MEDIA_SET_ELEMENT_VOLUME,
                                             std::nan(""), true));
  EXPECT_TRUE(shaar::media::IsValidControl(SHAAR_MEDIA_SEEK_TO, 3600, true));
  EXPECT_FALSE(shaar::media::IsValidControl(SHAAR_MEDIA_SEEK_TO, -1, true));
  EXPECT_FALSE(shaar::media::IsValidControl(SHAAR_MEDIA_PLAY, 0, true));
  EXPECT_TRUE(shaar::media::IsValidControl(SHAAR_MEDIA_PLAY, 0, false));
  EXPECT_TRUE(shaar::media::IsValidControl(SHAAR_MEDIA_SEEK_BACKWARD, 10, true));
  EXPECT_FALSE(shaar::media::IsValidControl(SHAAR_MEDIA_SEEK_FORWARD, -10, true));
  EXPECT_TRUE(shaar::media::IsValidControl(SHAAR_MEDIA_PIP_SKIP, -10, true));
  EXPECT_FALSE(shaar::media::IsValidControl(1199, 0, false));
}

TEST(ShaarMediaTest, ElementControlsSeekTenSecondsAndRequestNativePiP) {
  const std::u16string seek = shaar::media::ElementActionScriptForTesting(
      SHAAR_MEDIA_SEEK_BACKWARD, 10);
  EXPECT_NE(seek.find(u"command=4,value=10"), std::u16string::npos);
  EXPECT_NE(seek.find(u"best.currentTime+(command===4?-value"),
            std::u16string::npos);
  const std::u16string pip = shaar::media::ElementActionScriptForTesting(
      SHAAR_MEDIA_PIP_ENTER, 0);
  EXPECT_NE(pip.find(u"best.requestPictureInPicture()"), std::u16string::npos);
  EXPECT_NE(pip.find(u"best.disablePictureInPicture"),
            std::u16string::npos);
  EXPECT_TRUE(pip.ends_with(u"})()"));
}

TEST(ShaarMediaTest, MapsOnlySupportedChromiumSessionActions) {
  media_session::mojom::MediaSessionAction action;
  EXPECT_TRUE(shaar::media::MapSessionAction(SHAAR_MEDIA_NEXT_TRACK, &action));
  EXPECT_EQ(action, media_session::mojom::MediaSessionAction::kNextTrack);
  EXPECT_TRUE(shaar::media::MapSessionAction(SHAAR_MEDIA_SEEK_TO, &action));
  EXPECT_EQ(action, media_session::mojom::MediaSessionAction::kSeekTo);
  EXPECT_FALSE(shaar::media::MapSessionAction(SHAAR_MEDIA_SET_ELEMENT_VOLUME, &action));
  EXPECT_FALSE(shaar::media::MapSessionAction(SHAAR_MEDIA_PIP_SKIP, &action));
}

TEST(ShaarMediaTest, VolumeUsesTheSameSingleElementSelectionAsPlayback) {
  const std::u16string script = shaar::media::VolumeScriptForTesting(0.625);
  EXPECT_EQ(script, shaar::media::ElementActionScriptForTesting(
                        SHAAR_MEDIA_SET_ELEMENT_VOLUME, 0.625));
  EXPECT_NE(script.find(u"command=8,value=0.625"), std::u16string::npos);
  EXPECT_NE(script.find(u"best.volume=value"), std::u16string::npos);
  EXPECT_EQ(script.find(u"element.volume=value"), std::u16string::npos);
}

TEST(ShaarMediaTest, RegistersItsModuleAndOperationHandler) {
  ShaarModuleRegistry registry;
  shaar_media_register(&registry);
  EXPECT_NE(registry.FindModule(SHAAR_MODULE_MEDIA), nullptr);
  EXPECT_EQ(registry.Find(SHAAR_OP_MEDIA_GET_STATE), &HandleMediaOperation);
  EXPECT_EQ(registry.Find(SHAAR_OP_MEDIA_CAPTURE_CANCEL),
            &HandleMediaOperation);
}

namespace {

using blink::mojom::MediaStreamType;

blink::MediaStreamDevices Devices(MediaStreamType type,
                                  std::vector<std::string> ids) {
  blink::MediaStreamDevices devices;
  for (const std::string& id : ids)
    devices.emplace_back(type, id, "Device " + id);
  return devices;
}

// Mirrors MediaCaptureDevicesDispatcher::GetPreferred*DeviceForBrowserContext:
// keep the devices the page's constraints allow, then rank by preference.
std::string Granted(PrefService& prefs, const blink::MediaStreamDevices& all,
                    const std::vector<std::string>& eligible, bool video) {
  blink::MediaStreamDevices devices = all;
  std::erase_if(devices, [&](const blink::MediaStreamDevice& device) {
    return std::ranges::find(eligible, device.id) == eligible.end();
  });
  if (video)
    media_prefs::PreferenceRankVideoDeviceInfos(prefs, devices);
  else
    media_prefs::PreferenceRankAudioDeviceInfos(prefs, devices);
  return devices.empty() ? std::string() : devices.front().id;
}

class ShaarMediaDeviceChoiceTest : public testing::Test {
 protected:
  ShaarMediaDeviceChoiceTest() {
    prefs_.registry()->RegisterListPref(kAudioInputUserPreferenceRanking);
    prefs_.registry()->RegisterListPref(kVideoInputUserPreferenceRanking);
  }

  TestingPrefServiceSimple prefs_;
  const blink::MediaStreamDevices cameras_ =
      Devices(MediaStreamType::DEVICE_VIDEO_CAPTURE, {"cam-0", "cam-1"});
  const blink::MediaStreamDevices microphones_ = Devices(
      MediaStreamType::DEVICE_AUDIO_CAPTURE, {"default", "mic-1", "mic-2"});
};

}  // namespace

TEST(ShaarMediaTest, ParsesOptionalDeviceChoiceAndRejectsMalformedIDs) {
  base::DictValue args;
  auto empty = shaar::media::ParseMediaDeviceChoice(args);
  ASSERT_TRUE(empty);
  EXPECT_TRUE(empty->audio_device_id.empty());
  EXPECT_TRUE(empty->video_device_id.empty());

  args.Set("audioDeviceID", "mic-2");
  args.Set("videoDeviceID", "cam-1");
  auto chosen = shaar::media::ParseMediaDeviceChoice(args);
  ASSERT_TRUE(chosen);
  EXPECT_EQ(chosen->audio_device_id, "mic-2");
  EXPECT_EQ(chosen->video_device_id, "cam-1");

  args.Set("videoDeviceID", "");
  EXPECT_FALSE(shaar::media::ParseMediaDeviceChoice(args));
  args.Set("videoDeviceID", 7);
  EXPECT_FALSE(shaar::media::ParseMediaDeviceChoice(args));
  args.Set("videoDeviceID",
           std::string(shaar::media::kMaxMediaDeviceIDBytes + 1, 'c'));
  EXPECT_FALSE(shaar::media::ParseMediaDeviceChoice(args));
}

TEST_F(ShaarMediaDeviceChoiceTest, GrantsChosenDevicesOnlyWhileScoped) {
  const std::vector<std::string> any_camera = {"cam-0", "cam-1"};
  const std::vector<std::string> any_microphone = {"default", "mic-1", "mic-2"};
  {
    shaar::media::ScopedPreferredCaptureDevices preferred(
        prefs_, {.audio_device_id = "mic-2", .video_device_id = "cam-1"},
        microphones_, cameras_);
    EXPECT_EQ(Granted(prefs_, cameras_, any_camera, true), "cam-1");
    EXPECT_EQ(Granted(prefs_, microphones_, any_microphone, false), "mic-2");
    // A page that asked for an exact deviceId keeps that device.
    EXPECT_EQ(Granted(prefs_, cameras_, {"cam-0"}, true), "cam-0");
  }
  EXPECT_FALSE(prefs_.HasPrefPath(kVideoInputUserPreferenceRanking));
  EXPECT_FALSE(prefs_.HasPrefPath(kAudioInputUserPreferenceRanking));
  EXPECT_EQ(Granted(prefs_, cameras_, any_camera, true), "cam-0");
  EXPECT_EQ(Granted(prefs_, microphones_, any_microphone, false), "default");
}

TEST_F(ShaarMediaDeviceChoiceTest, RestoresTheProfileRankingExactly) {
  base::ListValue ranking;
  ranking.Append("Device cam-0");
  prefs_.SetList(kVideoInputUserPreferenceRanking, ranking.Clone());
  {
    shaar::media::ScopedPreferredCaptureDevices preferred(
        prefs_, {.video_device_id = "cam-1"}, microphones_, cameras_);
    EXPECT_EQ(Granted(prefs_, cameras_, {"cam-0", "cam-1"}, true), "cam-1");
    EXPECT_FALSE(prefs_.HasPrefPath(kAudioInputUserPreferenceRanking));
  }
  EXPECT_EQ(prefs_.GetList(kVideoInputUserPreferenceRanking), ranking);
}

TEST_F(ShaarMediaDeviceChoiceTest, IgnoresDevicesChromiumDoesNotEnumerate) {
  {
    shaar::media::ScopedPreferredCaptureDevices preferred(
        prefs_, {.audio_device_id = "unplugged", .video_device_id = "unplugged"},
        microphones_, cameras_);
    EXPECT_FALSE(prefs_.HasPrefPath(kVideoInputUserPreferenceRanking));
    EXPECT_FALSE(prefs_.HasPrefPath(kAudioInputUserPreferenceRanking));
    EXPECT_EQ(Granted(prefs_, cameras_, {"cam-0", "cam-1"}, true), "cam-0");
  }
  EXPECT_FALSE(prefs_.HasPrefPath(kVideoInputUserPreferenceRanking));
}

class ShaarMediaTrackerTest : public content::RenderViewHostTestHarness {};

TEST_F(ShaarMediaTrackerTest, EmptyTabDoesNotCreateASession) {
  ASSERT_FALSE(content::MediaSession::GetIfExists(web_contents()));
  auto tracker = shaar::media::CreateMediaTracker(
      nullptr, web_contents(), "profile", "session", "window", "tab");
  EXPECT_FALSE(content::MediaSession::GetIfExists(web_contents()));
}

TEST_F(ShaarMediaTrackerTest, ObservesLateSessionWithoutPlayback) {
  auto tracker = shaar::media::CreateMediaTracker(
      nullptr, web_contents(), "profile", "session", "window", "tab");
  EXPECT_FALSE(shaar::media::ObservesSessionForTesting(tracker.get()));
  // Registering the first call action creates a session without a player.
  ASSERT_TRUE(content::MediaSession::Get(web_contents()));
  EXPECT_TRUE(shaar::media::ObservesSessionForTesting(tracker.get()));
  auto replacement = CreateTestWebContents();
  shaar::media::RetargetMediaTracker(tracker.get(), replacement.get());
  EXPECT_FALSE(shaar::media::ObservesSessionForTesting(tracker.get()));
}

TEST_F(ShaarMediaTrackerTest, RejectsUnregisteredCallActions) {
  auto* session = content::MediaSession::Get(web_contents());
  using Action = media_session::mojom::MediaSessionAction;
  for (auto action : {Action::kToggleMicrophone, Action::kToggleCamera,
                      Action::kHangUp}) {
    EXPECT_FALSE(shaar::media::PerformCallAction(session, action));
  }
}

TEST(ShaarMediaTest, FloatingVideoCommandsRequireTheirOwnArguments) {
  using Action = media_session::mojom::MediaSessionAction;
  for (const auto& [command, expected] : {
           std::pair{SHAAR_MEDIA_TOGGLE_MICROPHONE, Action::kToggleMicrophone},
           std::pair{SHAAR_MEDIA_TOGGLE_CAMERA, Action::kToggleCamera},
           std::pair{SHAAR_MEDIA_HANG_UP, Action::kHangUp}}) {
    Action actual;
    ASSERT_TRUE(shaar::media::MapSessionAction(command, &actual));
    EXPECT_EQ(actual, expected);
    EXPECT_TRUE(shaar::media::IsValidControl(command, 0, false));
    EXPECT_FALSE(shaar::media::IsValidControl(command, 0, true));
  }
  constexpr auto seek = SHAAR_MEDIA_PIP_SEEK_TO;
  EXPECT_TRUE(shaar::media::IsValidControl(seek, 0, true));
  EXPECT_FALSE(shaar::media::IsValidControl(seek, 0, false));
  EXPECT_FALSE(shaar::media::IsValidControl(seek, -1, true));
  EXPECT_FALSE(shaar::media::IsValidControl(seek, std::nan(""), true));
  const auto script = shaar::media::ElementActionScriptForTesting(seek, 5);
  EXPECT_NE(script.find(u"command===18) && !pip"), std::u16string::npos);
}

TEST(ShaarMediaTest, ValidatesPositionBeforePublishing) {
  using shaar::media::ValidPosition;
  EXPECT_TRUE(ValidPosition(20, 30, 1.5, 10));
  EXPECT_TRUE(ValidPosition(20, std::nullopt, 0, 0));
  EXPECT_FALSE(ValidPosition(31, 30, 1, 10));
  EXPECT_FALSE(ValidPosition(-1, 30, 1, 10));
  EXPECT_FALSE(ValidPosition(20, 30, std::nan(""), 10));
  EXPECT_FALSE(ValidPosition(20, 30, 1, -1));
}
