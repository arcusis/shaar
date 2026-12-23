// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/media/shaar_desktop_capture.h"

#include <memory>
#include <optional>
#include <string>
#include <utility>
#include <vector>

#include "base/functional/bind.h"
#include "base/functional/callback_helpers.h"
#include "base/test/bind.h"
#include "base/time/time.h"
#include "chrome/browser/media/webrtc/desktop_media_list_base.h"
#include "chrome/browser/media/webrtc/desktop_media_picker_factory.h"
#include "chrome/browser/media/webrtc/display_media_access_handler.h"
#include "chrome/browser/shaar/local_network/shaar_local_network_rule.h"
#include "chrome/browser/shaar/media/shaar_system_capture_picker.h"
#include "chrome/browser/shaar/permissions/shaar_asking_page_test_support.h"
#include "content/public/browser/media_stream_request.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/browser/web_contents_media_capture_id.h"
#include "content/public/test/web_contents_tester.h"
#include "testing/gtest/include/gtest/gtest.h"

namespace shaar::desktop_capture {
namespace {

using CaptureError = blink::mojom::MediaStreamRequestResult;
using ListType = DesktopMediaList::Type;
using MediaID = content::DesktopMediaID;
using StreamType = blink::mojom::MediaStreamType;

constexpr char kOtherTabToken[] = "tab:22222222-2222-4222-8222-222222222222:0";
constexpr char kAskingTabToken[] = "tab:11111111-1111-4111-8111-111111111111:0";

class FakeList final : public DesktopMediaListBase {
 public:
  explicit FakeList(ListType type) : DesktopMediaListBase(base::Seconds(1)) {
    type_ = type;
  }
  void Refresh(bool) override {}
};

// The picker of macOS without a window.
struct FakeSystemPicker {
  SystemPickerBackend Backend() {
    return {base::BindRepeating(&FakeSystemPicker::Open, base::Unretained(this)),
            base::BindRepeating(&FakeSystemPicker::Close,
                                base::Unretained(this))};
  }
  void Open(MediaID::Type type,
            base::OnceCallback<void(MediaID::Id)> on_created,
            base::OnceCallback<void(MediaID::Id)> on_chosen,
            base::OnceClosure on_ended) {
    opened.push_back(type);
    created = std::move(on_created);
    chosen = std::move(on_chosen);
    ended = std::move(on_ended);
  }
  void Close(MediaID session) { closed.push_back(session); }

  std::vector<MediaID::Type> opened;
  std::vector<MediaID> closed;
  base::OnceCallback<void(MediaID::Id)> created;
  base::OnceCallback<void(MediaID::Id)> chosen;
  base::OnceClosure ended;
};

// What the page asks for in getDisplayMedia.
struct Wish {
  bool sound = false;
  bool own_tab_first = false;
  bool without_own_tab = false;
  std::vector<ListType> kinds = {ListType::kWebContents, ListType::kWindow,
                                 ListType::kScreen};
};

std::vector<std::unique_ptr<DesktopMediaList>> FakeLists(
    const std::vector<ListType>& kinds) {
  std::vector<std::unique_ptr<DesktopMediaList>> lists;
  for (const ListType kind : kinds)
    lists.push_back(std::make_unique<FakeList>(kind));
  return lists;
}

content::MediaStreamRequest Request(content::RenderFrameHost* frame,
                                    const Wish& wish,
                                    int number) {
  content::MediaStreamRequest request(
      frame->GetProcess()->GetDeprecatedID(), frame->GetRoutingID(), number,
      frame->GetLastCommittedOrigin(), /*user_gesture=*/false,
      blink::MEDIA_GENERATE_STREAM, {}, {},
      wish.sound ? StreamType::DISPLAY_AUDIO_CAPTURE : StreamType::NO_SERVICE,
      wish.own_tab_first ? StreamType::DISPLAY_VIDEO_CAPTURE_THIS_TAB
                         : StreamType::DISPLAY_VIDEO_CAPTURE,
      /*disable_local_echo=*/false,
      /*request_pan_tilt_zoom_permission=*/false,
      /*captured_surface_control_active=*/false);
  request.exclude_self_browser_surface = wish.without_own_tab;
  return request;
}

class DesktopCaptureTest : public permissions::AskingPageTest {
 protected:
  void SetUp() override {
    AskingPageTest::SetUp();
    SetSystemPickerBackendForTesting(system_picker_.Backend());
    other_page_ = CreateTestWebContents();
    content::WebContentsTester::For(other_page_.get())
        ->NavigateAndCommit(GURL("https://other.test/"));
    AddTab(other_page_.get(), kOtherTab);
  }

  void TearDown() override {
    picker_.reset();
    SetSystemPickerBackendForTesting(std::nullopt);
    other_page_.reset();
    AskingPageTest::TearDown();
  }

  void Ask(const Wish& wish = {}) { AskFrom(main_rfh(), wish); }

  // Like Chromium, this owns the question until it has the answer.
  void AskFrom(content::RenderFrameHost* frame, const Wish& wish) {
    const content::MediaStreamRequest request = Request(frame, wish, 0);
    DesktopMediaPicker::Params params;
    params.request_audio = wish.sound;
    result_.reset();
    picker_ = CreatePicker(request);
    picker_->Show(params, FakeLists(wish.kinds),
                  base::BindOnce(&DesktopCaptureTest::OnDone,
                                 base::Unretained(this)));
  }

  shaar_error_code Reply(std::string_view decision,
                         std::string_view token = {},
                         bool sound = false) {
    return Resolve(engine(), tab().window, tab().tab, LastID(), decision, token,
                   sound);
  }

  bool IsAsked() const {
    return !result_ && LastKind() == "desktopCaptureRequested";
  }
  // The source that the page gets.
  std::optional<MediaID> Shared() const {
    return result_ && result_->has_value() ? std::optional(result_->value())
                                           : std::nullopt;
  }
  std::optional<CaptureError> Refused() const {
    return result_ && !result_->has_value() ? std::optional(result_->error())
                                            : std::nullopt;
  }
  content::WebContents* other_page() { return other_page_.get(); }
  windows_tabs::PageTab& other_tab() { return TabFor(other_page_.get()); }

  FakeSystemPicker system_picker_;
  std::unique_ptr<DesktopMediaPicker> picker_;

 private:
  void OnDone(DesktopMediaPicker::DoneCallbackArgumentType result) {
    result_ = std::move(result);
    picker_.reset();
  }

  std::unique_ptr<content::WebContents> other_page_;
  std::optional<DesktopMediaPicker::DoneCallbackArgumentType> result_;
};

TEST_F(DesktopCaptureTest, SaysWhatThePageMayShare) {
  Ask({.sound = true, .kinds = {ListType::kWebContents, ListType::kWindow}});
  ASSERT_TRUE(IsAsked());
  const base::DictValue& question = sent().back().payload;
  EXPECT_EQ(*question.FindList("sourceTypes"),
            base::ListValue().Append("tab").Append("window"));
  EXPECT_EQ(question.FindBool("wantsSound"), true);
  EXPECT_EQ(question.FindBool("systemPicker"), true);
  EXPECT_EQ(sent().back().Text("ownTab"), "offered");
  EXPECT_EQ(sent().back().Text("origin"), "https://site.test/");
  EXPECT_EQ(Reply("approve", "screen"), SHAAR_PERMISSION_DENIED);
  EXPECT_TRUE(Refused());
}

TEST_F(DesktopCaptureTest, SharesATabWithItsSoundOnlyWhenBothWantIt) {
  Ask({.sound = true});
  EXPECT_EQ(Reply("approve", kOtherTabToken, /*sound=*/true), SHAAR_OK);
  ASSERT_TRUE(Shared());
  content::RenderFrameHost* frame = other_page()->GetPrimaryMainFrame();
  EXPECT_EQ(Shared()->type, MediaID::TYPE_WEB_CONTENTS);
  EXPECT_EQ(Shared()->web_contents_id.main_render_frame_id,
            frame->GetRoutingID());
  EXPECT_TRUE(Shared()->audio_share);

  Ask({.sound = true});
  EXPECT_EQ(Reply("approve", kOtherTabToken, /*sound=*/false), SHAAR_OK);
  EXPECT_FALSE(Shared()->audio_share);

  Ask({.sound = false});
  EXPECT_EQ(Reply("approve", kOtherTabToken, /*sound=*/true), SHAAR_OK);
  EXPECT_FALSE(Shared()->audio_share);
}

TEST_F(DesktopCaptureTest, StaysOpenWhenTheCallChangesItsAddress) {
  Ask();
  ChangeAddress("https://site.test/call/room-2");
  task_environment()->RunUntilIdle();
  ASSERT_TRUE(IsAsked());
  EXPECT_EQ(Reply("approve", kOtherTabToken), SHAAR_OK);
  EXPECT_TRUE(Shared());
}

TEST_F(DesktopCaptureTest, GivesTheNextDocumentNoAnswer) {
  Ask();
  Load("https://site.test/call");
  EXPECT_NE(Reply("approve", kOtherTabToken), SHAAR_OK);
  EXPECT_TRUE(Refused());

  Ask();
  Load("https://site.test/call");
  task_environment()->RunUntilIdle();
  EXPECT_TRUE(Refused());
  EXPECT_EQ(LastKind(), "desktopCaptureDismissed");
}

TEST_F(DesktopCaptureTest, TakesAYesOnlyInTheShownTab) {
  tab().selected = false;
  Ask();
  ASSERT_TRUE(IsAsked());
  EXPECT_EQ(Reply("approve", kOtherTabToken), SHAAR_CANCELLED);
  EXPECT_TRUE(Refused());
}

TEST_F(DesktopCaptureTest, TreatsTheOwnTabAsThePageWants) {
  Ask({.without_own_tab = true});
  EXPECT_EQ(sent().back().Text("ownTab"), "excluded");
  EXPECT_EQ(Reply("approve", kAskingTabToken), SHAAR_PERMISSION_DENIED);
  EXPECT_TRUE(Refused());

  Ask({.own_tab_first = true, .kinds = {ListType::kCurrentTab}});
  EXPECT_EQ(sent().back().Text("ownTab"), "preferred");
  EXPECT_EQ(Reply("approve", kAskingTabToken), SHAAR_OK);
  EXPECT_TRUE(Shared());
}

TEST_F(DesktopCaptureTest, SharesOnlyTabsOfTheSameProfileAndSession) {
  other_tab().session_id = "session-1";
  Ask();
  EXPECT_EQ(Reply("approve", kOtherTabToken), SHAAR_PERMISSION_DENIED);
  EXPECT_TRUE(Refused());

  other_tab().session_id.clear();
  other_tab().profile_id = "other profile";
  Ask();
  EXPECT_EQ(Reply("approve", kOtherTabToken), SHAAR_PERMISSION_DENIED);
  EXPECT_TRUE(Refused());
}

TEST_F(DesktopCaptureTest, AsksNobodyInAWindowWithASession) {
  tab().session_id = "session-1";
  Ask();
  EXPECT_TRUE(Refused());
  EXPECT_TRUE(sent().empty());
}

TEST_F(DesktopCaptureTest, AsksNobodyInAFloatingWindow) {
  auto floating = CreateTestWebContents();
  content::WebContentsTester::For(floating.get())->NavigateAndCommit(GURL(kSite));
  AskFrom(floating->GetPrimaryMainFrame(), {});
  EXPECT_TRUE(Refused());
  EXPECT_TRUE(sent().empty());
  Ask();
  EXPECT_TRUE(IsAsked());
}

TEST_F(DesktopCaptureTest, AsksNobodyForATabOfAnAgent) {
  ASSERT_TRUE(local_network::SetRefused(web_contents(), true));
  Ask();
  EXPECT_TRUE(Refused());
  EXPECT_TRUE(sent().empty());
}

TEST_F(DesktopCaptureTest, EndsWhenTheTabBecomesOneOfAnAgent) {
  Ask();
  ASSERT_TRUE(local_network::SetRefused(web_contents(), true));
  task_environment()->RunUntilIdle();
  EXPECT_TRUE(Refused());
  EXPECT_EQ(LastKind(), "desktopCaptureDismissed");
}

TEST_F(DesktopCaptureTest, AsksAgainAfterANoOnlyWithAClick) {
  Ask();
  EXPECT_EQ(Reply("cancel"), SHAAR_OK);
  EXPECT_EQ(Refused(), CaptureError::PERMISSION_DENIED_BY_USER);
  const size_t before = sent().size();
  Ask();
  EXPECT_TRUE(Refused());
  EXPECT_EQ(sent().size(), before);
  Click();
  Ask();
  EXPECT_TRUE(IsAsked());
}

TEST_F(DesktopCaptureTest, EndsByItselfAndThenWaitsForAClick) {
  Ask();
  task_environment()->FastForwardBy(base::Minutes(2));
  EXPECT_TRUE(Refused());
  EXPECT_EQ(LastKind(), "desktopCaptureDismissed");
  Ask();
  EXPECT_TRUE(Refused());
}

TEST_F(DesktopCaptureTest, TakesTheQuestionBackWhenThePageStopsAsking) {
  Ask();
  const std::string id = LastID();
  picker_.reset();
  task_environment()->RunUntilIdle();
  EXPECT_EQ(LastKind(), "desktopCaptureDismissed");
  EXPECT_EQ(LastID(), id);
  EXPECT_EQ(Reply("approve", kOtherTabToken), SHAAR_NOT_FOUND);
}

TEST_F(DesktopCaptureTest, SharesWhatThePersonChoosesInMacOS) {
  Ask();
  EXPECT_EQ(Reply("approve", "window"), SHAAR_OK);
  ASSERT_EQ(system_picker_.opened,
            std::vector<MediaID::Type>{MediaID::TYPE_WINDOW});
  std::move(system_picker_.created).Run(7);
  // Choosing may take longer than the question of the app lives.
  task_environment()->FastForwardBy(base::Minutes(3));
  std::move(system_picker_.chosen).Run(7);
  ASSERT_TRUE(Shared());
  EXPECT_EQ(Shared()->type, MediaID::TYPE_WINDOW);
  EXPECT_EQ(Shared()->id, 7);
  EXPECT_EQ(Shared()->id_type, MediaID::IdType::kNativePickerSession);
  EXPECT_TRUE(system_picker_.closed.empty());
}

TEST_F(DesktopCaptureTest, ACancelInMacOSIsANo) {
  Ask();
  EXPECT_EQ(Reply("approve", "screen"), SHAAR_OK);
  std::move(system_picker_.created).Run(7);
  std::move(system_picker_.ended).Run();
  EXPECT_EQ(Refused(), CaptureError::PERMISSION_DENIED_BY_USER);
  EXPECT_EQ(system_picker_.closed.size(), 1u);
  Ask();
  EXPECT_TRUE(Refused());
}

TEST_F(DesktopCaptureTest, GivesALateChoiceToNobody) {
  Ask();
  EXPECT_EQ(Reply("approve", "window"), SHAAR_OK);
  std::move(system_picker_.created).Run(7);
  Load(kSite);
  // The person chose before the page could be told.
  std::move(system_picker_.chosen).Run(7);
  EXPECT_TRUE(Refused());
  ASSERT_EQ(system_picker_.closed.size(), 1u);
  EXPECT_EQ(system_picker_.closed[0].id, 7);
}

TEST_F(DesktopCaptureTest, KeepsThePickerOfMacOSForItsFirstRequest) {
  Ask();
  EXPECT_EQ(Reply("approve", "window"), SHAAR_OK);
  std::move(system_picker_.created).Run(7);
  // The page stops asking, and the picker is still on the screen.
  picker_.reset();

  Ask();
  EXPECT_EQ(Reply("approve", "window"), SHAAR_CONFLICT);
  EXPECT_TRUE(Refused());
  EXPECT_EQ(system_picker_.opened.size(), 1u);

  std::move(system_picker_.chosen).Run(7);
  EXPECT_FALSE(Shared());
  EXPECT_EQ(system_picker_.closed.size(), 1u);

  Ask();
  EXPECT_EQ(Reply("approve", "window"), SHAAR_OK);
  EXPECT_EQ(system_picker_.opened.size(), 2u);
}

TEST_F(DesktopCaptureTest, WaitsForAnAnswerOfMacOSOnlySomeMinutes) {
  Ask();
  EXPECT_EQ(Reply("approve", "window"), SHAAR_OK);
  std::move(system_picker_.created).Run(7);
  task_environment()->FastForwardBy(base::Minutes(5));
  EXPECT_EQ(Refused(), CaptureError::PERMISSION_DENIED_BY_USER);
  EXPECT_EQ(system_picker_.closed.size(), 1u);
  auto late = std::move(system_picker_.chosen);

  Click();
  Ask();
  EXPECT_EQ(Reply("approve", "window"), SHAAR_OK);
  std::move(late).Run(7);
  EXPECT_FALSE(Shared());
  EXPECT_FALSE(Refused());
}

TEST_F(DesktopCaptureTest, TakesWindowNumbersOnlyWithoutThePickerOfMacOS) {
  Ask();
  EXPECT_EQ(Reply("approve", "window:42:0"), SHAAR_PERMISSION_DENIED);
  EXPECT_TRUE(Refused());

  StartEngine(/*use_system_capture_picker=*/false);
  Ask();
  EXPECT_EQ(sent().back().payload.FindBool("systemPicker"), false);
  EXPECT_EQ(Reply("approve", "window:42:0"), SHAAR_OK);
  ASSERT_TRUE(Shared());
  EXPECT_EQ(Shared()->id, 42);
  EXPECT_EQ(Shared()->id_type, MediaID::IdType::kPlatformNative);

  Ask();
  EXPECT_EQ(Reply("approve", "window"), SHAAR_PERMISSION_DENIED);
  EXPECT_TRUE(system_picker_.opened.empty());
}

TEST_F(DesktopCaptureTest, ReadsNoOtherTokens) {
  for (const char* token :
       {"", "tab", "tab:7:0", "window:0:0", "window:07:0", "window:42",
        "screen:-1:0", "tab:22222222-2222-4222-8222-222222222222:1"}) {
    Ask();
    EXPECT_EQ(Reply("approve", token), SHAAR_PERMISSION_DENIED) << token;
    EXPECT_TRUE(Refused());
  }
}

TEST_F(DesktopCaptureTest, EndsAQuestionOnlyForItsOwnProfile) {
  Ask();
  EXPECT_FALSE(CancelForProfile(engine(), "other profile", LastID()));
  EXPECT_TRUE(CancelForProfile(engine(), "profile", LastID()));
  EXPECT_TRUE(Refused());
}

TEST_F(DesktopCaptureTest, TakesEveryAnswerOnlyOnceAndFromItsOwnTab) {
  Ask();
  const std::string id = LastID();
  EXPECT_EQ(Resolve(engine(), other_tab().window, other_tab().tab, id,
                    "approve", kOtherTabToken, false),
            SHAAR_CANCELLED);
  EXPECT_TRUE(Refused());

  Ask();
  EXPECT_EQ(Reply("approve", kOtherTabToken), SHAAR_OK);
  EXPECT_EQ(Reply("approve", kOtherTabToken), SHAAR_NOT_FOUND);
}

TEST_F(DesktopCaptureTest, TakesAnAnswerInsideTheEvent) {
  AnswerInside(base::BindLambdaForTesting(
      [&] { EXPECT_EQ(Reply("approve", kOtherTabToken), SHAAR_OK); }));
  Ask();
  EXPECT_TRUE(Shared());

  AnswerInside(base::BindLambdaForTesting(
      [&] { EXPECT_EQ(Reply("cancel"), SHAAR_OK); }));
  Ask();
  EXPECT_EQ(Refused(), CaptureError::PERMISSION_DENIED_BY_USER);
  EXPECT_FALSE(picker_);
  task_environment()->RunUntilIdle();
  EXPECT_EQ(LastKind(), "desktopCaptureRequested");
}

TEST_F(DesktopCaptureTest, ShowsTheTabOfAFloatingWindowOnlyForAnOpenQuestion) {
  tab().selected = false;
  content::RenderFrameHostTester::For(main_rfh())->SimulateUserActivation();
  Ask();
  EXPECT_EQ(shown().size(), 1u);
  EXPECT_EQ(Reply("cancel"), SHAAR_OK);
  Click();

  content::RenderFrameHostTester::For(main_rfh())->SimulateUserActivation();
  AnswerInside(base::BindLambdaForTesting([&] { Reply("cancel"); }));
  Ask();
  EXPECT_TRUE(Refused());
  EXPECT_EQ(shown().size(), 1u);
}

// Chromium's own queue in front of our question.
class SharingQueueTest : public DesktopCaptureTest {
 protected:
  class Factory final : public DesktopMediaPickerFactory {
   public:
    std::unique_ptr<DesktopMediaPicker> CreatePicker(
        const content::MediaStreamRequest* request) override {
      return desktop_capture::CreatePicker(*request);
    }
    std::vector<std::unique_ptr<DesktopMediaList>> CreateMediaList(
        const std::vector<ListType>& types,
        content::WebContents*,
        DesktopMediaList::WebContentsFilter) override {
      return FakeLists(types);
    }
  };

  void Send(content::RenderFrameHost* frame, int number) {
    handler_.HandleRequest(web_contents(), Request(frame, Wish(), number),
                           base::DoNothing(), nullptr);
  }
  void Withdraw(content::RenderFrameHost* frame, int number) {
    handler_.UpdateMediaRequestState(
        frame->GetProcess()->GetDeprecatedID(), frame->GetRoutingID(), number,
        StreamType::DISPLAY_VIDEO_CAPTURE, content::MEDIA_REQUEST_STATE_CLOSING);
    task_environment()->RunUntilIdle();
  }

  DisplayMediaAccessHandler handler_{std::make_unique<Factory>(),
                                     /*display_notification=*/false};
};

TEST_F(SharingQueueTest, TheNextRequestGetsItsTurn) {
  content::RenderFrameHost* frame = AddFrame("https://site.test/frame");
  Send(frame, 1);
  Send(main_rfh(), 2);
  Send(main_rfh(), 3);
  EXPECT_EQ(sent().size(), 1u);

  Withdraw(frame, 1);
  ASSERT_EQ(sent().size(), 3u);
  EXPECT_EQ(sent()[1].Text("kind"), "desktopCaptureDismissed");
  EXPECT_EQ(sent()[2].Text("kind"), "desktopCaptureRequested");
  EXPECT_NE(sent()[2].Text("frameID"), sent()[0].Text("frameID"));

  // One that waits goes away without a sign, and the open one stays.
  Withdraw(main_rfh(), 3);
  EXPECT_EQ(sent().size(), 3u);
}

TEST_F(SharingQueueTest, AnswersInsideTheEventEndAllThatWait) {
  Send(main_rfh(), 1);
  AnswerInside(base::BindLambdaForTesting([&] { Reply("approve", "no tab"); }));
  Send(main_rfh(), 2);
  Send(main_rfh(), 3);
  EXPECT_EQ(sent().size(), 1u);
  EXPECT_EQ(Reply("approve", "no tab"), SHAAR_PERMISSION_DENIED);
  task_environment()->RunUntilIdle();
  EXPECT_EQ(sent().size(), 3u);
  EXPECT_EQ(LastKind(), "desktopCaptureRequested");
}

TEST_F(SharingQueueTest, ANoCountsForAllThatWait) {
  Send(main_rfh(), 1);
  Send(main_rfh(), 2);
  Send(AddFrame("https://site.test/frame"), 3);
  EXPECT_EQ(Reply("cancel"), SHAAR_OK);
  task_environment()->RunUntilIdle();
  EXPECT_EQ(sent().size(), 1u);
}

}  // namespace
}  // namespace shaar::desktop_capture
