// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/private_sessions/shaar_private_sessions.h"
#include "chrome/browser/shaar/private_sessions/shaar_private_sessions_module.h"
#include "chrome/browser/shaar/private_sessions/shaar_private_trackers.h"

#include <algorithm>
#include <array>
#include <cstring>
#include <iterator>
#include <map>
#include <pthread.h>
#include <utility>

#include "base/check.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/no_destructor.h"
#include "base/strings/string_util.h"
#include "base/supports_user_data.h"
#include "chrome/common/pref_names.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/content_settings/cookie_settings_factory.h"
#include "chrome/browser/content_settings/host_content_settings_map_factory.h"
#include "chrome/browser/profiles/profile_destroyer.h"
#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/lifecycle/shaar_lifecycle.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/browser_window/public/global_browser_collection.h"
#include "components/content_settings/core/browser/cookie_settings.h"
#include "components/content_settings/core/browser/host_content_settings_map.h"
#include "components/content_settings/core/common/content_settings.h"
#include "components/prefs/pref_service.h"
#include "content/browser/web_contents/web_contents_impl.h"
#include "net/cookies/cookie_setting_override.h"
#include "net/cookies/site_for_cookies.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace shaar {

namespace {

// A queued request can outlive the primary OTR even while its parent is live.
// Never create an OTR here or bind an old handle to a replacement profile.
Profile* CurrentOTR(const PrivateSessionRegistry::Session& session) {
  if (!session.parent || session.parent->ShutdownStarted() || !session.otr)
    return nullptr;
  Profile* current =
      session.parent->GetPrimaryOTRProfile(/*create_if_needed=*/false);
  if (!current || current != session.otr.get() || current->ShutdownStarted())
    return nullptr;
  return current;
}

bool HasLiveOTRBrowserOrWebContents(Profile* otr) {
  if (!otr)
    return false;
  if (g_browser_process && g_browser_process->GetFeatures()) {
    if (auto* collection = GlobalBrowserCollection::GetInstance()) {
      bool has_browser = false;
      collection->ForEach([&](BrowserWindowInterface* bwi) {
        if (bwi && bwi->GetProfile() == otr) {
          has_browser = true;
          return false;
        }
        return true;
      });
      if (has_browser)
        return true;
    }
  }
  for (content::WebContentsImpl* wc :
       content::WebContentsImpl::GetAllWebContents()) {
    if (wc && wc->GetBrowserContext() == otr)
      return true;
  }
  return false;
}

ContentSetting DefaultCookieSetting(HostContentSettingsMap* settings) {
  const GURL probe("https://shaar-privacy.invalid/");
  return settings->GetContentSetting(probe, probe, ContentSettingsType::COOKIES);
}

bool ThirdPartyCookiesBlocked(Profile* otr) {
  auto cookies = CookieSettingsFactory::GetForProfile(otr);
  const GURL page("https://shaar-privacy.invalid/");
  const GURL other("https://shaar-other-company.invalid/");
  return cookies && !cookies->IsFullCookieAccessAllowed(
                        other, net::SiteForCookies::FromUrl(page),
                        url::Origin::Create(page), net::CookieSettingOverrides(),
                        /*cookie_partition_key=*/std::nullopt);
}

// No website may ask to save on the pages of others. Chromium ignores a default
// of an OTR profile for these types. Rules of the OTR profile are found before
// every rule of the ordinary one, also before a rule that is made later. So the
// answer is the same for every website, whatever the ordinary windows allow.
void BlockSavingOnPagesOfOthers(HostContentSettingsMap* settings) {
  for (const auto type : {ContentSettingsType::STORAGE_ACCESS,
                          ContentSettingsType::TOP_LEVEL_STORAGE_ACCESS}) {
    for (const char* websites : {"https://*", "http://*"}) {
      settings->SetContentSettingCustomScope(
          ContentSettingsPattern::FromString(websites),
          ContentSettingsPattern::Wildcard(), type, CONTENT_SETTING_BLOCK);
    }
  }
}

// The websites that the person blocked in the ordinary windows.
void TakeOverBlockedWebsites(Profile* otr, HostContentSettingsMap* settings) {
  auto* ordinary =
      HostContentSettingsMapFactory::GetForProfile(otr->GetOriginalProfile());
  if (!ordinary)
    return;
  const ContentSettingsPattern all = ContentSettingsPattern::Wildcard();
  for (const ContentSettingPatternSource& rule :
       ordinary->GetSettingsForOneType(ContentSettingsType::COOKIES)) {
    const bool is_default =
        rule.primary_pattern == all && rule.secondary_pattern == all;
    if (is_default || rule.GetContentSetting() != CONTENT_SETTING_BLOCK)
      continue;
    settings->SetContentSettingCustomScope(
        rule.primary_pattern, rule.secondary_pattern,
        ContentSettingsType::COOKIES, CONTENT_SETTING_BLOCK);
  }
}

const int kPrivateAutofillPreferenceSnapshotKey = 0;
constexpr std::array<const char*, 3> kPrivateAutofillPreferenceNames = {
    "credentials_enable_service", "autofill.profile_enabled",
    "autofill.credit_card_enabled"};

class PrivateAutofillPreferenceSnapshot final
    : public base::SupportsUserData::Data {
 public:
  explicit PrivateAutofillPreferenceSnapshot(
      std::array<bool, kPrivateAutofillPreferenceNames.size()> values)
      : values(std::move(values)) {}

  std::array<bool, kPrivateAutofillPreferenceNames.size()> values;
};

PrivateAutofillPreferenceSnapshot* GetPrivateAutofillPreferenceSnapshot(
    Profile* otr) {
  auto* snapshot = static_cast<PrivateAutofillPreferenceSnapshot*>(
      otr->GetUserData(&kPrivateAutofillPreferenceSnapshotKey));
  if (snapshot)
    return snapshot;
  Profile* original = otr->GetOriginalProfile();
  PrefService* original_prefs = original ? original->GetPrefs() : nullptr;
  if (!original_prefs)
    return nullptr;
  std::array<bool, kPrivateAutofillPreferenceNames.size()> values;
  for (size_t i = 0; i < values.size(); ++i)
    values[i] = original_prefs->GetBoolean(kPrivateAutofillPreferenceNames[i]);
  auto owned = std::make_unique<PrivateAutofillPreferenceSnapshot>(values);
  snapshot = owned.get();
  otr->SetUserData(&kPrivateAutofillPreferenceSnapshotKey, std::move(owned));
  return snapshot;
}

bool RestoreNormalAutofillPreferences(
    Profile* otr, const PrivateAutofillPreferenceSnapshot& snapshot) {
  Profile* original = otr->GetOriginalProfile();
  PrefService* original_prefs = original ? original->GetPrefs() : nullptr;
  if (!original_prefs)
    return false;
  for (size_t i = 0; i < snapshot.values.size(); ++i) {
    if (original_prefs->GetBoolean(kPrivateAutofillPreferenceNames[i]) !=
        snapshot.values[i]) {
      original_prefs->SetBoolean(kPrivateAutofillPreferenceNames[i],
                                 snapshot.values[i]);
    }
  }
  for (size_t i = 0; i < snapshot.values.size(); ++i) {
    if (original_prefs->GetBoolean(kPrivateAutofillPreferenceNames[i]) !=
        snapshot.values[i]) {
      return false;
    }
  }
  return true;
}

}  // namespace

PrivateSessionRegistry::PrivateSessionRegistry(EventSink event_sink)
    : event_sink_(std::move(event_sink)) {}
PrivateSessionRegistry::~PrivateSessionRegistry() {
  DCHECK_CALLED_ON_VALID_SEQUENCE(sequence_checker_);
  DCHECK(sessions_.empty());
}

shaar_error_code PrivateSessionRegistry::Open(
    Profile* parent,
    const std::string& profile_id,
    const std::string& session_id,
    Session** out) {
  DCHECK_CALLED_ON_VALID_SEQUENCE(sequence_checker_);
  if (!out)
    return SHAAR_INVALID_ARGUMENT;
  *out = nullptr;
  if (!parent || profile_id.empty() || session_id.empty() ||
      !base::IsStringUTF8(profile_id) || !base::IsStringUTF8(session_id))
    return SHAAR_INVALID_ARGUMENT;
  if (parent->IsOffTheRecord() || parent->GetOriginalProfile() != parent)
    return SHAAR_WRONG_PROFILE;
  if (parent->ShutdownStarted())
    return SHAAR_SHUTTING_DOWN;

  auto found = sessions_.find(session_id);
  if (found != sessions_.end()) {
    Session& session = *found->second;
    if (session.parent != parent || session.profile_id != profile_id)
      return SHAAR_WRONG_PROFILE;
    if (session.closing || !CurrentOTR(session))
      return SHAAR_CONFLICT;
    ++session.open_handles;
    *out = &session;
    return SHAAR_OK;
  }
  if (retired_ids_.contains(session_id))
    return SHAAR_CONFLICT;
  // A new session must not get the profile of one that is about to end.
  if (!windows_tabs::EndSessionsOfClosedWindows())
    return SHAAR_NOT_READY;

  const bool already_has_otr =
      parent->GetPrimaryOTRProfile(/*create_if_needed=*/false) != nullptr;
  Profile* otr = parent->GetPrimaryOTRProfile(/*create_if_needed=*/true);
  if (!otr || otr->ShutdownStarted() || !otr->IsOffTheRecord() ||
      otr->GetOriginalProfile() != parent)
    return SHAAR_CHROMIUM_ERROR;

  const shaar_error_code privacy = ConfigurePrivateProfile(otr);
  if (privacy != SHAAR_OK) {
    if (!already_has_otr)
      parent->DestroyOffTheRecordProfile(otr);
    return privacy;
  }

  auto session = std::make_unique<Session>(Session{
      .id = session_id,
      .profile_id = profile_id,
      .parent = parent,
      .otr = otr->GetWeakPtr(),
      .open_handles = 1,
  });
  auto [parent_entry, new_parent] = parent_sessions_.try_emplace(parent);
  if (new_parent)
    parent->AddObserver(this);
  if (!HasOTRLease(otr))
    otr->AddObserver(this);
  Session* handle = session.get();
  storage_.push_back(std::move(session));
  auto [inserted, ok] = sessions_.emplace(session_id, handle);
  CHECK(ok);
  parent_entry->second.insert(session_id);
  Emit(*handle, EventState::kOpened);
  *out = handle;
  return SHAAR_OK;
}

bool PrivateSessionRegistry::Close(Session* session) {
  DCHECK_CALLED_ON_VALID_SEQUENCE(sequence_checker_);
  if (!IsLive(session) || session->open_handles == 0)
    return false;
  --session->open_handles;
  if (session->open_handles == 0) {
    session->closing = true;
    Emit(*session, EventState::kClosing);
  }
  MaybeRetire(session);
  return true;
}

bool PrivateSessionRegistry::RetainChild(Session* session) {
  DCHECK_CALLED_ON_VALID_SEQUENCE(sequence_checker_);
  if (!IsLive(session) || session->closing || !CurrentOTR(*session))
    return false;
  ++session->children;
  return true;
}

bool PrivateSessionRegistry::ReleaseChild(Session* session) {
  DCHECK_CALLED_ON_VALID_SEQUENCE(sequence_checker_);
  if (!IsLive(session) || session->children == 0)
    return false;
  --session->children;
  MaybeRetire(session);
  return true;
}

bool PrivateSessionRegistry::HasOTRLease(Profile* otr) const {
  return std::any_of(sessions_.begin(), sessions_.end(),
                     [otr](const auto& entry) {
                       return entry.second->otr.get() == otr;
                     });
}

void PrivateSessionRegistry::DetachOTR(Profile* otr) {
  otr->RemoveObserver(this);
  TrackerProtection().RemoveProfile(otr);
  // Keep the handles registered so their owners can still close and release.
  for (auto& [id, session] : sessions_) {
    if (session->otr.get() == otr)
      session->otr.reset();
  }
}

void PrivateSessionRegistry::OnProfileWillBeDestroyed(Profile* profile) {
  DCHECK_CALLED_ON_VALID_SEQUENCE(sequence_checker_);
  auto parent = parent_sessions_.find(profile);
  if (parent == parent_sessions_.end()) {
    DetachOTR(profile);
    return;
  }
  profile->RemoveObserver(this);
  TrackerProtection().RemoveProfile(profile);
  std::vector<Session*> retired;
  for (const std::string& session_id : parent->second) {
    auto session = sessions_.find(session_id);
    if (session == sessions_.end())
      continue;
    retired.push_back(session->second);
    session->second->open_handles = 0;
    retired_ids_.insert(session->first);
    session->second->parent = nullptr;
    if (session->second->otr)
      DetachOTR(session->second->otr.get());
    sessions_.erase(session);
  }
  parent_sessions_.erase(parent);
  // Event delivery may synchronously reenter the registry.
  for (Session* session : retired) {
    if (!std::exchange(session->closing, true))
      Emit(*session, EventState::kClosing);
    Emit(*session, EventState::kClosed);
  }
}

void PrivateSessionRegistry::Shutdown() {
  DCHECK_CALLED_ON_VALID_SEQUENCE(sequence_checker_);
  for (const auto& [parent, session_ids] : parent_sessions_) {
    if (parent) {
      parent->RemoveObserver(this);
      TrackerProtection().RemoveProfile(parent);
    }
  }
  for (const auto& [id, session] : sessions_) {
    retired_ids_.insert(id);
    if (session->otr)
      DetachOTR(session->otr.get());
    session->closing = true;
    session->open_handles = 0;
    session->parent = nullptr;
  }
  sessions_.clear();
  parent_sessions_.clear();
}

PrivateSessionRegistry::Session* PrivateSessionRegistry::Find(
    Profile* parent,
    const std::string& session_id) const {
  DCHECK_CALLED_ON_VALID_SEQUENCE(sequence_checker_);
  auto found = sessions_.find(session_id);
  if (found == sessions_.end() || found->second->closing ||
      found->second->parent != parent || !CurrentOTR(*found->second)) {
    return nullptr;
  }
  return found->second;
}

bool PrivateSessionRegistry::Resolve(const Session *session, Profile **parent,
                                     Profile **otr,
                                     std::string_view *profile_id,
                                     std::string_view *session_id) const {
  DCHECK_CALLED_ON_VALID_SEQUENCE(sequence_checker_);
  if (!IsLive(session) || session->closing)
    return false;
  Profile* current = CurrentOTR(*session);
  if (!current)
    return false;
  if (parent)
    *parent = session->parent;
  if (otr)
    *otr = current;
  if (profile_id)
    *profile_id = session->profile_id;
  if (session_id)
    *session_id = session->id;
  return true;
}

shaar_error_code PrivateCookieSetting(Profile *otr, std::string_view origin,
                                      bool set, bool allow, bool *allowed) {
  if (!otr || !otr->IsOffTheRecord())
    return SHAAR_WRONG_PROFILE;
  if (!allowed || origin.empty() || origin.size() > 4096)
    return SHAAR_INVALID_ARGUMENT;
  GURL site{std::string(origin)};
  const GURL canonical = url::Origin::Create(site).GetURL();
  std::string canonical_text = canonical.spec();
  if (!canonical_text.empty() && canonical_text.back() == '/')
    canonical_text.pop_back();
  if (!site.is_valid() || !site.SchemeIsHTTPOrHTTPS() || site.has_username() ||
      site.has_password() || site.has_query() || site.has_ref() ||
      (origin != canonical.spec() && origin != canonical_text))
    return SHAAR_INVALID_ARGUMENT;
  auto *settings = HostContentSettingsMapFactory::GetForProfile(otr);
  if (!settings)
    return SHAAR_NOT_READY;
  if (set) {
    content_settings::SettingInfo info;
    const ContentSetting current = settings->GetContentSetting(
        site, site, ContentSettingsType::COOKIES, &info);
    if (current != CONTENT_SETTING_DEFAULT &&
        info.source != content_settings::SettingSource::kUser)
      return SHAAR_POLICY_BLOCKED;
    ContentSetting value = allow ? CONTENT_SETTING_ALLOW : CONTENT_SETTING_BLOCK;
    // A rule that allows a website also lets it save on the pages of others.
    // Where every website may save, taking the rule away is enough.
    if (allow && DefaultCookieSetting(settings) == CONTENT_SETTING_ALLOW)
      value = CONTENT_SETTING_DEFAULT;
    settings->SetContentSettingDefaultScope(
        site, site, ContentSettingsType::COOKIES, value);
  }
  content_settings::SettingInfo info;
  *allowed =
      settings->GetContentSetting(site, site, ContentSettingsType::COOKIES,
                                  &info) == CONTENT_SETTING_ALLOW;
  return SHAAR_OK;
}

bool RestorePrivateProfileAutofillPreferences(Profile* otr) {
  if (!otr || !otr->IsOffTheRecord())
    return false;
  PrefService* prefs = otr->GetPrefs();
  PrivateAutofillPreferenceSnapshot* snapshot =
      GetPrivateAutofillPreferenceSnapshot(otr);
  if (!prefs || !snapshot)
    return false;
  for (const char* key : kPrivateAutofillPreferenceNames)
    prefs->SetBoolean(key, false);
  return std::all_of(kPrivateAutofillPreferenceNames.begin(),
                     kPrivateAutofillPreferenceNames.end(),
                     [prefs](const char* key) {
                       return !prefs->GetBoolean(key);
                     }) &&
         RestoreNormalAutofillPreferences(otr, *snapshot);
}

bool PrivateSessionRegistry::IsLive(const Session* session) const {
  if (!session)
    return false;
  for (const auto& entry : sessions_) {
    if (entry.second == session)
      return true;
  }
  return false;
}

void PrivateSessionRegistry::Emit(const Session& session, EventState state) {
  if (event_sink_)
    event_sink_(session.profile_id, session.id, state);
}

void PrivateSessionRegistry::MaybeRetire(Session* session) {
  if (!IsLive(session) || !session->closing || session->open_handles != 0 ||
      session->children != 0)
    return;
  retired_ids_.insert(session->id);
  Profile* parent = session->parent;
  auto parent_sessions = parent_sessions_.find(parent);
  CHECK(parent_sessions != parent_sessions_.end());
  parent_sessions->second.erase(session->id);
  sessions_.erase(session->id);
  if (parent_sessions->second.empty()) {
    parent_sessions_.erase(parent_sessions);
    parent->RemoveObserver(this);
    TrackerProtection().RemoveProfile(parent);
  }
  // Stale handles can outlive a replacement OTR's last lease, and vice versa.
  if (session->otr && !HasOTRLease(session->otr.get())) {
    Profile* otr = CurrentOTR(*session);
    DetachOTR(session->otr.get());
    if (otr) {
      if (HasLiveOTRBrowserOrWebContents(otr)) {
        ProfileDestroyer::DestroyOTRProfileWhenAppropriate(otr);
      } else {
        parent->DestroyOffTheRecordProfile(otr);
      }
    }
  }
  session->parent = nullptr;
  session->otr.reset();
  Emit(*session, EventState::kClosed);
}

}  // namespace shaar

namespace shaar {

shaar_error_code ConfigurePrivateProfile(Profile* otr) {
  if (!otr || !otr->IsOffTheRecord())
    return SHAAR_WRONG_PROFILE;
  auto* settings = HostContentSettingsMapFactory::GetForProfile(otr);
  PrefService* prefs = otr->GetPrefs();
  if (!settings || !prefs)
    return SHAAR_NOT_READY;
  settings->SetDefaultContentSetting(ContentSettingsType::COOKIES,
                                     CONTENT_SETTING_BLOCK);
  // Private windows do not offer permission prompts. Otherwise requests wait
  // indefinitely in the hidden Chromium BrowserView instead of the Shaar host.
  for (auto type : {ContentSettingsType::MEDIASTREAM_CAMERA,
                    ContentSettingsType::MEDIASTREAM_MIC,
                    ContentSettingsType::GEOLOCATION,
                    ContentSettingsType::NOTIFICATIONS}) {
    settings->SetDefaultContentSetting(type, CONTENT_SETTING_BLOCK);
  }
  BlockSavingOnPagesOfOthers(settings);
  prefs->SetBoolean(prefs::kHttpsOnlyModeEnabled, true);
  prefs->SetBoolean(prefs::kEnableReferrers, false);
  prefs->SetString(prefs::kWebRTCIPHandlingPolicy,
                   "disable_non_proxied_udp");
  prefs->SetList(prefs::kWebRTCIPHandlingUrl, base::ListValue());
  prefs->SetList(prefs::kWebRtcLocalIpsAllowedUrls, base::ListValue());
  PrivateAutofillPreferenceSnapshot* snapshot =
      GetPrivateAutofillPreferenceSnapshot(otr);
  if (!snapshot)
    return SHAAR_NOT_READY;
  if (!RestorePrivateProfileAutofillPreferences(otr))
    return SHAAR_POLICY_BLOCKED;
  return DefaultCookieSetting(settings) == CONTENT_SETTING_BLOCK &&
                 prefs->GetBoolean(prefs::kHttpsOnlyModeEnabled) &&
                 !prefs->GetBoolean(prefs::kEnableReferrers) &&
                 prefs->GetString(prefs::kWebRTCIPHandlingPolicy) ==
                     "disable_non_proxied_udp" &&
                 prefs->GetList(prefs::kWebRTCIPHandlingUrl).empty() &&
                 prefs->GetList(prefs::kWebRtcLocalIpsAllowedUrls).empty() &&
                 !prefs->GetBoolean(kPrivateAutofillPreferenceNames[0]) &&
                 !prefs->GetBoolean(kPrivateAutofillPreferenceNames[1]) &&
                 !prefs->GetBoolean(kPrivateAutofillPreferenceNames[2]) &&
                 RestoreNormalAutofillPreferences(otr, *snapshot)
             ? SHAAR_OK
             : SHAAR_POLICY_BLOCKED;
}

shaar_error_code SetPrivateSiteData(Profile* otr, bool keep) {
  if (!otr || !otr->IsOffTheRecord())
    return SHAAR_WRONG_PROFILE;
  auto* settings = HostContentSettingsMapFactory::GetForProfile(otr);
  if (!settings)
    return SHAAR_NOT_READY;
  // The preference for cookies of other companies is never written: Chromium
  // would save it in the ordinary profile.
  if (keep) {
    TakeOverBlockedWebsites(otr, settings);
    settings->SetDefaultContentSetting(ContentSettingsType::COOKIES,
                                       CONTENT_SETTING_ALLOW);
    if (DefaultCookieSetting(settings) == CONTENT_SETTING_ALLOW &&
        ThirdPartyCookiesBlocked(otr)) {
      return SHAAR_OK;
    }
  }
  settings->SetDefaultContentSetting(ContentSettingsType::COOKIES,
                                     CONTENT_SETTING_BLOCK);
  return !keep && DefaultCookieSetting(settings) == CONTENT_SETTING_BLOCK
             ? SHAAR_OK
             : SHAAR_POLICY_BLOCKED;
}

std::string PrivateProfilePrivacyStatus(Profile* otr) {
  if (!otr || !otr->IsOffTheRecord())
    return {};
  auto* settings = HostContentSettingsMapFactory::GetForProfile(otr);
  PrefService* prefs = otr->GetPrefs();
  if (!settings || !prefs)
    return {};
  base::DictValue status;
  status.Set("offTheRecord", true);
  std::string_view cookies = "other";
  switch (DefaultCookieSetting(settings)) {
    case CONTENT_SETTING_ALLOW:
      cookies = "allow";
      break;
    case CONTENT_SETTING_BLOCK:
      cookies = "block";
      break;
    default:
      break;
  }
  status.Set("globalCookies", cookies);
  status.Set("thirdPartyCookiesBlocked", ThirdPartyCookiesBlocked(otr));
  status.Set("httpsOnly", prefs->GetBoolean(prefs::kHttpsOnlyModeEnabled));
  status.Set("referrersEnabled", prefs->GetBoolean(prefs::kEnableReferrers));
  status.Set("webRTCIPHandlingPolicy",
             prefs->GetString(prefs::kWebRTCIPHandlingPolicy));
  status.Set("webRTCPolicyExceptionCount",
             static_cast<int>(prefs->GetList(prefs::kWebRTCIPHandlingUrl).size()));
  status.Set("localIPExceptionCount",
             static_cast<int>(prefs->GetList(prefs::kWebRtcLocalIpsAllowedUrls).size()));
  status.Set("extensionsDisabled", PrivateExtensionsDisabled(otr));
  for (const char* key : {"credentials_enable_service", "autofill.profile_enabled",
                          "autofill.credit_card_enabled"}) {
    status.Set(std::string(key) + "Private", prefs->GetBoolean(key));
    status.Set(std::string(key) + "Normal",
               otr->GetOriginalProfile()->GetPrefs()->GetBoolean(key));
  }
  std::string json;
  if (!base::JSONWriter::Write(status, &json))
    return {};
  return json;
}

shaar_error_code OpenPrivateSessionHandler(
    void* context,
    Profile* parent,
    const std::string& profile_id,
    const std::string& session_id,
    PrivateSessionRegistry::Session** out) {
  if (!out)
    return SHAAR_INVALID_ARGUMENT;
  *out = nullptr;
  if (!context || !parent || profile_id.empty() || session_id.empty())
    return SHAAR_INVALID_ARGUMENT;
  if (parent->IsOffTheRecord() || parent->GetOriginalProfile() != parent)
    return SHAAR_WRONG_PROFILE;
  auto* sessions = static_cast<PrivateSessionRegistry*>(context);
  return sessions->Open(parent, profile_id, session_id, out);
}

shaar_error_code PrivateSessionScopePolicy(shaar_scope scope,
                                           shaar_operation operation) {
  if (scope.size < sizeof(shaar_scope))
    return SHAAR_INVALID_ARGUMENT;
  if ((scope.profile == nullptr) == (scope.private_session == nullptr))
    return SHAAR_INVALID_ARGUMENT;
  if (!scope.private_session)
    return SHAAR_OK;
  switch (operation) {
    case SHAAR_OP_DOWNLOAD_LIST:
    case SHAAR_OP_DOWNLOAD_DIRECTORY:
    case SHAAR_OP_BOOKMARK_TREE:
    case SHAAR_OP_BOOKMARK_APPLY:
    case SHAAR_OP_HISTORY_QUERY:
    case SHAAR_OP_HISTORY_INSERT:
    case SHAAR_OP_HISTORY_DELETE:
    case SHAAR_OP_PROFILE_DELETE:
    case SHAAR_OP_PROFILE_SET_STATE:
      return SHAAR_PRIVATE_DISALLOWED;
    default:
      return SHAAR_OK;
  }
}

shaar_error_code EmitPrivateSessionStateEvent(
    shaar_engine* engine,
    const std::string& profile_id,
    const std::string& session_id,
    PrivateSessionRegistry::EventState state) {
  const char* payload = nullptr;
  size_t payload_size = 0;
  switch (state) {
    case PrivateSessionRegistry::EventState::kOpened:
      payload = "{\"kind\":\"privateSession.opened\",\"schemaVersion\":1}";
      payload_size = sizeof("{\"kind\":\"privateSession.opened\",\"schemaVersion\":1}") - 1;
      break;
    case PrivateSessionRegistry::EventState::kClosing:
      payload = "{\"kind\":\"privateSession.closing\",\"schemaVersion\":1}";
      payload_size = sizeof("{\"kind\":\"privateSession.closing\",\"schemaVersion\":1}") - 1;
      break;
    case PrivateSessionRegistry::EventState::kClosed:
      payload = "{\"kind\":\"privateSession.closed\",\"schemaVersion\":1}";
      payload_size = sizeof("{\"kind\":\"privateSession.closed\",\"schemaVersion\":1}") - 1;
      break;
  }
  return EmitEvent(
      engine, SHAAR_EVENT_PRIVATE_SESSION,
      {profile_id.data(), profile_id.size()},
      {session_id.data(), session_id.size()}, {nullptr, 0}, {nullptr, 0},
      {payload, payload_size});
}

std::unique_ptr<PrivateSessionRegistry> CreatePrivateSessionRegistry(
    shaar_engine* engine) {
  return std::make_unique<PrivateSessionRegistry>(
      [engine](const std::string& profile_id, const std::string& session_id,
               PrivateSessionRegistry::EventState state) {
        EmitPrivateSessionStateEvent(engine, profile_id, session_id, state);
      });
}

shaar_error_code ClosePrivateSessionHandler(
    void* context,
    PrivateSessionRegistry::Session* session) {
  if (!context || !session)
    return SHAAR_INVALID_ARGUMENT;
  return static_cast<PrivateSessionRegistry*>(context)->Close(session)
             ? SHAAR_OK
             : SHAAR_NOT_FOUND;
}

}  // namespace shaar

namespace {

using Session = shaar::PrivateSessionRegistry::Session;
auto &Registries() {
  static base::NoDestructor<
      std::map<shaar_engine *, std::unique_ptr<shaar::PrivateSessionRegistry>>>
      registries;
  return *registries;
}

auto &Handles() {
  static base::NoDestructor<std::map<shaar_private_session *, shaar_engine *>>
      handles;
  return *handles;
}

shaar_error_code Result(shaar_error_code code, shaar_error *error) {
  if (error && error->size >= offsetof(shaar_error, code) + sizeof(error->code))
    error->code = code;
  return code;
}

shaar::PrivateSessionRegistry *RegistryFor(shaar_engine *engine) {
  auto &registries = Registries();
  auto found = registries.find(engine);
  return found == registries.end() ? nullptr : found->second.get();
}

class PrivateSessionServicesImpl final : public shaar::PrivateSessionServices {
public:
  bool Resolve(shaar_engine *engine, shaar_private_session *handle,
               Profile **parent, Profile **otr, std::string_view *profile_id,
               std::string_view *session_id) override {
    auto &handles = Handles();
    auto found = handles.find(handle);
    auto *registry = RegistryFor(engine);
    return found != handles.end() && found->second == engine && registry &&
           shaar::lifecycle::EngineIsReady(engine) &&
           registry->Resolve(reinterpret_cast<Session *>(handle), parent, otr,
                             profile_id, session_id);
  }

  bool RetainChild(shaar_engine *engine,
                   shaar_private_session *handle) override {
    auto &handles = Handles();
    auto found = handles.find(handle);
    auto *registry = RegistryFor(engine);
    return found != handles.end() && found->second == engine && registry &&
           shaar::lifecycle::EngineIsReady(engine) &&
           registry->RetainChild(reinterpret_cast<Session *>(handle));
  }

  bool ReleaseChild(shaar_engine *engine,
                    shaar_private_session *handle) override {
    auto &handles = Handles();
    auto found = handles.find(handle);
    auto *registry = RegistryFor(engine);
    return found != handles.end() && found->second == engine && registry &&
           registry->ReleaseChild(reinterpret_cast<Session *>(handle));
  }
};

PrivateSessionServicesImpl &Services() {
  static base::NoDestructor<PrivateSessionServicesImpl> services;
  return *services;
}

} // namespace

namespace shaar {

void ShutdownPrivateSessions(shaar_engine *engine) {
  if (!engine)
    return;
  auto &registries = Registries();
  auto found = registries.find(engine);
  if (found != registries.end()) {
    if (found->second)
      found->second->Shutdown();
    registries.erase(found);
  }
  auto &handles = Handles();
  for (auto it = handles.begin(); it != handles.end();) {
    if (it->second == engine)
      it = handles.erase(it);
    else
      ++it;
  }
}

} // namespace shaar

extern "C" SHAAR_EXPORT shaar_error_code
shaar_private_session_open(shaar_profile *profile, shaar_bytes session_id,
                           shaar_private_session **out, shaar_error *error) {
  if (out)
    *out = nullptr;
  if (!pthread_main_np() || !out || !profile || !session_id.data ||
      !session_id.size)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  shaar_engine *engine = shaar::lifecycle::ActiveEngine();
  // Direct ABI calls can precede the first shaar_submit; register the
  // profile and private-session services before resolving either handle.
  (void)shaar::lifecycle::ModuleRegistry();
  auto *profiles = shaar::EngineContext().profile_services;
  if (!engine || !shaar::lifecycle::EngineIsReady(engine) || !profiles)
    return Result(SHAAR_NOT_READY, error);
  Profile *parent = profiles->ResolveProfile(engine, profile);
  const std::string_view profile_id = profiles->ProfileID(engine, profile);
  if (!parent || profile_id.empty())
    return Result(SHAAR_WRONG_PROFILE, error);
  auto &registry = Registries()[engine];
  if (!registry)
    registry = shaar::CreatePrivateSessionRegistry(engine);
  Session *session = nullptr;
  const shaar_error_code code =
      registry->Open(parent, std::string(profile_id),
                     std::string(session_id.data, session_id.size), &session);
  if (code != SHAAR_OK)
    return Result(code, error);
  auto *handle = reinterpret_cast<shaar_private_session *>(session);
  Handles()[handle] = engine;
  *out = handle;
  return Result(SHAAR_OK, error);
}

extern "C" SHAAR_EXPORT shaar_error_code
shaar_private_session_close(shaar_private_session *handle, shaar_error *error) {
  if (!pthread_main_np() || !handle)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  auto &handles = Handles();
  auto found = handles.find(handle);
  if (found == handles.end())
    return Result(SHAAR_NOT_FOUND, error);
  auto *registry = RegistryFor(found->second);
  if (!registry || !registry->Close(reinterpret_cast<Session *>(handle)))
    return Result(SHAAR_NOT_FOUND, error);
  return Result(SHAAR_OK, error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_private_session_cookie_setting(
    shaar_private_session *handle, shaar_bytes origin, int set, int allow,
    int *allowed, shaar_error *error) {
  if (!pthread_main_np() || !handle || !origin.data || !origin.size ||
      !allowed || (set != 0 && set != 1) || (allow != 0 && allow != 1))
    return Result(SHAAR_INVALID_ARGUMENT, error);
  auto &handles = Handles();
  auto found = handles.find(handle);
  if (found == handles.end())
    return Result(SHAAR_NOT_FOUND, error);
  Profile *parent = nullptr;
  Profile *otr = nullptr;
  if (!Services().Resolve(found->second, handle, &parent, &otr, nullptr,
                          nullptr))
    return Result(SHAAR_NOT_FOUND, error);
  bool value = false;
  const shaar_error_code code = shaar::PrivateCookieSetting(
      otr, std::string_view(origin.data, origin.size), set != 0, allow != 0,
      &value);
  if (code == SHAAR_OK)
    *allowed = value ? 1 : 0;
  return Result(code, error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_private_session_site_data(
    shaar_private_session *handle, int keep, shaar_error *error) {
  if (!pthread_main_np() || !handle || (keep != 0 && keep != 1))
    return Result(SHAAR_INVALID_ARGUMENT, error);
  auto &handles = Handles();
  auto found = handles.find(handle);
  if (found == handles.end())
    return Result(SHAAR_NOT_FOUND, error);
  Profile *otr = nullptr;
  if (!Services().Resolve(found->second, handle, nullptr, &otr, nullptr,
                          nullptr))
    return Result(SHAAR_NOT_FOUND, error);
  return Result(shaar::SetPrivateSiteData(otr, keep != 0), error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_private_session_privacy_status(
    shaar_private_session *handle, char *json, size_t capacity,
    shaar_error *error) {
  if (!pthread_main_np() || !handle || !json || capacity == 0)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  auto &handles = Handles();
  auto found = handles.find(handle);
  if (found == handles.end())
    return Result(SHAAR_NOT_FOUND, error);
  Profile *otr = nullptr;
  if (!Services().Resolve(found->second, handle, nullptr, &otr, nullptr,
                          nullptr))
    return Result(SHAAR_NOT_FOUND, error);
  const std::string status = shaar::PrivateProfilePrivacyStatus(otr);
  if (status.empty())
    return Result(SHAAR_NOT_READY, error);
  if (status.size() + 1 > capacity)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  std::memcpy(json, status.c_str(), status.size() + 1);
  return Result(SHAAR_OK, error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_private_session_tracker_rules(
    shaar_private_session *handle, shaar_bytes revision,
    shaar_bytes domains_json, shaar_error *error) {
  if (!pthread_main_np() || !handle || !revision.data || !revision.size ||
      !domains_json.data || !domains_json.size ||
      domains_json.size > 4 * 1024 * 1024)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  auto &handles = Handles();
  auto found = handles.find(handle);
  if (found == handles.end())
    return Result(SHAAR_NOT_FOUND, error);
  Profile *parent = nullptr;
  if (!Services().Resolve(found->second, handle, &parent, nullptr, nullptr,
                          nullptr))
    return Result(SHAAR_NOT_FOUND, error);
  auto value = base::JSONReader::Read(
      std::string_view(domains_json.data, domains_json.size),
      base::JSON_PARSE_RFC);
  if (!value || !value->is_list())
    return Result(SHAAR_INVALID_ARGUMENT, error);
  std::vector<std::string> domains;
  for (const auto &domain : value->GetList()) {
    if (!domain.is_string())
      return Result(SHAAR_INVALID_ARGUMENT, error);
    domains.push_back(domain.GetString());
  }
  return Result(shaar::TrackerProtection().SetRules(
                    parent, std::string(revision.data, revision.size), domains),
                error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_private_session_tracker_status(
    shaar_private_session *handle, char *revision, size_t revision_capacity,
    int *domain_count, int *blocked_requests, shaar_error *error) {
  if (!pthread_main_np() || !handle || !revision || revision_capacity < 201 ||
      !domain_count || !blocked_requests)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  auto &handles = Handles();
  auto found = handles.find(handle);
  if (found == handles.end())
    return Result(SHAAR_NOT_FOUND, error);
  Profile *otr = nullptr;
  if (!Services().Resolve(found->second, handle, nullptr, &otr, nullptr,
                          nullptr))
    return Result(SHAAR_NOT_FOUND, error);
  const auto status = shaar::TrackerProtection().Status(otr);
  if (!status.enabled)
    return Result(SHAAR_NOT_READY, error);
  std::memcpy(revision, status.revision.c_str(), status.revision.size() + 1);
  *domain_count = status.domain_count;
  *blocked_requests = status.blocked_requests;
  return Result(SHAAR_OK, error);
}

extern "C" SHAAR_EXPORT shaar_error_code
shaar_private_session_tracker_allowance(shaar_private_session *handle,
                                        shaar_bytes origin, int set, int allow,
                                        int *allowed, shaar_error *error) {
  if (!pthread_main_np() || !handle || !origin.data || !origin.size ||
      !allowed || (set != 0 && set != 1) || (allow != 0 && allow != 1))
    return Result(SHAAR_INVALID_ARGUMENT, error);
  auto &handles = Handles();
  auto found = handles.find(handle);
  if (found == handles.end())
    return Result(SHAAR_NOT_FOUND, error);
  Profile *otr = nullptr;
  if (!Services().Resolve(found->second, handle, nullptr, &otr, nullptr,
                          nullptr))
    return Result(SHAAR_NOT_FOUND, error);
  std::string site(origin.data, origin.size);
  if (set) {
    const auto code = shaar::TrackerProtection().SetAllowance(otr, site, allow);
    if (code != SHAAR_OK)
      return Result(code, error);
  } else if (!shaar::ValidPrivateTrackerOrigin(site)) {
    return Result(SHAAR_INVALID_ARGUMENT, error);
  }
  *allowed = shaar::TrackerProtection().Allowance(otr, site) ? 1 : 0;
  return Result(SHAAR_OK, error);
}

extern "C" void shaar_private_sessions_register(
    ShaarModuleRegistry* registry) {
  if (!registry)
    return;
  static const shaar::PrivateSessionModuleHandlers handlers{
      .open = &shaar::OpenPrivateSessionHandler,
      .close = &shaar::ClosePrivateSessionHandler,
      .scope_policy = &shaar::PrivateSessionScopePolicy};
  registry->RegisterModule(SHAAR_MODULE_PRIVATE_SESSIONS, &handlers);
  shaar::SetPrivateSessionServices(&Services());
}
