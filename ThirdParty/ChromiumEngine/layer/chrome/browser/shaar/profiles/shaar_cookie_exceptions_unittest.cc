// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/profiles/shaar_cookie_exceptions.h"

#include "base/check.h"
#include "base/time/time.h"
#include "chrome/browser/content_settings/cookie_settings_factory.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/shaar/private_sessions/shaar_private_sessions.h"
#include "chrome/test/base/testing_profile.h"
#include "components/content_settings/core/browser/cookie_settings.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/common/content_settings_constraints.h"
#include "components/content_settings/core/common/pref_names.h"
#include "components/prefs/pref_service.h"
#include "content/public/test/browser_task_environment.h"
#include "net/cookies/canonical_cookie.h"
#include "net/cookies/cookie_inclusion_status.h"
#include "net/cookies/cookie_setting_override.h"
#include "net/cookies/site_for_cookies.h"
#include "services/network/cookie_settings.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace shaar::profiles {
namespace {

constexpr CookieException kPair[] = {{"b.test", "a.test"}};
constexpr char kFrame[] = "https://login.b.test";
constexpr char kTop[] = "https://a.test";

bool CanRead(Profile* profile, const char* frame, const char* top) {
  const GURL page(top);
  return CookieSettingsFactory::GetForProfile(profile)
      ->IsFullCookieAccessAllowed(GURL(frame),
                                  net::SiteForCookies::FromUrl(page),
                                  url::Origin::Create(page),
                                  net::CookieSettingOverrides(), std::nullopt);
}

// Exercise the network service with an unpartitioned cookie, as in a hidden
// frame refreshing a sign-in. No server, account, or live cookie store.
bool FrameCanUseCookie(Profile* profile,
                       const char* top,
                       const char* source = kFrame) {
  const GURL frame(source);
  const auto cookie = net::CanonicalCookie::CreateForTesting(
      frame, "fixture=1; Secure; SameSite=None", base::Time::Now(),
      net::CookieSourceType::kHTTP);
  CHECK(cookie);
  network::CookieSettings settings;
  settings.set_block_third_party_cookies(
      CookieSettingsFactory::GetForProfile(profile)
          ->ShouldBlockThirdPartyCookies());
  settings.set_content_settings(
      ContentSettingsType::COOKIES,
      HostContentSettingsMapFactory::GetForProfile(profile)
          ->GetSettingsForOneType(ContentSettingsType::COOKIES));
  net::CookieInclusionStatus status;
  const auto origin = url::Origin::Create(GURL(top));
  const bool allowed =
      settings.IsCookieAccessible(*cookie, frame, net::SiteForCookies(), origin,
                                  net::CookieSettingOverrides(), &status);
  EXPECT_EQ(allowed, status.IsInclude());
  EXPECT_EQ(allowed, CanRead(profile, source, top));
  return allowed;
}

class CookieExceptionsTest : public testing::Test {
 protected:
  void SetUp() override {
    profile.GetPrefs()->SetInteger(
        prefs::kCookieControlsMode,
        static_cast<int>(
            content_settings::CookieControlsMode::kBlockThirdParty));
  }

  content::BrowserTaskEnvironment environment;
  TestingProfile profile;
};

TEST_F(CookieExceptionsTest, RefreshRemovesRetiredPairs) {
  RefreshCookieExceptions(&profile, kPair);
  EXPECT_TRUE(CanRead(&profile, kFrame, kTop));
  constexpr CookieException replacement[] = {{"b.test", "c.test"}};
  RefreshCookieExceptions(&profile, replacement, kPair);
  EXPECT_FALSE(CanRead(&profile, kFrame, kTop));
  EXPECT_TRUE(CanRead(&profile, kFrame, "https://c.test"));
  RefreshCookieExceptions(&profile, {}, replacement);
  EXPECT_FALSE(CanRead(&profile, kFrame, "https://c.test"));
}

TEST_F(CookieExceptionsTest, ExistingPairSurvivesRefreshAndRemoval) {
  auto* map = HostContentSettingsMapFactory::GetForProfile(&profile);
  const auto primary = ContentSettingsPattern::FromString("https://[*.]b.test");
  const auto top = ContentSettingsPattern::FromURLNoWildcard(GURL(kTop));
  for (auto value : {CONTENT_SETTING_BLOCK, CONTENT_SETTING_ALLOW}) {
    map->SetContentSettingCustomScope(primary, top,
                                      ContentSettingsType::COOKIES, value);
    RefreshCookieExceptions(&profile, kPair);
    EXPECT_EQ(CanRead(&profile, kFrame, kTop), value == CONTENT_SETTING_ALLOW);
    RefreshCookieExceptions(&profile, {}, kPair);
    content_settings::SettingInfo info;
    EXPECT_EQ(map->GetContentSetting(GURL(kFrame), GURL(kTop),
                                     ContentSettingsType::COOKIES, &info),
              value);
    EXPECT_EQ(info.primary_pattern, primary);
    EXPECT_EQ(info.secondary_pattern, top);
  }

  content_settings::ContentSettingConstraints session;
  session.set_session_model(
      content_settings::mojom::SessionModel::USER_SESSION);
  map->SetContentSettingCustomScope(primary, top, ContentSettingsType::COOKIES,
                                    CONTENT_SETTING_ALLOW, session);
  RefreshCookieExceptions(&profile, kPair);
  RefreshCookieExceptions(&profile, {}, kPair);
  EXPECT_TRUE(CanRead(&profile, kFrame, kTop));
}

TEST_F(CookieExceptionsTest, PrivateProfileNeverUsesRegularGrant) {
  ApplyCookieExceptions(&profile);
  const char* frame = "https://login.microsoftonline.com";
  const char* page = "https://teams.microsoft.com";
  ASSERT_TRUE(CanRead(&profile, frame, page));
  Profile* otr = profile.GetPrimaryOTRProfile(true);
  // Private setup must replace the inherited allow in both site data modes.
  ASSERT_TRUE(FrameCanUseCookie(otr, page, frame));
  ASSERT_EQ(ConfigurePrivateProfile(otr), SHAAR_OK);
  EXPECT_FALSE(FrameCanUseCookie(otr, page, frame));
  ASSERT_EQ(SetPrivateSiteData(otr, true), SHAAR_OK);
  EXPECT_TRUE(CanRead(otr, page, page));
  EXPECT_FALSE(FrameCanUseCookie(otr, page, frame));
  EXPECT_TRUE(CanRead(&profile, frame, page));
}

TEST_F(CookieExceptionsTest, OnlyListedHttpsPairsGetAccess) {
  EXPECT_FALSE(FrameCanUseCookie(&profile, kTop));
  RefreshCookieExceptions(&profile, kPair);
  EXPECT_TRUE(FrameCanUseCookie(&profile, kTop));
  EXPECT_FALSE(FrameCanUseCookie(&profile, "https://c.test"));
  EXPECT_FALSE(FrameCanUseCookie(&profile, "https://sub.a.test"));
  EXPECT_FALSE(FrameCanUseCookie(&profile, "http://a.test"));
  EXPECT_FALSE(CanRead(&profile, "http://login.b.test", kTop));
  EXPECT_FALSE(CanRead(&profile, "https://other.test", kTop));
  RefreshCookieExceptions(&profile, {}, kPair);
  EXPECT_FALSE(FrameCanUseCookie(&profile, kTop));

  ApplyCookieExceptions(&profile);
  const char* login = "https://login.microsoftonline.com";
  for (const char* page :
       {"https://teams.microsoft.com", "https://teams.live.com",
        "https://teams.cloud.microsoft"}) {
    EXPECT_TRUE(CanRead(&profile, login, page)) << page;
    EXPECT_FALSE(FrameCanUseCookie(&profile, page));
  }
  EXPECT_FALSE(CanRead(&profile, login, "https://www.microsoft.com"));
  EXPECT_FALSE(CanRead(&profile, login, "https://mail.cloud.microsoft"));
  EXPECT_EQ(
      profile.GetPrefs()->GetInteger(prefs::kCookieControlsMode),
      static_cast<int>(content_settings::CookieControlsMode::kBlockThirdParty));
}

}  // namespace
}  // namespace shaar::profiles
