// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/media/shaar_media_permission.h"

#include <optional>
#include <string>

#include "base/command_line.h"
#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/test/bind.h"
#include "base/test/scoped_command_line.h"
#include "base/time/time.h"
#include "chrome/browser/media/webrtc/media_capture_devices_dispatcher.h"
#include "chrome/browser/media/webrtc/permission_bubble_media_access_handler.h"
#include "chrome/browser/shaar/local_network/shaar_local_network_rule.h"
#include "chrome/browser/shaar/permissions/shaar_asking_page_test_support.h"
#include "content/public/browser/media_stream_request.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_process_host.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace shaar::media {
namespace {

using StreamType = blink::mojom::MediaStreamType;

content::MediaStreamRequest Request(content::RenderFrameHost* frame,
                                    int number) {
  return content::MediaStreamRequest(
      frame->GetProcess()->GetDeprecatedID(), frame->GetRoutingID(), number,
      frame->GetLastCommittedOrigin(), /*user_gesture=*/false,
      blink::MEDIA_GENERATE_STREAM, {}, {}, StreamType::DEVICE_AUDIO_CAPTURE,
      StreamType::DEVICE_VIDEO_CAPTURE,
      /*disable_local_echo=*/false,
      /*request_pan_tilt_zoom_permission=*/false,
      /*captured_surface_control_active=*/false);
}

class CameraQuestionTest : public permissions::AskingPageTest {
 protected:
  void SetUp() override {
    AskingPageTest::SetUp();
    MediaCaptureDevicesDispatcher::GetInstance()
        ->DisableDeviceEnumerationForTesting();
  }

  void Ask() { AskFrom(web_contents()); }

  void AskFrom(content::WebContents* contents) {
    allowed_.reset();
    RequestWebsiteMediaPermission(
        contents, Request(contents->GetPrimaryMainFrame(), 0),
        base::BindOnce(&CameraQuestionTest::OnDecision,
                       base::Unretained(this)));
  }

  std::optional<bool> Reply(bool accepted) {
    return ResolveWebsiteMediaPermission(engine(), web_contents(), LastID(),
                                         accepted, MediaDeviceChoice());
  }

  // What the page gets. Empty while the question is open.
  std::optional<bool> allowed_;

 private:
  void OnDecision(bool allowed) { allowed_ = allowed; }
};

TEST_F(CameraQuestionTest, NamesTheSiteAndWhatItWants) {
  Ask();
  EXPECT_EQ(LastKind(), "websiteMediaRequested");
  EXPECT_EQ(sent().back().Text("origin"), "https://site.test/");
  EXPECT_EQ(*sent().back().payload.FindList("permissions"),
            base::ListValue().Append("camera").Append("microphone"));
  EXPECT_FALSE(allowed_);
  EXPECT_EQ(Reply(true), true);
  EXPECT_EQ(allowed_, true);
}

TEST_F(CameraQuestionTest, KeepsANo) {
  Ask();
  EXPECT_EQ(Reply(false), false);
  EXPECT_EQ(allowed_, false);
}

TEST_F(CameraQuestionTest, StaysOpenWhenTheCallChangesItsAddress) {
  Ask();
  ChangeAddress("https://site.test/call/room-2");
  task_environment()->RunUntilIdle();
  EXPECT_FALSE(allowed_);
  EXPECT_EQ(Reply(true), true);
  EXPECT_EQ(allowed_, true);
}

TEST_F(CameraQuestionTest, GivesTheNextDocumentNoAnswer) {
  Ask();
  Load("https://site.test/call");
  EXPECT_NE(Reply(true), true);
  EXPECT_EQ(allowed_, false);
}

TEST_F(CameraQuestionTest, WaitsInATabInTheBackground) {
  tab().selected = false;
  Ask();
  EXPECT_EQ(LastKind(), "websiteMediaRequested");
  EXPECT_FALSE(allowed_);
  tab().selected = true;
  EXPECT_EQ(Reply(true), true);
  EXPECT_EQ(allowed_, true);
}

TEST_F(CameraQuestionTest, GivesATabInTheBackgroundNothing) {
  tab().selected = false;
  Ask();
  EXPECT_EQ(Reply(true), false);
  EXPECT_EQ(allowed_, false);
}

TEST_F(CameraQuestionTest, AsksNobodyInAFloatingWindow) {
  auto floating = CreateTestWebContents();
  content::WebContentsTester::For(floating.get())->NavigateAndCommit(GURL(kSite));
  AskFrom(floating.get());
  EXPECT_EQ(allowed_, false);
  EXPECT_TRUE(sent().empty());

  // The page behind it may ask, also while its tab is in the background.
  tab().selected = false;
  Ask();
  EXPECT_FALSE(allowed_);
  EXPECT_EQ(LastKind(), "websiteMediaRequested");
}

TEST_F(CameraQuestionTest, AsksNobodyInAWindowWithASession) {
  tab().session_id = "session-1";
  Ask();
  EXPECT_EQ(allowed_, false);
  EXPECT_TRUE(sent().empty());
}

TEST_F(CameraQuestionTest, EndsWhenTheTabBecomesOneOfAnAgent) {
  Ask();
  ASSERT_TRUE(local_network::SetRefused(web_contents(), true));
  task_environment()->RunUntilIdle();
  EXPECT_EQ(allowed_, false);
  EXPECT_EQ(LastKind(), "websiteMediaDismissed");
}

TEST_F(CameraQuestionTest, AsksAgainAfterANoOnlyWithAClick) {
  Ask();
  EXPECT_EQ(Reply(false), false);
  LoadFromPage(kSite);
  Ask();
  EXPECT_EQ(allowed_, false);
  EXPECT_EQ(sent().size(), 1u);
  Click();
  Ask();
  EXPECT_FALSE(allowed_);
  EXPECT_EQ(sent().size(), 2u);
}

TEST_F(CameraQuestionTest, AsksNobodyForATabOfAnAgent) {
  ASSERT_TRUE(local_network::SetRefused(web_contents(), true));
  Ask();
  EXPECT_EQ(allowed_, false);
  EXPECT_TRUE(sent().empty());
}

TEST_F(CameraQuestionTest, EndsByItself) {
  Ask();
  const std::string id = LastID();
  task_environment()->FastForwardBy(base::Minutes(2));
  EXPECT_EQ(allowed_, false);
  EXPECT_EQ(LastKind(), "websiteMediaDismissed");
  EXPECT_EQ(LastID(), id);
}

TEST_F(CameraQuestionTest, TakesAnAnswerInsideTheEvent) {
  AnswerInside(
      base::BindLambdaForTesting([&] { EXPECT_EQ(Reply(true), true); }));
  Ask();
  EXPECT_EQ(allowed_, true);

  AnswerInside(
      base::BindLambdaForTesting([&] { EXPECT_EQ(Reply(false), false); }));
  Ask();
  EXPECT_EQ(allowed_, false);
}

TEST_F(CameraQuestionTest, ShowsNoTabForAnAnsweredQuestion) {
  tab().selected = false;
  content::RenderFrameHostTester::For(main_rfh())->SimulateUserActivation();
  AnswerInside(base::BindLambdaForTesting([&] { Reply(false); }));
  Ask();
  EXPECT_EQ(allowed_, false);
  EXPECT_TRUE(shown().empty());
}

// Chromium's own queue in front of our question.
TEST_F(CameraQuestionTest, TheNextRequestGetsItsTurn) {
  base::test::ScopedCommandLine command_line;
  command_line.GetProcessCommandLine()->AppendSwitch("shaar-embedder");
  PermissionBubbleMediaAccessHandler handler;
  content::RenderFrameHost* frame = AddFrame("https://site.test/frame");
  handler.HandleRequest(web_contents(), Request(frame, 1), base::DoNothing(),
                        nullptr);
  handler.HandleRequest(web_contents(), Request(main_rfh(), 2),
                        base::DoNothing(), nullptr);
  EXPECT_EQ(sent().size(), 1u);

  handler.UpdateMediaRequestState(frame->GetProcess()->GetDeprecatedID(),
                                  frame->GetRoutingID(), 1,
                                  StreamType::DEVICE_VIDEO_CAPTURE,
                                  content::MEDIA_REQUEST_STATE_CLOSING);
  task_environment()->RunUntilIdle();
  EXPECT_EQ(sent().size(), 2u);
  EXPECT_EQ(LastKind(), "websiteMediaRequested");
}

}  // namespace
}  // namespace shaar::media
