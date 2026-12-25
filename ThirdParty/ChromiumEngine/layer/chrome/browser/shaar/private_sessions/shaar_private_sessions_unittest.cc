// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/private_sessions/shaar_private_sessions.h"
#include "chrome/browser/shaar/private_sessions/shaar_private_sessions_module.h"
#include "chrome/browser/shaar/private_sessions/shaar_private_trackers.h"

#include <memory>
#include <string>
#include <tuple>
#include <vector>

#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "chrome/browser/content_settings/cookie_settings_factory.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/renderer_preferences_util.h"
#include "chrome/browser/ui/browser_window/test/mock_browser_window_interface.h"
#include "chrome/common/pref_names.h"
#include "chrome/test/base/testing_profile.h"
#include "components/content_settings/core/browser/cookie_settings.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/common/content_settings.h"
#include "components/content_settings/core/common/pref_names.h"
#include "components/prefs/pref_service.h"
#include "content/public/test/browser_task_environment.h"
#include "content/public/browser/storage_partition_config.h"
#include "base/functional/callback_helpers.h"
#include "base/memory/weak_ptr.h"
#include "base/functional/bind.h"
#include "base/test/bind.h"
#include "base/test/values_test_util.h"
#include "base/time/time.h"
#include "mojo/public/cpp/system/data_pipe_utils.h"
#include "net/base/isolation_info.h"
#include "net/cookies/cookie_setting_override.h"
#include "net/cookies/site_for_cookies.h"
#include "net/traffic_annotation/network_traffic_annotation_test_helper.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/weak_wrapper_shared_url_loader_factory.h"
#include "services/network/public/cpp/url_loader_factory_builder.h"
#include "services/network/test/test_url_loader_client.h"
#include "services/network/test/test_url_loader_factory.h"

#include "testing/gtest/include/gtest/gtest.h"
#include "third_party/blink/public/common/renderer_preferences/renderer_preferences.h"
#include "third_party/blink/public/mojom/peerconnection/webrtc_ip_handling_policy.mojom.h"

namespace shaar {
namespace {

class PrivateSessionRegistryTest : public testing::Test {
 protected:
  content::BrowserTaskEnvironment task_environment_;
};

// The URLLoader command pipe and URLLoaderClient response pipe are independent.
// A network loader may close its command pipe before queued response messages
// have reached this proxy. Only the response pipe can establish completion.
TEST_F(PrivateSessionRegistryTest, TrackerProxyDrainsResponseAfterLoaderCloses) {
  TestingProfile profile;
  Profile* otr = profile.GetPrimaryOTRProfile(/*create_if_needed=*/true);
  ASSERT_EQ(TrackerProtection().SetRules(&profile, "proxy-test", {"tracker.example"}),
            SHAAR_OK);
  base::ScopedClosureRunner remove_rules(base::BindOnce(
      [](Profile* parent) { TrackerProtection().RemoveProfile(parent); }, &profile));
  network::TestURLLoaderFactory upstream(/*observe_loader_requests=*/true);
  network::URLLoaderFactoryBuilder builder;
  InstallPrivateTrackerFactory(otr, net::IsolationInfo(), builder);
  auto factory = std::move(builder).Finish(upstream.GetSafeWeakWrapper());
  network::TestURLLoaderClient client;
  mojo::Remote<network::mojom::URLLoader> loader;
  network::ResourceRequest request;
  request.url = GURL("http://127.0.0.1/private-document");
  factory->CreateLoaderAndStart(loader.BindNewPipeAndPassReceiver(), 1, 0,
                               request, client.CreateRemote(),
                               net::MutableNetworkTrafficAnnotationTag(TRAFFIC_ANNOTATION_FOR_TESTS));
  task_environment_.RunUntilIdle();
  ASSERT_EQ(upstream.pending_requests()->size(), 1u);
  auto& pending = upstream.pending_requests()->front();
  pending.test_url_loader.reset();
  task_environment_.RunUntilIdle();
  EXPECT_FALSE(client.has_received_completion());
  const std::string body = "<!doctype html><body>private document ready</body>";
  upstream.SimulateResponseForPendingRequest(request.url.spec(), body);
  task_environment_.RunUntilIdle();
  ASSERT_TRUE(client.has_received_response());
  ASSERT_TRUE(client.has_received_completion());
  EXPECT_EQ(client.completion_status().error_code, net::OK);
  std::string received;
  EXPECT_TRUE(mojo::BlockingCopyToString(client.response_body_release(), &received));
  EXPECT_EQ(received, body);
}

TEST_F(PrivateSessionRegistryTest, TrackerProxyFailsWhenResponsePipeDisconnects) {
  TestingProfile profile;
  Profile* otr = profile.GetPrimaryOTRProfile(/*create_if_needed=*/true);
  ASSERT_EQ(TrackerProtection().SetRules(&profile, "proxy-test", {"tracker.example"}),
            SHAAR_OK);
  base::ScopedClosureRunner remove_rules(base::BindOnce(
      [](Profile* parent) { TrackerProtection().RemoveProfile(parent); }, &profile));
  network::TestURLLoaderFactory upstream(/*observe_loader_requests=*/true);
  network::URLLoaderFactoryBuilder builder;
  InstallPrivateTrackerFactory(otr, net::IsolationInfo(), builder);
  auto factory = std::move(builder).Finish(upstream.GetSafeWeakWrapper());
  network::TestURLLoaderClient client;
  mojo::Remote<network::mojom::URLLoader> loader;
  network::ResourceRequest request;
  request.url = GURL("http://127.0.0.1/private-document");
  factory->CreateLoaderAndStart(loader.BindNewPipeAndPassReceiver(), 1, 0,
                               request, client.CreateRemote(),
                               net::MutableNetworkTrafficAnnotationTag(TRAFFIC_ANNOTATION_FOR_TESTS));
  task_environment_.RunUntilIdle();
  ASSERT_EQ(upstream.pending_requests()->size(), 1u);
  upstream.pending_requests()->front().client.reset();
  task_environment_.RunUntilIdle();
  ASSERT_TRUE(client.has_received_completion());
  EXPECT_EQ(client.completion_status().error_code, net::ERR_ABORTED);
}

struct CapturedEvent {
  uint64_t sequence;
  shaar_event_kind kind;
  std::string profile_id;
  std::string session_id;
  std::string payload;
};

void CaptureEvent(void* context, const shaar_event* event) {
  auto* events = static_cast<std::vector<CapturedEvent>*>(context);
  events->push_back({event->sequence, event->kind,
                     std::string(event->profile_id.data, event->profile_id.size),
                     std::string(event->session_id.data, event->session_id.size),
                     std::string(event->payload_json.data,
                                 event->payload_json.size)});
}

TEST_F(PrivateSessionRegistryTest, SameParentLeasesSharePrimaryOTRUntilLastClose) {
  TestingProfile profile;
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* first = nullptr;
  EXPECT_EQ(registry.Open(&profile, "profile-a", "session-a", &first), SHAAR_OK);
  ASSERT_NE(first, nullptr);
  EXPECT_TRUE(first->otr->IsOffTheRecord());
  EXPECT_TRUE(content::StoragePartitionConfig::CreateDefault(first->otr.get())
                  .in_memory());
  EXPECT_FALSE(content::StoragePartitionConfig::CreateDefault(&profile)
                   .in_memory());
  PrivateSessionRegistry::Session* second = nullptr;
  EXPECT_EQ(registry.Open(&profile, "profile-a", "session-a", &second), SHAAR_OK);
  EXPECT_EQ(first, second);
  PrivateSessionRegistry::Session* other = nullptr;
  EXPECT_EQ(registry.Open(&profile, "profile-a", "session-b", &other),
            SHAAR_OK);
  ASSERT_NE(other, nullptr);
  EXPECT_NE(first, other);
  EXPECT_EQ(first->otr.get(), other->otr.get());
  EXPECT_EQ(first->otr.get(), profile.GetPrimaryOTRProfile(false));
  EXPECT_EQ(first->open_handles, 2u);
  EXPECT_TRUE(registry.Close(first));
  EXPECT_NE(registry.Find(&profile, "session-a"), nullptr);
  EXPECT_TRUE(registry.Close(second));
  EXPECT_EQ(registry.Find(&profile, "session-a"), nullptr);
  ASSERT_TRUE(other->otr);
  EXPECT_EQ(profile.GetPrimaryOTRProfile(false), other->otr.get());
  EXPECT_TRUE(registry.Close(other));
  EXPECT_FALSE(profile.HasAnyOffTheRecordProfile());
}

TEST_F(PrivateSessionRegistryTest, RejectsWrongParentAndRetiredSessionIDs) {
  TestingProfile first_profile;
  TestingProfile second_profile;
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  EXPECT_EQ(registry.Open(&first_profile, "profile-a", "session-a", &session),
            SHAAR_OK);
  ASSERT_NE(session, nullptr);
  PrivateSessionRegistry::Session* wrong_profile = nullptr;
  EXPECT_EQ(registry.Open(&second_profile, "profile-b", "session-a",
                          &wrong_profile),
            SHAAR_WRONG_PROFILE);
  EXPECT_EQ(wrong_profile, nullptr);
  EXPECT_TRUE(registry.Close(session));
  EXPECT_EQ(registry.Open(&first_profile, "profile-a", "session-a",
                          &wrong_profile),
            SHAAR_CONFLICT);
}

TEST_F(PrivateSessionRegistryTest, DefersRetirementUntilChildrenClose) {
  TestingProfile profile;
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "session-a", &session),
            SHAAR_OK);
  ASSERT_NE(session, nullptr);
  ASSERT_TRUE(registry.RetainChild(session));
  EXPECT_TRUE(registry.Close(session));
  EXPECT_EQ(registry.Find(&profile, "session-a"), nullptr);
  EXPECT_TRUE(registry.ReleaseChild(session));
  EXPECT_EQ(registry.Open(&profile, "profile-a", "session-a", &session),
            SHAAR_CONFLICT);
}

TEST_F(PrivateSessionRegistryTest,
       ExternalOTRDestructionDoesNotDoubleDestroyAtLeaseRetirement) {
  TestingProfile profile;
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "session-a", &session),
            SHAAR_OK);
  ASSERT_NE(session, nullptr);
  Profile* otr = profile.GetPrimaryOTRProfile(false);
  ASSERT_NE(otr, nullptr);
  ASSERT_TRUE(registry.RetainChild(session));

  profile.DestroyOffTheRecordProfile(otr);
  EXPECT_FALSE(session->otr);
  Profile* resolved = nullptr;
  EXPECT_FALSE(registry.Resolve(session, nullptr, &resolved, nullptr, nullptr));
  EXPECT_EQ(resolved, nullptr);
  EXPECT_EQ(registry.Find(&profile, "session-a"), nullptr);
  EXPECT_FALSE(registry.RetainChild(session));
  PrivateSessionRegistry::Session* retry = nullptr;
  EXPECT_EQ(registry.Open(&profile, "profile-a", "session-a", &retry),
            SHAAR_CONFLICT);
  EXPECT_EQ(retry, nullptr);
  EXPECT_EQ(profile.GetPrimaryOTRProfile(false), nullptr);
  EXPECT_TRUE(registry.Close(session));
  EXPECT_TRUE(registry.ReleaseChild(session));
  EXPECT_FALSE(registry.ReleaseChild(session));
  EXPECT_EQ(profile.GetPrimaryOTRProfile(false), nullptr);
}

TEST_F(PrivateSessionRegistryTest, StaleLeasesNeverBindToReplacementPrimaryOTR) {
  TestingProfile profile;
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* first = nullptr;
  PrivateSessionRegistry::Session* second = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "session-a", &first), SHAAR_OK);
  ASSERT_EQ(registry.Open(&profile, "profile-a", "session-b", &second), SHAAR_OK);
  ASSERT_TRUE(registry.RetainChild(first));
  ASSERT_EQ(TrackerProtection().SetAllowance(first->otr.get(),
                                            "https://site.example", true),
            SHAAR_OK);
  profile.DestroyOffTheRecordProfile(profile.GetPrimaryOTRProfile(false));
  PrivateSessionRegistry::Session* replacement = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "session-c", &replacement),
            SHAAR_OK);
  Profile* current = profile.GetPrimaryOTRProfile(false);
  ASSERT_NE(current, nullptr);
  EXPECT_FALSE(TrackerProtection().Allowance(current, "https://site.example"));
  EXPECT_FALSE(registry.Resolve(first, nullptr, nullptr, nullptr, nullptr));
  EXPECT_FALSE(registry.Resolve(second, nullptr, nullptr, nullptr, nullptr));
  EXPECT_TRUE(registry.Close(first));
  EXPECT_TRUE(registry.ReleaseChild(first));
  Profile* resolved = nullptr;
  ASSERT_TRUE(registry.Resolve(replacement, nullptr, &resolved, nullptr, nullptr));
  EXPECT_EQ(resolved, current);
  EXPECT_TRUE(registry.Close(replacement));
  EXPECT_EQ(profile.GetPrimaryOTRProfile(false), nullptr);
  EXPECT_TRUE(registry.Close(second));
  EXPECT_EQ(profile.GetPrimaryOTRProfile(false), nullptr);
}

TEST_F(PrivateSessionRegistryTest, ResolvesLiveSessionAndRetainsWindowLease) {
  TestingProfile profile;
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session *session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "session-a", &session),
            SHAAR_OK);
  Profile *parent = nullptr;
  Profile *otr = nullptr;
  std::string_view profile_id;
  std::string_view session_id;
  ASSERT_TRUE(
      registry.Resolve(session, &parent, &otr, &profile_id, &session_id));
  EXPECT_EQ(parent, &profile);
  EXPECT_EQ(otr, profile.GetPrimaryOTRProfile(false));
  EXPECT_EQ(profile_id, "profile-a");
  EXPECT_EQ(session_id, "session-a");
  ASSERT_TRUE(registry.RetainChild(session));
  ASSERT_TRUE(registry.Close(session));
  EXPECT_FALSE(
      registry.Resolve(session, &parent, &otr, &profile_id, &session_id));
  EXPECT_NE(profile.GetPrimaryOTRProfile(false), nullptr);
  ASSERT_TRUE(registry.ReleaseChild(session));
  EXPECT_EQ(profile.GetPrimaryOTRProfile(false), nullptr);
}

TEST_F(PrivateSessionRegistryTest, CookieSettingsStayOnPrivateProfile) {
  TestingProfile profile;
  Profile *otr = profile.GetPrimaryOTRProfile(true);
  ASSERT_NE(otr, nullptr);
  bool allowed = true;
  EXPECT_EQ(
      PrivateCookieSetting(otr, "https://example.test", true, false, &allowed),
      SHAAR_OK);
  EXPECT_FALSE(allowed);
  EXPECT_EQ(
      PrivateCookieSetting(otr, "https://example.test", false, false, &allowed),
      SHAAR_OK);
  EXPECT_FALSE(allowed);
  EXPECT_EQ(PrivateCookieSetting(&profile, "https://example.test", false, false,
                                 &allowed),
            SHAAR_WRONG_PROFILE);
  EXPECT_EQ(PrivateCookieSetting(otr, "https://example.test/path", true, true,
                                 &allowed),
            SHAAR_INVALID_ARGUMENT);
  profile.DestroyOffTheRecordProfile(otr);
}

TEST_F(PrivateSessionRegistryTest, GlobalCookiesAndStorageDefaultIsOTROnly) {
  TestingProfile profile;
  auto* normal = HostContentSettingsMapFactory::GetForProfile(&profile);
  ASSERT_NE(normal, nullptr);
  const GURL inherited_site("https://allowed.example.test/");
  normal->SetContentSettingDefaultScope(inherited_site, inherited_site,
                                        ContentSettingsType::COOKIES,
                                        CONTENT_SETTING_ALLOW);
  const ContentSetting before =
      normal->GetDefaultContentSetting(ContentSettingsType::COOKIES);
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-a", &session),
            SHAAR_OK);
  auto* private_settings =
      HostContentSettingsMapFactory::GetForProfile(session->otr.get());
  ASSERT_NE(private_settings, nullptr);
  const GURL other_site("https://unrelated.example.test/");
  EXPECT_EQ(private_settings->GetContentSetting(other_site, other_site,
                                                 ContentSettingsType::COOKIES),
            CONTENT_SETTING_BLOCK);
  EXPECT_EQ(private_settings->GetContentSetting(inherited_site, inherited_site,
                                                ContentSettingsType::COOKIES),
            CONTENT_SETTING_BLOCK);
  EXPECT_EQ(normal->GetDefaultContentSetting(ContentSettingsType::COOKIES), before);
  EXPECT_TRUE(registry.Close(session));
}

// Whether `site` may save on a page of `page`, as Chromium decides it.
bool MaySave(Profile* profile, const char* site, const char* page) {
  return CookieSettingsFactory::GetForProfile(profile)->IsFullCookieAccessAllowed(
      GURL(site), net::SiteForCookies::FromUrl(GURL(page)),
      url::Origin::Create(GURL(page)), net::CookieSettingOverrides(),
      /*cookie_partition_key=*/std::nullopt);
}

constexpr char kShop[] = "https://shop.example/";
constexpr char kOther[] = "https://other.example/";

TEST_F(PrivateSessionRegistryTest, WebsitesSaveOnlyAfterTheSessionWasToldToKeep) {
  TestingProfile profile;
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-a", &session),
            SHAAR_OK);
  Profile* otr = session->otr.get();
  EXPECT_FALSE(MaySave(otr, kShop, kShop));
  base::DictValue status =
      base::test::ParseJsonDict(PrivateProfilePrivacyStatus(otr));
  EXPECT_EQ(*status.FindString("globalCookies"), "block");
  EXPECT_EQ(status.FindBool("thirdPartyCookiesBlocked"), true);

  ASSERT_EQ(SetPrivateSiteData(otr, /*keep=*/true), SHAAR_OK);
  EXPECT_TRUE(MaySave(otr, kShop, kShop));
  EXPECT_FALSE(MaySave(otr, kOther, kShop));
  status = base::test::ParseJsonDict(PrivateProfilePrivacyStatus(otr));
  EXPECT_EQ(*status.FindString("globalCookies"), "allow");
  EXPECT_EQ(status.FindBool("thirdPartyCookiesBlocked"), true);
  EXPECT_EQ(status.FindBool("httpsOnly"), true);
  EXPECT_EQ(status.FindBool("referrersEnabled"), false);

  ASSERT_EQ(SetPrivateSiteData(otr, /*keep=*/false), SHAAR_OK);
  EXPECT_FALSE(MaySave(otr, kShop, kShop));
  EXPECT_TRUE(registry.Close(session));
}

TEST_F(PrivateSessionRegistryTest, KeepingWebsiteDataChangesNoOrdinaryProfile) {
  TestingProfile profile;
  auto* normal = HostContentSettingsMapFactory::GetForProfile(&profile);
  const int mode = profile.GetPrefs()->GetInteger(prefs::kCookieControlsMode);
  const size_t rules =
      normal->GetSettingsForOneType(ContentSettingsType::COOKIES).size();
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-a", &session),
            SHAAR_OK);
  ASSERT_EQ(SetPrivateSiteData(session->otr.get(), /*keep=*/true), SHAAR_OK);
  EXPECT_EQ(SetPrivateSiteData(&profile, /*keep=*/true), SHAAR_WRONG_PROFILE);
  EXPECT_EQ(profile.GetPrefs()->GetInteger(prefs::kCookieControlsMode), mode);
  EXPECT_EQ(normal->GetSettingsForOneType(ContentSettingsType::COOKIES).size(),
            rules);
  EXPECT_EQ(normal->GetDefaultContentSetting(ContentSettingsType::STORAGE_ACCESS),
            CONTENT_SETTING_ASK);
  EXPECT_TRUE(registry.Close(session));
}

// Chromium blocks cookies of other companies in the primary OTR profile whatever
// the ordinary windows do. So allowing them there does not make a session strict.
TEST_F(PrivateSessionRegistryTest, WebsitesSaveWhateverOrdinaryWindowsDoWithOtherCompanies) {
  using Mode = content_settings::CookieControlsMode;
  for (const Mode mode :
       {Mode::kOff, Mode::kIncognitoOnly, Mode::kBlockThirdParty}) {
    SCOPED_TRACE(static_cast<int>(mode));
    TestingProfile profile;
    profile.GetPrefs()->SetInteger(prefs::kCookieControlsMode,
                                   static_cast<int>(mode));
    EXPECT_EQ(MaySave(&profile, kOther, kShop), mode != Mode::kBlockThirdParty);
    PrivateSessionRegistry registry;
    PrivateSessionRegistry::Session* session = nullptr;
    ASSERT_EQ(registry.Open(&profile, "profile-a", "private-a", &session),
              SHAAR_OK);
    Profile* otr = session->otr.get();
    EXPECT_EQ(SetPrivateSiteData(otr, /*keep=*/true), SHAAR_OK);
    EXPECT_TRUE(MaySave(otr, kShop, kShop));
    EXPECT_FALSE(MaySave(otr, kOther, kShop));
    EXPECT_EQ(profile.GetPrefs()->GetInteger(prefs::kCookieControlsMode),
              static_cast<int>(mode));
    EXPECT_TRUE(registry.Close(session));
  }
}

TEST_F(PrivateSessionRegistryTest, RulesOfTheOrdinaryProfileOnlyMakeItStricter) {
  TestingProfile profile;
  auto* normal = HostContentSettingsMapFactory::GetForProfile(&profile);
  const GURL shop(kShop);
  const GURL other(kOther);
  const GURL blocked("https://blocked.example/");
  normal->SetContentSettingDefaultScope(
      other, other, ContentSettingsType::COOKIES, CONTENT_SETTING_ALLOW);
  normal->SetContentSettingDefaultScope(
      blocked, blocked, ContentSettingsType::COOKIES, CONTENT_SETTING_BLOCK);
  normal->SetContentSettingDefaultScope(
      other, shop, ContentSettingsType::STORAGE_ACCESS, CONTENT_SETTING_ALLOW);
  ASSERT_TRUE(MaySave(&profile, kOther, kShop));

  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-a", &session),
            SHAAR_OK);
  Profile* otr = session->otr.get();
  ASSERT_EQ(SetPrivateSiteData(otr, /*keep=*/true), SHAAR_OK);
  EXPECT_TRUE(MaySave(otr, kOther, kOther));
  EXPECT_FALSE(MaySave(otr, kOther, kShop));
  EXPECT_FALSE(MaySave(otr, "https://blocked.example/", "https://blocked.example/"));
  EXPECT_EQ(HostContentSettingsMapFactory::GetForProfile(otr)->GetContentSetting(
                other, shop, ContentSettingsType::STORAGE_ACCESS),
            CONTENT_SETTING_BLOCK);

  // A rule that is made while the private window is open does not reach it.
  normal->SetContentSettingDefaultScope(
      GURL("https://late.example/"), GURL("https://late.example/"),
      ContentSettingsType::COOKIES, CONTENT_SETTING_ALLOW);
  EXPECT_FALSE(MaySave(otr, "https://late.example/", kShop));
  EXPECT_TRUE(registry.Close(session));
}

// Whether websites may save or not, and from the start of the session.
class SavingOnPagesOfOthersTest
    : public PrivateSessionRegistryTest,
      public testing::WithParamInterface<
          std::tuple<ContentSettingsType, /*keep=*/bool>> {};

TEST_P(SavingOnPagesOfOthersTest, HasOneAnswerForEveryWebsite) {
  const auto [type, keep] = GetParam();
  TestingProfile profile;
  auto* normal = HostContentSettingsMapFactory::GetForProfile(&profile);
  const GURL shop(kShop);
  const GURL allowed(kOther);
  const GURL allowed_later("https://late.example/");
  const GURL blocked("https://blocked.example/");
  const GURL unknown("https://unknown.example/");
  const GURL without_tls("http://plain.example/");
  normal->SetContentSettingDefaultScope(allowed, shop, type,
                                        CONTENT_SETTING_ALLOW);
  normal->SetContentSettingDefaultScope(blocked, shop, type,
                                        CONTENT_SETTING_BLOCK);

  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-a", &session),
            SHAAR_OK);
  Profile* otr = session->otr.get();
  EXPECT_EQ(ConfigurePrivateProfile(otr), SHAAR_OK);
  // Without this call nobody has told the session anything about website data.
  if (keep)
    ASSERT_EQ(SetPrivateSiteData(otr, /*keep=*/true), SHAAR_OK);
  normal->SetContentSettingDefaultScope(allowed_later, shop, type,
                                        CONTENT_SETTING_ALLOW);
  const size_t rules = normal->GetSettingsForOneType(type).size();

  auto* settings = HostContentSettingsMapFactory::GetForProfile(otr);
  for (const GURL& website :
       {allowed, allowed_later, blocked, unknown, without_tls}) {
    SCOPED_TRACE(website.spec());
    EXPECT_EQ(settings->GetContentSetting(website, shop, type),
              CONTENT_SETTING_BLOCK);
    EXPECT_EQ(settings->GetContentSetting(website, without_tls, type),
              CONTENT_SETTING_BLOCK);
  }

  // The ordinary windows go on as before.
  EXPECT_EQ(normal->GetContentSetting(allowed, shop, type),
            CONTENT_SETTING_ALLOW);
  EXPECT_EQ(normal->GetContentSetting(allowed_later, shop, type),
            CONTENT_SETTING_ALLOW);
  EXPECT_EQ(normal->GetContentSetting(blocked, shop, type),
            CONTENT_SETTING_BLOCK);
  EXPECT_EQ(normal->GetContentSetting(unknown, shop, type),
            CONTENT_SETTING_ASK);
  EXPECT_TRUE(registry.Close(session));
  EXPECT_EQ(normal->GetSettingsForOneType(type).size(), rules);
}

INSTANTIATE_TEST_SUITE_P(
    All,
    SavingOnPagesOfOthersTest,
    testing::Combine(
        testing::Values(ContentSettingsType::STORAGE_ACCESS,
                        ContentSettingsType::TOP_LEVEL_STORAGE_ACCESS),
        testing::Bool()));

TEST_F(PrivateSessionRegistryTest, AWebsiteIsBlockedAndAllowedAgainWhileOthersKeep) {
  TestingProfile profile;
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-a", &session),
            SHAAR_OK);
  Profile* otr = session->otr.get();
  ASSERT_EQ(SetPrivateSiteData(otr, /*keep=*/true), SHAAR_OK);
  bool allowed = true;
  ASSERT_EQ(PrivateCookieSetting(otr, "https://shop.example", true, false, &allowed),
            SHAAR_OK);
  EXPECT_FALSE(allowed);
  EXPECT_FALSE(MaySave(otr, kShop, kShop));
  EXPECT_TRUE(MaySave(otr, kOther, kOther));
  ASSERT_EQ(PrivateCookieSetting(otr, "https://shop.example", true, true, &allowed),
            SHAAR_OK);
  EXPECT_TRUE(allowed);
  EXPECT_TRUE(MaySave(otr, kShop, kShop));
  EXPECT_FALSE(MaySave(otr, kShop, kOther));
  EXPECT_TRUE(registry.Close(session));
}

TEST_F(PrivateSessionRegistryTest, AnotherSessionStartsStrictAndEachProfileIsAlone) {
  TestingProfile first_profile;
  TestingProfile second_profile;
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* first = nullptr;
  PrivateSessionRegistry::Session* second = nullptr;
  ASSERT_EQ(registry.Open(&first_profile, "profile-a", "private-a", &first),
            SHAAR_OK);
  ASSERT_EQ(registry.Open(&second_profile, "profile-b", "private-b", &second),
            SHAAR_OK);
  ASSERT_EQ(SetPrivateSiteData(first->otr.get(), /*keep=*/true), SHAAR_OK);
  EXPECT_FALSE(MaySave(second->otr.get(), kShop, kShop));
  EXPECT_TRUE(registry.Close(first));
  EXPECT_TRUE(registry.Close(second));
  EXPECT_FALSE(first_profile.HasAnyOffTheRecordProfile());

  ASSERT_EQ(registry.Open(&first_profile, "profile-a", "private-c", &first),
            SHAAR_OK);
  EXPECT_FALSE(MaySave(first->otr.get(), kShop, kShop));
  EXPECT_TRUE(registry.Close(first));
}

TEST_F(PrivateSessionRegistryTest, PrivatePermissionsDenyWithoutPromptOrNormalMutation) {
  TestingProfile profile;
  auto* normal = HostContentSettingsMapFactory::GetForProfile(&profile);
  const GURL site("https://previously-allowed.example.test/");
  const ContentSettingsType types[] = {
      ContentSettingsType::MEDIASTREAM_CAMERA,
      ContentSettingsType::MEDIASTREAM_MIC,
      ContentSettingsType::GEOLOCATION,
      ContentSettingsType::NOTIFICATIONS};
  for (auto type : types) {
    normal->SetDefaultContentSetting(type, CONTENT_SETTING_ASK);
    normal->SetContentSettingDefaultScope(site, site, type, CONTENT_SETTING_ALLOW);
  }
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-a", &session), SHAAR_OK);
  auto* settings = HostContentSettingsMapFactory::GetForProfile(session->otr.get());
  for (auto type : types) {
    EXPECT_EQ(settings->GetContentSetting(GURL("https://new.example.test/"),
                                           GURL("https://new.example.test/"), type),
              CONTENT_SETTING_BLOCK);
    EXPECT_EQ(settings->GetContentSetting(site, site, type), CONTENT_SETTING_BLOCK);
    EXPECT_EQ(normal->GetDefaultContentSetting(type), CONTENT_SETTING_ASK);
    EXPECT_EQ(normal->GetContentSetting(site, site, type), CONTENT_SETTING_ALLOW);
  }
  EXPECT_TRUE(registry.Close(session));
}

TEST_F(PrivateSessionRegistryTest, HTTPSOnlyAppliesToOTRProfile) {
  TestingProfile profile;
  profile.GetPrefs()->SetBoolean(prefs::kHttpsOnlyModeEnabled, false);
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-a", &session),
            SHAAR_OK);
  EXPECT_TRUE(session->otr->GetPrefs()->GetBoolean(prefs::kHttpsOnlyModeEnabled));
  EXPECT_FALSE(profile.GetPrefs()->GetBoolean(prefs::kHttpsOnlyModeEnabled));
  EXPECT_TRUE(registry.Close(session));
}

TEST_F(PrivateSessionRegistryTest, AutofillPreferencesAreDisabledOnlyInOTRProfile) {
  TestingProfile profile;
  constexpr const char* kAutofillPrefs[] = {
      "credentials_enable_service", "autofill.profile_enabled",
      "autofill.credit_card_enabled"};
  for (const char* key : kAutofillPrefs)
    profile.GetPrefs()->SetBoolean(key, true);

  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-autofill", &session),
            SHAAR_OK);
  ASSERT_NE(session, nullptr);
  for (const char* key : kAutofillPrefs) {
    EXPECT_FALSE(session->otr->GetPrefs()->GetBoolean(key)) << key;
    EXPECT_TRUE(profile.GetPrefs()->GetBoolean(key)) << key;
  }
  EXPECT_TRUE(registry.Close(session));
}

TEST_F(PrivateSessionRegistryTest, RegularAutofillDefaultsSurvivePrivateSession) {
  TestingProfile profile;
  constexpr const char* kAutofillPrefs[] = {
      "credentials_enable_service", "autofill.profile_enabled",
      "autofill.credit_card_enabled"};
  for (const char* key : kAutofillPrefs)
    ASSERT_TRUE(profile.GetPrefs()->GetBoolean(key)) << key;

  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-defaults", &session),
            SHAAR_OK);
  ASSERT_NE(session, nullptr);
  for (const char* key : kAutofillPrefs) {
    EXPECT_FALSE(session->otr->GetPrefs()->GetBoolean(key)) << key;
    EXPECT_TRUE(profile.GetPrefs()->GetBoolean(key)) << key;
  }
  EXPECT_TRUE(registry.Close(session));
}

TEST_F(PrivateSessionRegistryTest,
       PrivateBrowserInitializationCannotChangeNormalAutofillPreferences) {
  TestingProfile profile;
  constexpr const char* kAutofillPrefs[] = {
      "credentials_enable_service", "autofill.profile_enabled",
      "autofill.credit_card_enabled"};
  for (const char* key : kAutofillPrefs)
    profile.GetPrefs()->SetBoolean(key, true);

  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-browser-init", &session),
            SHAAR_OK);
  ASSERT_NE(session, nullptr);

  // Simulate Autofill initialization in the hidden OTR Browser, which runs
  // after the private session has applied its initial preferences.
  for (const char* key : kAutofillPrefs)
    profile.GetPrefs()->SetBoolean(key, false);

  EXPECT_TRUE(RestorePrivateProfileAutofillPreferences(session->otr.get()));
  for (const char* key : kAutofillPrefs) {
    EXPECT_FALSE(session->otr->GetPrefs()->GetBoolean(key)) << key;
    EXPECT_TRUE(profile.GetPrefs()->GetBoolean(key)) << key;
  }
  EXPECT_TRUE(registry.Close(session));
}

TEST_F(PrivateSessionRegistryTest, WebRTCAndReferrerPrefsStayPrivate) {
  TestingProfile profile;
  profile.GetPrefs()->SetBoolean(prefs::kEnableReferrers, true);
  profile.GetPrefs()->SetString(prefs::kWebRTCIPHandlingPolicy, "default");
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-a", &session),
            SHAAR_OK);
  PrefService* private_prefs = session->otr->GetPrefs();
  EXPECT_FALSE(private_prefs->GetBoolean(prefs::kEnableReferrers));
  EXPECT_EQ(private_prefs->GetString(prefs::kWebRTCIPHandlingPolicy),
            "disable_non_proxied_udp");
  EXPECT_TRUE(private_prefs->GetList(prefs::kWebRTCIPHandlingUrl).empty());
  EXPECT_TRUE(private_prefs->GetList(prefs::kWebRtcLocalIpsAllowedUrls).empty());
  // What each of its pages gets, also after a crash and in a new window.
  blink::RendererPreferences sent;
  renderer_preferences_util::UpdateFromSystemSettings(&sent,
                                                      session->otr.get());
  EXPECT_EQ(sent.webrtc_ip_handling_policy,
            blink::mojom::WebRtcIpHandlingPolicy::kDisableNonProxiedUdp);
  EXPECT_TRUE(sent.webrtc_ip_handling_urls.empty());
  EXPECT_TRUE(profile.GetPrefs()->GetBoolean(prefs::kEnableReferrers));
  EXPECT_EQ(profile.GetPrefs()->GetString(prefs::kWebRTCIPHandlingPolicy),
            "default");
  EXPECT_TRUE(registry.Close(session));
}

TEST_F(PrivateSessionRegistryTest, ExtensionPolicyRejectsOnlyOTRContexts) {
  TestingProfile profile;
  PrivateSessionRegistry registry;
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(&profile, "profile-a", "private-a", &session),
            SHAAR_OK);
  EXPECT_TRUE(PrivateExtensionsDisabled(session->otr.get()));
  EXPECT_FALSE(PrivateExtensionsDisabled(&profile));
  EXPECT_TRUE(registry.Close(session));
}

TEST_F(PrivateSessionRegistryTest,
       TrackerRulesBlockThirdPartyRequestsAndRedirects) {
  TestingProfile profile;
  Profile *otr = profile.GetPrimaryOTRProfile(true);
  ASSERT_NE(otr, nullptr);
  PrivateTrackerProtection protection;
  ASSERT_EQ(protection.SetRules(&profile, "revision-1",
                                {"tracker.example", "metrics.example"}),
            SHAAR_OK);
  const url::Origin top = url::Origin::Create(GURL("https://site.example/"));
  EXPECT_FALSE(protection.ShouldBlock(
      &profile, GURL("https://tracker.example/pixel"), top));
  EXPECT_TRUE(
      protection.ShouldBlock(otr, GURL("https://tracker.example/pixel"), top));
  EXPECT_TRUE(protection.ShouldBlock(
      otr, GURL("https://a.tracker.example/redirect"), top));
  EXPECT_FALSE(
      protection.ShouldBlock(otr, GURL("https://site.example/resource"), top));
  EXPECT_EQ(protection.Status(otr).blocked_requests, 2);
  ASSERT_EQ(protection.SetAllowance(otr, "https://site.example", true),
            SHAAR_OK);
  EXPECT_FALSE(
      protection.ShouldBlock(otr, GURL("https://tracker.example/pixel"), top));
  EXPECT_FALSE(
      protection.ShouldBlock(otr, GURL("https://metrics.example/pixel"), top));
  EXPECT_EQ(protection.Status(otr).blocked_requests, 2);
  profile.DestroyOffTheRecordProfile(otr);
}

TEST_F(PrivateSessionRegistryTest, TrackerRulesRejectMalformedAndAllowWhenUnloaded) {
  TestingProfile profile;
  Profile *otr = profile.GetPrimaryOTRProfile(true);
  ASSERT_NE(otr, nullptr);
  PrivateTrackerProtection protection;
  const url::Origin top = url::Origin::Create(GURL("https://site.example/"));
  EXPECT_FALSE(protection.ShouldBlock(otr, GURL("https://site.example/a"), top));
  EXPECT_EQ(protection.SetRules(&profile, "revision-1", {"bad..domain"}),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(protection.SetRules(&profile, "revision-1", {"tracker.example"}),
            SHAAR_OK);
  EXPECT_EQ(protection.SetRules(&profile, "revision-1", {"other.example"}),
            SHAAR_CONFLICT);
  EXPECT_EQ(protection.SetAllowance(&profile, "https://site.example", true),
            SHAAR_WRONG_PROFILE);
  EXPECT_EQ(protection.SetAllowance(otr, "https://site.example/path", true),
            SHAAR_INVALID_ARGUMENT);
  profile.DestroyOffTheRecordProfile(otr);
}

TEST_F(PrivateSessionRegistryTest, RejectsOTRParentAndEmptyIdentity) {
  TestingProfile profile;
  PrivateSessionRegistry registry;
  Profile* otr = profile.GetPrimaryOTRProfile(/*create_if_needed=*/true);
  ASSERT_NE(otr, nullptr);
  PrivateSessionRegistry::Session* session = nullptr;
  EXPECT_EQ(registry.Open(otr, "profile-a", "session-a", &session),
            SHAAR_WRONG_PROFILE);
  EXPECT_EQ(registry.Open(&profile, "profile-a", "", &session),
            SHAAR_INVALID_ARGUMENT);
}

TEST_F(PrivateSessionRegistryTest, ParentDestructionInvalidatesStaleHandles) {
  PrivateSessionRegistry registry;
  auto profile = std::make_unique<TestingProfile>();
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry.Open(profile.get(), "profile-a", "session-a", &session),
            SHAAR_OK);
  ASSERT_NE(session, nullptr);
  ASSERT_TRUE(registry.RetainChild(session));

  profile.reset();

  EXPECT_EQ(registry.Find(nullptr, "session-a"), nullptr);
  EXPECT_FALSE(registry.Close(session));
  EXPECT_FALSE(registry.ReleaseChild(session));
}

TEST_F(PrivateSessionRegistryTest, ModuleRegistrationExposesDirectHandlers) {
  TestingProfile profile;
  PrivateSessionRegistry sessions;
  ShaarModuleRegistry modules;
  shaar_private_sessions_register(&modules);
  ASSERT_NE(EngineContext().private_sessions, nullptr);
  const auto* handlers = static_cast<const PrivateSessionModuleHandlers*>(
      modules.FindModule(SHAAR_MODULE_PRIVATE_SESSIONS));
  ASSERT_NE(handlers, nullptr);
  PrivateSessionRegistry::Session* session = nullptr;
  EXPECT_EQ(handlers->open(&sessions, &profile, "profile-a", "session-a", &session),
            SHAAR_OK);
  ASSERT_NE(session, nullptr);
  EXPECT_EQ(handlers->close(&sessions, session), SHAAR_OK);
  EXPECT_EQ(handlers->close(&sessions, session), SHAAR_NOT_FOUND);
}

TEST_F(PrivateSessionRegistryTest, EventsRetainParentAndSessionIDsThroughTeardown) {
  TestingProfile profile;
  std::vector<CapturedEvent> events;
  shaar_engine engine;
  engine.on_event = &CaptureEvent;
  engine.event_context = &events;
  auto registry = CreatePrivateSessionRegistry(&engine);
  PrivateSessionRegistry::Session* session = nullptr;
  ASSERT_EQ(registry->Open(&profile, "profile-uuid", "session-uuid", &session),
            SHAAR_OK);
  ASSERT_NE(session, nullptr);
  ASSERT_TRUE(registry->RetainChild(session));
  ASSERT_TRUE(registry->Close(session));
  ASSERT_TRUE(registry->ReleaseChild(session));
  ASSERT_EQ(events.size(), 3u);
  EXPECT_EQ(events[0].sequence, 1u);
  EXPECT_EQ(events[0].kind, SHAAR_EVENT_PRIVATE_SESSION);
  EXPECT_EQ(events[0].profile_id, "profile-uuid");
  EXPECT_EQ(events[0].session_id, "session-uuid");
  EXPECT_NE(events[0].payload.find("privateSession.opened"), std::string::npos);
  EXPECT_NE(events[1].payload.find("privateSession.closing"), std::string::npos);
  EXPECT_NE(events[2].payload.find("privateSession.closed"), std::string::npos);
}

// Stands for the browser of a window. As in Chromium, it first tells everybody
// that it closed, and its deletion is a task of its own.
class ClosingBrowser final
    : public testing::NiceMock<MockBrowserWindowInterface> {
 public:
  explicit ClosingBrowser(Profile* profile) {
    ON_CALL(*this, GetProfile()).WillByDefault(testing::Return(profile));
    ON_CALL(*this, GetWeakPtr()).WillByDefault([this] {
      return weak_factory_.GetWeakPtr();
    });
  }

 private:
  base::WeakPtrFactory<BrowserWindowInterface> weak_factory_{this};
};

// One window of a session that the app has already given up.
class ClosedWindowSessionTest : public testing::Test,
                                public PrivateSessionServices {
 protected:
  void SetUp() override {
    previous_ = EngineContext().private_sessions;
    SetPrivateSessionServices(this);
    static constexpr char kDataRoot[] = ".";
    shaar_config config = {};
    config.size = sizeof(config);
    config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
    config.requested_minor = SHAAR_ENGINE_ABI_MINOR;
    config.data_root = {kDataRoot, sizeof(kDataRoot) - 1};
    config.on_event = [](void*, const shaar_event*) {};
    shaar_error error = {.size = sizeof(shaar_error)};
    ASSERT_EQ(shaar_engine_create(&config, &engine_, &error), SHAAR_OK);
    ASSERT_EQ(Open("session-a", &session_), SHAAR_OK);
    first_profile_ = session_->otr;
    window_ = AddWindow("window-a", &browser_, session_);
  }

  void TearDown() override {
    windows_tabs::StopObservingLifecycle();
    SetPrivateSessionServices(previous_);
    registry_.Shutdown();
    shaar_engine_release(engine_);
  }

  shaar_error_code Open(const std::string& id,
                        PrivateSessionRegistry::Session** session) {
    return registry_.Open(&profile_, "profile-a", id, session);
  }

  shaar_window* AddWindow(const std::string& id,
                          std::unique_ptr<ClosingBrowser>* browser,
                          PrivateSessionRegistry::Session* session) {
    *browser = std::make_unique<ClosingBrowser>(session->otr.get());
    EXPECT_TRUE(registry_.RetainChild(session));
    return windows_tabs::AddPrivateWindowForTesting(
        engine_, reinterpret_cast<shaar_private_session*>(session), id,
        browser->get());
  }

  // The app closes the window, and Chromium reports that its browser closed.
  void CloseWindow(shaar_window* window, ClosingBrowser* browser) {
    EXPECT_TRUE(windows_tabs::Registry().BeginWindowClose(engine_, window));
    windows_tabs::ReportBrowserClosedForTesting(browser);
  }

  void Wait() { task_environment_.FastForwardBy(base::Seconds(1)); }

  // PrivateSessionServices:
  bool Resolve(shaar_engine*, shaar_private_session*, Profile**, Profile**,
               std::string_view*, std::string_view*) override {
    return false;
  }
  bool RetainChild(shaar_engine*, shaar_private_session*) override {
    return false;
  }
  bool ReleaseChild(shaar_engine*, shaar_private_session* handle) override {
    return registry_.ReleaseChild(
        reinterpret_cast<PrivateSessionRegistry::Session*>(handle));
  }

  content::BrowserTaskEnvironment task_environment_{
      base::test::TaskEnvironment::TimeSource::MOCK_TIME};
  TestingProfile profile_;
  base::OnceClosure on_session_ended_;
  PrivateSessionRegistry registry_{
      [this](const std::string&, const std::string&,
             PrivateSessionRegistry::EventState state) {
        if (state == PrivateSessionRegistry::EventState::kClosed &&
            on_session_ended_) {
          std::move(on_session_ended_).Run();
        }
      }};
  shaar_engine* engine_ = nullptr;
  PrivateSessionServices* previous_ = nullptr;
  PrivateSessionRegistry::Session* session_ = nullptr;
  base::WeakPtr<Profile> first_profile_;
  std::unique_ptr<ClosingBrowser> browser_;
  shaar_window* window_ = nullptr;
};

TEST_F(ClosedWindowSessionTest, EndsAfterTheBrowserHoweverLateThatIsDeleted) {
  ASSERT_TRUE(registry_.Close(session_));
  CloseWindow(window_, browser_.get());
  EXPECT_EQ(windows_tabs::Registry().FindWindowOwner(window_), nullptr);
  EXPECT_TRUE(first_profile_);
  Wait();
  EXPECT_TRUE(first_profile_);
  browser_.reset();
  Wait();
  EXPECT_FALSE(first_profile_);
}

TEST_F(ClosedWindowSessionTest, WaitsAlsoWhenTheLastPageEndsAfterTheReport) {
  const uint64_t page = windows_tabs::RegisterTabForTesting(
      engine_, window_, "profile-a", "tab-a");
  ASSERT_NE(page, 0u);
  ASSERT_TRUE(registry_.Close(session_));
  CloseWindow(window_, browser_.get());
  windows_tabs::EndPageForTesting(page);
  windows_tabs::CleanupTabForTesting(page);
  EXPECT_TRUE(first_profile_);
  browser_.reset();
  Wait();
  EXPECT_FALSE(first_profile_);
}

TEST_F(ClosedWindowSessionTest, EndsAtOnceWhenTheBrowserIsGoneAlready) {
  ASSERT_TRUE(registry_.Close(session_));
  windows_tabs::ReportBrowserClosedForTesting(browser_.get());
  browser_.reset();
  windows_tabs::FinalizeWindowForTesting(window_);
  EXPECT_FALSE(first_profile_);
}

TEST_F(ClosedWindowSessionTest, GoesOnWhileItHasAnotherWindow) {
  std::unique_ptr<ClosingBrowser> other_browser;
  shaar_window* other = AddWindow("window-b", &other_browser, session_);
  ASSERT_TRUE(registry_.Close(session_));
  CloseWindow(window_, browser_.get());
  browser_.reset();
  Wait();
  EXPECT_TRUE(first_profile_);
  CloseWindow(other, other_browser.get());
  other_browser.reset();
  Wait();
  EXPECT_FALSE(first_profile_);
}

TEST_F(ClosedWindowSessionTest, NoSessionOpensBeforeTheBrowserIsDeleted) {
  ASSERT_TRUE(registry_.Close(session_));
  CloseWindow(window_, browser_.get());
  PrivateSessionRegistry::Session* next = nullptr;
  EXPECT_EQ(Open("session-b", &next), SHAAR_NOT_READY);
  EXPECT_EQ(next, nullptr);
  EXPECT_TRUE(first_profile_);
  // No other task has run when the app asks again.
  browser_.reset();
  EXPECT_EQ(Open("session-b", &next), SHAAR_OK);
  EXPECT_FALSE(first_profile_);
  EXPECT_TRUE(next->otr);
}

TEST_F(ClosedWindowSessionTest, NoSessionOpensDuringTheReport) {
  static decltype(this) test = nullptr;
  static shaar_error_code answer = SHAAR_OK;
  test = this;
  answer = SHAAR_OK;
  windows_tabs::SetWindowProfileIDForTesting(window_, "profile-a");
  engine_->on_event = [](void*, const shaar_event*) {
    PrivateSessionRegistry::Session* next = nullptr;
    answer = test->Open("session-b", &next);
  };
  ASSERT_TRUE(registry_.Close(session_));
  CloseWindow(window_, browser_.get());
  engine_->on_event = [](void*, const shaar_event*) {};
  EXPECT_EQ(answer, SHAAR_NOT_READY);
  EXPECT_TRUE(first_profile_);
}

TEST_F(ClosedWindowSessionTest, WaitsWithoutKeepingTheMainThreadBusy) {
  ASSERT_TRUE(registry_.Close(session_));
  CloseWindow(window_, browser_.get());
  // This never returns when a task posts itself again at once.
  task_environment_.RunUntilIdle();
  EXPECT_TRUE(first_profile_);
}

TEST_F(ClosedWindowSessionTest, WaitsForAWindowThatClosesWhileASessionEnds) {
  TestingProfile other_profile;
  PrivateSessionRegistry::Session* other = nullptr;
  ASSERT_EQ(registry_.Open(&other_profile, "profile-b", "session-b", &other),
            SHAAR_OK);
  const base::WeakPtr<Profile> second_profile = other->otr;
  std::unique_ptr<ClosingBrowser> other_browser;
  shaar_window* other_window = AddWindow("window-b", &other_browser, other);
  ASSERT_TRUE(registry_.Close(other));
  ASSERT_TRUE(registry_.Close(session_));
  CloseWindow(window_, browser_.get());
  on_session_ended_ = base::BindLambdaForTesting(
      [&] { CloseWindow(other_window, other_browser.get()); });
  browser_.reset();
  Wait();
  EXPECT_FALSE(first_profile_);
  EXPECT_FALSE(on_session_ended_);
  EXPECT_TRUE(second_profile);
  other_browser.reset();
  Wait();
  EXPECT_FALSE(second_profile);
}

// The steps of EngineWillShutDown(). The profile stays for Chromium, which
// deletes it with the profile that it belongs to.
TEST_F(ClosedWindowSessionTest, AShutdownLeavesTheProfileOfTheBrowser) {
  ASSERT_TRUE(registry_.Close(session_));
  CloseWindow(window_, browser_.get());
  windows_tabs::StopObservingLifecycle();
  registry_.Shutdown();
  Wait();
  EXPECT_TRUE(first_profile_);
  browser_.reset();
  Wait();
  EXPECT_TRUE(first_profile_);
}

TEST_F(PrivateSessionRegistryTest, PersistenceOperationsAreRejectedOnlyForPrivateScope) {
  shaar_scope regular = {};
  regular.size = sizeof(regular);
  regular.profile = reinterpret_cast<shaar_profile*>(1);
  shaar_scope private_scope = {};
  private_scope.size = sizeof(private_scope);
  private_scope.private_session = reinterpret_cast<shaar_private_session*>(1);
  EXPECT_EQ(PrivateSessionScopePolicy(private_scope, SHAAR_OP_HISTORY_INSERT),
            SHAAR_PRIVATE_DISALLOWED);
  EXPECT_EQ(PrivateSessionScopePolicy(private_scope, SHAAR_OP_BOOKMARK_APPLY),
            SHAAR_PRIVATE_DISALLOWED);
  EXPECT_EQ(PrivateSessionScopePolicy(private_scope, SHAAR_OP_DOWNLOAD_LIST),
            SHAAR_PRIVATE_DISALLOWED);
  EXPECT_EQ(PrivateSessionScopePolicy(private_scope, SHAAR_OP_SITE_SETTINGS_GET),
            SHAAR_OK);
  EXPECT_EQ(PrivateSessionScopePolicy(regular, SHAAR_OP_HISTORY_INSERT),
            SHAAR_OK);
}

}  // namespace
}  // namespace shaar
