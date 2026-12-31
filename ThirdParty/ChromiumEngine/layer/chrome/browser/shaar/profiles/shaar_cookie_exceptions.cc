// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/profiles/shaar_cookie_exceptions.h"

#include <algorithm>
#include <vector>

#include "base/strings/strcat.h"
#include "base/time/time.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/common/content_settings_constraints.h"
#include "net/base/schemeful_site.h"
#include "url/gurl.h"

namespace shaar::profiles {
namespace {

constexpr auto kCookies = ContentSettingsType::COOKIES;
constexpr auto kSession = content_settings::mojom::SessionModel::USER_SESSION;

// Chromium restores session rules after a crash. Reserve a distinct expiry for
// these grants so refresh can recognize retired pairs without treating every
// session permission as ours. Renew at startup, never extend a user's rule.
constexpr auto kGrantLifetime = base::Days(90) + base::Seconds(1);

std::vector<CookieException> ProductExceptions() {
  // Teams sign-in and silent renewal:
  // https://learn.microsoft.com/en-us/troubleshoot/microsoftteams/teams-sign-in/sign-in-loop
  // https://learn.microsoft.com/en-us/entra/identity-platform/msal-js-sso
  // https://learn.microsoft.com/en-us/microsoft-365/enterprise/urls-and-ip-address-ranges
  constexpr std::string_view kTeamsSites[] = {
      "teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft"};
  constexpr std::string_view kTeamsDomains[] = {
      "microsoft.com",       "cloud.microsoft",     "microsoftonline.com",
      "teams.skype.com",     "teams.microsoft.com", "sfbassets.com",
      "skypeforbusiness.com"};
  std::vector<CookieException> exceptions;
  for (auto top : kTeamsSites) {
    for (auto domain : kTeamsDomains)
      exceptions.push_back({domain, top});
  }
  return exceptions;
}

struct Scope {
  explicit Scope(CookieException pair)
      : primary(ContentSettingsPattern::FromString(
            base::StrCat({"https://[*.]", pair.embedded_domain}))),
        secondary(ContentSettingsPattern::FromURLNoWildcard(
            GURL(base::StrCat({"https://", pair.top_host})))) {}

  bool Matches(const ContentSettingPatternSource& rule) const {
    return rule.primary_pattern == primary &&
           rule.secondary_pattern == secondary;
  }

  ContentSettingsPattern primary;
  ContentSettingsPattern secondary;
};

bool IsProductGrant(const ContentSettingPatternSource& rule,
                    base::span<const CookieException> known) {
  return rule.source == content_settings::mojom::ProviderType::kPrefProvider &&
         rule.GetContentSetting() == CONTENT_SETTING_ALLOW &&
         rule.metadata.session_model() == kSession &&
         rule.metadata.lifetime() == kGrantLifetime &&
         std::ranges::any_of(
             known, [&](auto pair) { return Scope(pair).Matches(rule); });
}

void AddGrant(HostContentSettingsMap* settings,
              const ContentSettingsForOneType& existing,
              CookieException pair) {
  const GURL top(base::StrCat({"https://", pair.top_host}));
  const GURL embedded(base::StrCat({"https://", pair.embedded_domain}));
  // Same-site requests need no exception to third-party blocking.
  if (net::SchemefulSite::IsSameSite(top, embedded))
    return;
  const Scope scope(pair);
  if (!scope.primary.IsValid() || !scope.secondary.IsValid())
    return;
  for (const auto& rule : existing) {
    if (scope.Matches(rule))
      return;
    if (rule.GetContentSetting() == CONTENT_SETTING_BLOCK &&
        rule.primary_pattern.Matches(embedded) &&
        rule.secondary_pattern.Matches(top)) {
      return;
    }
  }
  content_settings::ContentSettingConstraints constraints;
  constraints.set_session_model(kSession);
  constraints.set_lifetime(kGrantLifetime);
  settings->SetContentSettingCustomScope(scope.primary, scope.secondary,
                                         kCookies, CONTENT_SETTING_ALLOW,
                                         constraints);
}

}  // namespace

void RefreshCookieExceptions(Profile* profile,
                             base::span<const CookieException> active,
                             base::span<const CookieException> retired) {
  if (profile->IsOffTheRecord())
    return;
  auto* settings = HostContentSettingsMapFactory::GetForProfile(profile);
  for (const auto& rule : settings->GetSettingsForOneType(kCookies, kSession)) {
    if (IsProductGrant(rule, active) || IsProductGrant(rule, retired)) {
      settings->SetContentSettingCustomScope(rule.primary_pattern,
                                             rule.secondary_pattern, kCookies,
                                             CONTENT_SETTING_DEFAULT);
    }
  }
  const auto existing = settings->GetSettingsForOneType(kCookies);
  for (const auto& pair : active)
    AddGrant(settings, existing, pair);
}

void ApplyCookieExceptions(Profile* profile) {
  const auto known = ProductExceptions();
  // Keep the catalog for cleanup even if the active list becomes empty.
  const base::span<const CookieException> active = known;
  RefreshCookieExceptions(profile, active, known);
}

}  // namespace shaar::profiles
