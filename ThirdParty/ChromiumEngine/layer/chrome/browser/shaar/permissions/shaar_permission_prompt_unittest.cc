// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/permissions/shaar_permission_prompt.h"

#include <memory>
#include <optional>
#include <utility>
#include <vector>

#include "base/memory/weak_ptr.h"
#include "base/time/time.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/custom_handlers/protocol_handler_registry_factory.h"
#include "chrome/browser/shaar/permissions/shaar_asking_page_test_support.h"
#include "chrome/test/base/testing_profile.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/common/content_settings.h"
#include "components/custom_handlers/protocol_handler.h"
#include "components/custom_handlers/protocol_handler_registry.h"
#include "components/permissions/permission_request_data.h"
#include "components/permissions/permission_request_id.h"
#include "components/permissions/test/mock_permission_prompt_delegate.h"
#include "components/permissions/test/mock_permission_request.h"
#include "content/public/browser/permission_descriptor_util.h"
#include "content/public/test/browser_task_environment.h"
#include "content/public/test/test_renderer_host.h"
#include "testing/gmock/include/gmock/gmock.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "third_party/blink/public/common/permissions/permission_utils.h"

namespace shaar::permissions {
namespace {

TEST(ShaarPermissionPromptTest, MapsLocationNotificationAndMidiRequests) {
  EXPECT_EQ(PermissionKindForRequestType(
                ::permissions::RequestType::kGeolocation),
            "location");
  EXPECT_EQ(PermissionKindForRequestType(
                ::permissions::RequestType::kNotifications),
            "notifications");
  EXPECT_EQ(PermissionKindForRequestType(
                ::permissions::RequestType::kMidiSysex),
            "midi");
}

TEST(ShaarPermissionPromptTest, AsksForThisMacAndForTheLocalNetworkSeparately) {
  EXPECT_EQ(PermissionKindForRequestType(
                ::permissions::RequestType::kLoopbackNetwork),
            "loopbackNetwork");
  EXPECT_EQ(PermissionKindForRequestType(
                ::permissions::RequestType::kLocalNetwork),
            "localNetwork");
}

class ShaarPermissionRefusalTest : public content::RenderViewHostTestHarness {};

TEST_F(ShaarPermissionRefusalTest, RefusesAKindWithoutAQuestionAtOnce) {
  constexpr auto kUnknown = ::permissions::RequestType::kIdleDetection;
  ASSERT_FALSE(PermissionKindForRequestType(kUnknown));
  std::vector<std::unique_ptr<::permissions::PermissionRequest>> requests;
  requests.push_back(
      std::make_unique<::permissions::MockPermissionRequest>(kUnknown));
  ::testing::NiceMock<::permissions::MockPermissionPromptDelegate> delegate;
  base::WeakPtrFactory<::permissions::PermissionPrompt::Delegate> weak_factory(
      &delegate);
  ON_CALL(delegate, Requests).WillByDefault(::testing::ReturnRef(requests));
  ON_CALL(delegate, GetWeakPtr).WillByDefault([&] {
    return weak_factory.GetWeakPtr();
  });
  EXPECT_CALL(delegate, Accept).Times(0);
  EXPECT_CALL(delegate, SetPromptShown).Times(0);
  EXPECT_CALL(delegate, Dismiss).Times(1);

  const auto prompt = CreateEmbedderPrompt(web_contents(), &delegate);
  ASSERT_TRUE(prompt);
  task_environment()->RunUntilIdle();
}

FrameSnapshot BoundFrame() {
  return FrameSnapshot{"0123456789ABCDEF0123456789ABCDEF", true, true, 42};
}

TEST(ShaarPermissionPromptTest, FrameBindingFailsWhenTheFrameChanges) {
  const FrameSnapshot stored = BoundFrame();
  EXPECT_TRUE(FrameStillBound(stored, stored));

  FrameSnapshot other_token = stored;
  other_token.token = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
  EXPECT_FALSE(FrameStillBound(stored, other_token));

  FrameSnapshot inactive = stored;
  inactive.active = false;
  EXPECT_FALSE(FrameStillBound(stored, inactive));

  FrameSnapshot other_contents = stored;
  other_contents.same_contents = false;
  EXPECT_FALSE(FrameStillBound(stored, other_contents));

  FrameSnapshot other_navigation = stored;
  other_navigation.navigation_id = 43;
  EXPECT_FALSE(FrameStillBound(stored, other_navigation));

  FrameSnapshot missing;
  EXPECT_FALSE(FrameStillBound(missing, missing));
}

TEST(ShaarPermissionPromptTest, PrivateGrantsDoNotPersist) {
  EXPECT_EQ(PersistenceFor(PermissionDecision::kDismiss, true, true, false, false),
            GrantPersistence::kDismiss);
  EXPECT_EQ(PersistenceFor(PermissionDecision::kBlock, true, true, false, false),
            GrantPersistence::kDeny);
  EXPECT_EQ(PersistenceFor(PermissionDecision::kAllow, false, true, false, false),
            GrantPersistence::kDismiss);
  EXPECT_EQ(PersistenceFor(PermissionDecision::kBlock, false, true, false, false),
            GrantPersistence::kDismiss);
  EXPECT_EQ(PersistenceFor(PermissionDecision::kAllow, true, true, false, false),
            GrantPersistence::kThisVisit);
  EXPECT_EQ(PersistenceFor(PermissionDecision::kAllow, true, true, true, false),
            GrantPersistence::kThisVisit);
  EXPECT_EQ(PersistenceFor(PermissionDecision::kAllow, true, true, false, true),
            GrantPersistence::kPrivateProtocol);
  EXPECT_NE(PersistenceFor(PermissionDecision::kAllow, true, true, false, true),
            GrantPersistence::kProfile);
  EXPECT_NE(PersistenceFor(PermissionDecision::kAllow, true, true, false, true),
            GrantPersistence::kThisVisit);
  EXPECT_EQ(PersistenceFor(PermissionDecision::kAllow, true, false, true, false),
            GrantPersistence::kThisVisit);
  EXPECT_EQ(PersistenceFor(PermissionDecision::kAllow, true, false, false, false),
            GrantPersistence::kProfile);
  EXPECT_EQ(PersistenceFor(PermissionDecision::kAllow, true, false, false, true),
            GrantPersistence::kProfile);
}

TEST(ShaarPermissionPromptTest, ReloadOrDetachDropsTheRequest) {
  const FrameSnapshot stored = BoundFrame();
  EXPECT_FALSE(FrameLeftTheRequest(stored, stored, false, false));
  EXPECT_FALSE(FrameLeftTheRequest(stored, stored, true, false));

  FrameSnapshot reloaded = stored;
  reloaded.navigation_id = 43;
  EXPECT_TRUE(FrameLeftTheRequest(stored, reloaded, false, false));
  EXPECT_FALSE(FrameLeftTheRequest(stored, reloaded, true, false));

  EXPECT_TRUE(FrameLeftTheRequest(stored, stored, false, true));

  FrameSnapshot inactive = stored;
  inactive.active = false;
  EXPECT_TRUE(FrameLeftTheRequest(stored, inactive, false, false));

  FrameSnapshot other = stored;
  other.token = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";
  other.navigation_id = 99;
  EXPECT_FALSE(FrameLeftTheRequest(stored, other, false, false));
  EXPECT_FALSE(FrameLeftTheRequest(stored, other, false, true));

  FrameSnapshot missing;
  EXPECT_FALSE(FrameLeftTheRequest(missing, missing, false, true));
}

TEST(ShaarPermissionPromptTest, PrivateProfileGrantIsNotPersisted) {
  EXPECT_FALSE(GrantIsPersisted(GrantPersistence::kDismiss));
  EXPECT_FALSE(GrantIsPersisted(GrantPersistence::kDeny));
  EXPECT_FALSE(GrantIsPersisted(GrantPersistence::kThisVisit));
  EXPECT_FALSE(GrantIsPersisted(GrantPersistence::kPrivateProtocol));
  EXPECT_TRUE(GrantIsPersisted(GrantPersistence::kProfile));

  EXPECT_FALSE(GrantIsPersisted(
      PersistenceFor(PermissionDecision::kAllow, true, true, false, false)));
  EXPECT_FALSE(GrantIsPersisted(
      PersistenceFor(PermissionDecision::kAllow, true, true, true, false)));
  EXPECT_FALSE(GrantIsPersisted(
      PersistenceFor(PermissionDecision::kAllow, true, true, false, true)));
  EXPECT_FALSE(GrantIsPersisted(
      PersistenceFor(PermissionDecision::kAllow, true, true, true, true)));
  EXPECT_FALSE(GrantIsPersisted(
      PersistenceFor(PermissionDecision::kDismiss, true, true, false, false)));
  EXPECT_FALSE(GrantIsPersisted(
      PersistenceFor(PermissionDecision::kBlock, true, true, false, false)));

  EXPECT_FALSE(GrantIsPersisted(
      PersistenceFor(PermissionDecision::kAllow, true, false, true, false)));
  EXPECT_TRUE(GrantIsPersisted(
      PersistenceFor(PermissionDecision::kAllow, true, false, false, false)));
  EXPECT_TRUE(GrantIsPersisted(
      PersistenceFor(PermissionDecision::kAllow, true, false, false, true)));
}

TEST(ShaarPermissionPromptTest, AppendedPermissionWasNotShownAndCannotBeGranted) {
  const std::vector<std::string> shown = {"camera"};
  const std::vector<std::string> current = {"camera", "location"};
  const std::vector<std::string> same_kinds_different_order = {
      "location", "camera"};

  EXPECT_FALSE(ShownPermissionsMatch(shown, current));
  EXPECT_TRUE(ShownPermissionsMatch(current, same_kinds_different_order));
  EXPECT_TRUE(ShownPermissionsMatch(shown, shown));
  // A new request of an already listed kind still changes what Allow would
  // resolve, even though the visible kind set is unchanged.
  EXPECT_FALSE(ShownRequestCountMatches(1, 2));
}

TEST(ShaarPermissionPromptTest, OTRDecisionLeavesParentPermissionStoresAlone) {
  content::BrowserTaskEnvironment task_environment;
  TestingProfile profile;
  Profile* otr = profile.GetPrimaryOTRProfile(/*create_if_needed=*/true);
  ASSERT_NE(otr, nullptr);

  auto* parent_settings = HostContentSettingsMapFactory::GetForProfile(&profile);
  auto* otr_settings = HostContentSettingsMapFactory::GetForProfile(otr);
  ASSERT_NE(parent_settings, nullptr);
  ASSERT_NE(otr_settings, nullptr);

  const ContentSettingsType type = ContentSettingsType::GEOLOCATION;
  const GURL origin("https://permission.example.test/");
  parent_settings->SetContentSettingDefaultScope(
      origin, origin, type, CONTENT_SETTING_ASK);
  const ContentSetting parent_default_before =
      parent_settings->GetDefaultContentSetting(type);
  const ContentSetting parent_site_before =
      parent_settings->GetContentSetting(origin, origin, type);
  const ContentSetting otr_default_before =
      otr_settings->GetDefaultContentSetting(type);
  const ContentSetting otr_site_before =
      otr_settings->GetContentSetting(origin, origin, type);

  auto* registry_factory =
      ProtocolHandlerRegistryFactory::GetInstance();
  registry_factory->SetTestingFactoryAndUse(
      &profile,
      ProtocolHandlerRegistryFactory::GetDefaultFactory());
  registry_factory->SetTestingFactoryAndUse(
      otr,
      ProtocolHandlerRegistryFactory::GetDefaultFactory());
  auto* parent_registry =
      ProtocolHandlerRegistryFactory::GetForBrowserContext(
          &profile);
  auto* otr_registry =
      ProtocolHandlerRegistryFactory::GetForBrowserContext(
          otr);
  ASSERT_NE(parent_registry, nullptr);
  ASSERT_NE(otr_registry, nullptr);
  ASSERT_NE(parent_registry, otr_registry);
  parent_registry->OnDenyRegisterProtocolHandler(
      custom_handlers::ProtocolHandler::CreateProtocolHandler(
          "web+shaartest", GURL("https://handler.example.test/?%s")));
  const size_t parent_protocol_handlers_before =
      parent_registry->GetHandlersFor("web+shaartest").size();

  ::testing::StrictMock<::permissions::MockPermissionPromptDelegate> delegate;
  EXPECT_CALL(delegate, AcceptThisTime(::testing::_)).Times(1);
  const GrantPersistence location_persistence = DecideGrant(
      &delegate, PermissionDecision::kAllow, true, otr->IsOffTheRecord(), false,
      false, std::monostate{});
  ASSERT_EQ(location_persistence, GrantPersistence::kThisVisit);

  EXPECT_EQ(parent_settings->GetDefaultContentSetting(type),
            parent_default_before);
  EXPECT_EQ(parent_settings->GetContentSetting(origin, origin, type),
            parent_site_before);
  EXPECT_EQ(otr_settings->GetDefaultContentSetting(type), otr_default_before);
  EXPECT_EQ(otr_settings->GetContentSetting(origin, origin, type),
            otr_site_before);
  EXPECT_EQ(parent_registry->GetHandlersFor("web+shaartest").size(),
            parent_protocol_handlers_before);

  EXPECT_CALL(delegate, Accept(::testing::_)).Times(1);
  const GrantPersistence protocol_persistence = DecideGrant(
      &delegate, PermissionDecision::kAllow, true, otr->IsOffTheRecord(), false,
      true, std::monostate{});
  ASSERT_EQ(protocol_persistence, GrantPersistence::kPrivateProtocol);
  EXPECT_EQ(parent_registry->GetHandlersFor("web+shaartest").size(),
            parent_protocol_handlers_before);
}

TEST(ShaarPermissionPromptTest, NotNowDismissesWhileBlockDenies) {
  ::testing::StrictMock<::permissions::MockPermissionPromptDelegate> delegate;
  EXPECT_CALL(delegate, Dismiss(::testing::_)).Times(2);
  EXPECT_CALL(delegate, Deny(::testing::_)).Times(1);

  EXPECT_EQ(DecideGrant(&delegate, PermissionDecision::kDismiss, true, false,
                        false, false, std::monostate{}),
            GrantPersistence::kDismiss);
  EXPECT_EQ(DecideGrant(&delegate, PermissionDecision::kBlock, false, false,
                        false, false, std::monostate{}),
            GrantPersistence::kDismiss);
  EXPECT_EQ(DecideGrant(&delegate, PermissionDecision::kBlock, true, false,
                        false, false, std::monostate{}),
            GrantPersistence::kDeny);
}

// A page that asks to send notifications. The manager of Chromium is a stand-in
// that writes down the answer and takes the question away, as the real one
// does.
class PermissionQuestionTest : public AskingPageTest {
 protected:
  void SetUp() override {
    AskingPageTest::SetUp();
    ON_CALL(delegate_, Requests).WillByDefault(::testing::ReturnRef(requests_));
    ON_CALL(delegate_, GetRequestingOrigin)
        .WillByDefault(::testing::Return(GURL("https://site.test/")));
    ON_CALL(delegate_, GetWeakPtr).WillByDefault([this] {
      return weak_factory_.GetWeakPtr();
    });
    ON_CALL(delegate_, Accept).WillByDefault([this] { End(Answer::kAllow); });
    ON_CALL(delegate_, Dismiss).WillByDefault([this] {
      End(Answer::kDismiss);
    });
  }

  void TearDown() override {
    prompt_.reset();
    requests_.clear();
    AskingPageTest::TearDown();
  }

  enum class Answer { kAllow, kDismiss };

  void Ask() {
    requests_.push_back(std::make_unique<::permissions::MockPermissionRequest>(
        std::make_unique<::permissions::PermissionRequestData>(
            content::PermissionDescriptorUtil::
                CreatePermissionDescriptorForPermissionType(
                    blink::PermissionType::NOTIFICATIONS),
            ::permissions::PermissionRequestID(
                main_rfh(),
                ::permissions::PermissionRequestID::RequestLocalId(1)),
            /*user_gesture=*/true, GURL("https://site.test/"),
            GURL("https://site.test/"))));
    prompt_ = CreateEmbedderPrompt(web_contents(), &delegate_);
    task_environment()->RunUntilIdle();
  }

  std::optional<bool> Allow() {
    return ResolveWebsitePermission(engine(), web_contents(), LastID(),
                                    PermissionDecision::kAllow);
  }

  const std::optional<Answer>& answer() const { return answer_; }

 private:
  void End(Answer answer) {
    answer_ = answer;
    prompt_.reset();
  }

  std::vector<std::unique_ptr<::permissions::PermissionRequest>> requests_;
  ::testing::NiceMock<::permissions::MockPermissionPromptDelegate> delegate_;
  std::unique_ptr<::permissions::PermissionPrompt> prompt_;
  std::optional<Answer> answer_;
  base::WeakPtrFactory<::permissions::PermissionPrompt::Delegate> weak_factory_{
      &delegate_};
};

TEST_F(PermissionQuestionTest, WaitsBehindAnotherSpaceForItsAnswer) {
  tab().selected = false;
  Ask();
  EXPECT_EQ(LastKind(), "websitePermissionRequested");
  EXPECT_FALSE(answer());

  tab().selected = true;
  EXPECT_EQ(Allow(), true);
  EXPECT_EQ(answer(), Answer::kAllow);
}

TEST_F(PermissionQuestionTest, NobodyAllowsWhatIsNotInFront) {
  tab().selected = false;
  Ask();
  EXPECT_EQ(Allow(), false);
  EXPECT_EQ(answer(), Answer::kDismiss);
}

TEST_F(PermissionQuestionTest, RunsOutOnlyInFront) {
  tab().selected = false;
  Ask();
  task_environment()->FastForwardBy(base::Hours(1));
  EXPECT_FALSE(answer());

  tab().selected = true;
  task_environment()->FastForwardBy(base::Seconds(100));
  EXPECT_FALSE(answer());

  // Every return gives the person the whole time again.
  tab().selected = false;
  task_environment()->FastForwardBy(base::Minutes(1));
  tab().selected = true;
  task_environment()->FastForwardBy(base::Seconds(100));
  EXPECT_FALSE(answer());
  task_environment()->FastForwardBy(base::Seconds(30));
  EXPECT_EQ(answer(), Answer::kDismiss);
}

TEST_F(PermissionQuestionTest, StaysOpenWhenThePageChangesItsAddress) {
  Ask();
  ChangeAddress("https://site.test/call/2");
  EXPECT_EQ(Allow(), true);
  EXPECT_EQ(answer(), Answer::kAllow);
}

TEST_F(PermissionQuestionTest, AsksNobodyInAWindowWithASession) {
  tab().session_id = "session-1";
  Ask();
  EXPECT_TRUE(sent().empty());
  EXPECT_EQ(answer(), Answer::kDismiss);
}

}  // namespace
}  // namespace shaar::permissions
