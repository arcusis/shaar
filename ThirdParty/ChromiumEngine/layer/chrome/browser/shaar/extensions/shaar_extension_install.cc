// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/extensions/shaar_extension_install.h"

#include <stddef.h>
#include <string.h>

#include <map>
#include <memory>
#include <string>
#include <utility>
#include <vector>

#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/logging.h"
#include "base/no_destructor.h"
#include "base/rand_util.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/utf_string_conversions.h"
#include "base/task/single_thread_task_runner.h"
#include "base/time/time.h"
#include "chrome/browser/extensions/extension_install_prompt.h"
#include "chrome/browser/extensions/extension_install_prompt_show_params.h"
#include "chrome/browser/extensions/extension_util.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/extensions/shaar_extensions.h"
#include "chrome/browser/shaar/lifecycle/shaar_lifecycle.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/common/pref_names.h"
#include "components/prefs/pref_service.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/web_contents.h"
#include "crypto/sha2.h"
#include "extensions/browser/extension_install_prompt_client.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/install_prompt_data.h"
#include "extensions/browser/permissions/site_permissions_helper.h"
#include "extensions/browser/permissions_manager.h"
#include "extensions/browser/unpacked_installer.h"
#include "extensions/common/extension.h"
#include "extensions/common/manifest.h"
#include "extensions/common/permissions/permissions_data.h"
#include "url/gurl.h"
#include "url/origin.h"

namespace shaar::extensions_host {
namespace {

constexpr size_t kMaxPendingInstalls = 8;
constexpr size_t kMaxManifestBytes = 1024 * 1024;
constexpr size_t kMaxListedPermissions = 128;
constexpr size_t kMaxPermissionBytes = 8192;
constexpr base::TimeDelta kInstallTimeout = base::Minutes(2);

struct PendingInstall {
  enum class Kind { kDialog, kUnpacked };
  Kind kind = Kind::kDialog;
  shaar_engine* engine = nullptr;
  shaar_window* window = nullptr;
  shaar_tab* tab = nullptr;
  std::string profile_id;
  std::string window_id;
  std::string tab_id;
  std::string manifest_sha256;
  GURL page_url;
  base::FilePath unpacked_path;
  bool withhold_on_accept = false;
  bool user_gesture = false;
  ExtensionInstallPrompt::DoneCallback done;
};

using PendingMap = std::map<std::string, PendingInstall>;

PendingMap& Pending() {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  static base::NoDestructor<PendingMap> pending;
  return *pending;
}

std::string NewRequestID() {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  std::string id;
  do {
    id = base::HexEncode(base::RandBytesAsString(16));
  } while (Pending().contains(id));
  return id;
}

shaar_error_code Fail(shaar_error_code code,
                      const char* message,
                      shaar_error* error) {
  if (error) {
    const uint32_t size = error->size;
    if (size >= offsetof(shaar_error, code) + sizeof(error->code))
      error->code = code;
    if (size >=
        offsetof(shaar_error, platform_code) + sizeof(error->platform_code))
      error->platform_code = 0;
    if (size >= offsetof(shaar_error, message) + sizeof(error->message))
      error->message = {message, strlen(message)};
  }
  return code;
}

void Reply(shaar_reply_fn reply,
           void* reply_context,
           shaar_request_id request_id,
           shaar_error_code code,
           std::string payload) {
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE,
      base::BindOnce(
          [](shaar_reply_fn reply, void* reply_context,
             shaar_request_id request_id, shaar_error_code code,
             std::string payload) {
            if (!reply)
              return;
            shaar_result result = {};
            result.size = sizeof(result);
            result.request_id = request_id;
            result.error.size = sizeof(result.error);
            result.error.code = code;
            result.payload_json = {payload.data(), payload.size()};
            reply(reply_context, &result);
          },
          reply, reply_context, request_id, code, std::move(payload)));
}

void ReplyUpdated(shaar_reply_fn reply,
                  void* reply_context,
                  shaar_request_id request_id) {
  Reply(reply, reply_context, request_id, SHAAR_OK,
        "{\"schemaVersion\":1,\"updated\":true}");
}

void ReplyRefused(shaar_reply_fn reply,
                  void* reply_context,
                  shaar_request_id request_id,
                  shaar_error_code code) {
  Reply(reply, reply_context, request_id, code, "{\"schemaVersion\":1}");
}

bool HasOnlyKeys(const base::DictValue& dict,
                 std::initializer_list<const char*> keys) {
  for (const auto& entry : dict) {
    bool found = false;
    for (const char* allowed : keys) {
      if (entry.first == allowed) {
        found = true;
        break;
      }
    }
    if (!found)
      return false;
  }
  return true;
}

bool ExtensionIdIsAcceptable(std::string_view id) {
  if (id.size() != 32)
    return false;
  for (char character : id) {
    if (character < 'a' || character > 'p')
      return false;
  }
  return true;
}

bool HasVisibleCharacter(std::string_view text) {
  for (unsigned char character : text) {
    if (character != ' ' && character != '\t' && character != '\n' &&
        character != '\r')
      return true;
  }
  return false;
}

bool TextFits(std::string_view text, size_t max_bytes) {
  return HasVisibleCharacter(text) && text.size() <= max_bytes;
}

bool PageCanHostInstall(const GURL& page) {
  return page.is_valid() && page.SchemeIsHTTPOrHTTPS() && page.has_host();
}

bool OriginPayload(std::string_view text) {
  const GURL url(text);
  if (!url.is_valid() || !url.SchemeIsHTTPOrHTTPS() || !url.has_host())
    return false;
  if (url.has_username() || url.has_password() || url.has_query() ||
      url.has_ref())
    return false;
  return url.path() == "/";
}

void Decline(ExtensionInstallPrompt::DoneCallback done) {
  if (done.is_null())
    return;
  using Result = extensions::ExtensionInstallPromptClient::Result;
  std::move(done).Run(
      extensions::ExtensionInstallPromptClient::DoneCallbackPayload(
          Result::USER_CANCELED));
}

void AcceptDialog(PendingInstall pending) {
  if (pending.done.is_null())
    return;
  using Result = extensions::ExtensionInstallPromptClient::Result;
  Result result = Result::ACCEPTED;
  if (pending.withhold_on_accept)
    result = Result::ACCEPTED_WITH_WITHHELD_PERMISSIONS;
  std::move(pending.done)
      .Run(extensions::ExtensionInstallPromptClient::DoneCallbackPayload(
          result));
}

DeclinedInstall DeclinedRequest(std::string request_id,
                                const PendingInstall& pending) {
  DeclinedInstall declined;
  declined.tab = windows_tabs::SelectedRegularTab{
      pending.engine,    pending.window, pending.tab, pending.profile_id,
      pending.window_id, pending.tab_id};
  declined.request_id = std::move(request_id);
  declined.user_gesture = pending.user_gesture;
  return declined;
}

void DeclinePending(std::string request_id, InstallDecline reason) {
  auto found = Pending().find(request_id);
  if (found == Pending().end())
    return;
  PendingInstall pending = std::move(found->second);
  Pending().erase(found);
  DeclineInstall(reason, DeclinedRequest(std::move(request_id), pending),
                 std::move(pending.done));
}

void AddPending(const std::string& request_id, PendingInstall pending) {
  Pending().emplace(request_id, std::move(pending));
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostDelayedTask(
      FROM_HERE,
      base::BindOnce(&DeclinePending, request_id, InstallDecline::kTimedOut),
      kInstallTimeout);
}

struct ReadManifestResult {
  std::string contents;
  base::DictValue value;
};

std::optional<ReadManifestResult> ReadManifest(
    const base::FilePath& manifest) {
  std::string contents;
  if (!base::ReadFileToStringWithMaxSize(manifest, &contents,
                                         kMaxManifestBytes))
    return std::nullopt;
  auto parsed = base::JSONReader::Read(contents, base::JSON_PARSE_RFC);
  if (!parsed || !parsed->is_dict())
    return std::nullopt;
  return ReadManifestResult{std::move(contents), std::move(parsed->GetDict())};
}

bool ManifestIsVersion3(const base::DictValue& manifest) {
  const std::optional<int> version = manifest.FindInt("manifest_version");
  const std::string* name = manifest.FindString("name");
  const std::string* extension_version = manifest.FindString("version");
  return version.has_value() && *version == 3 && name &&
         TextFits(*name, 1024) && extension_version &&
         TextFits(*extension_version, 128);
}

struct ParsedUnpackedExtension {
  scoped_refptr<extensions::Extension> extension;
  std::string manifest_sha256;
};

std::optional<ParsedUnpackedExtension> ParseUnpackedExtension(
    const base::FilePath& folder) {
  const auto manifest = ReadManifest(folder.AppendASCII("manifest.json"));
  if (!manifest || !ManifestIsVersion3(manifest->value))
    return std::nullopt;
  std::u16string error;
  scoped_refptr<extensions::Extension> extension = extensions::Extension::Create(
      folder, extensions::mojom::ManifestLocation::kUnpacked, manifest->value,
      extensions::Extension::NO_FLAGS, &error);
  if (!extension || extension->manifest_version() != 3)
    return std::nullopt;
  return ParsedUnpackedExtension{
      std::move(extension), crypto::SHA256HashString(manifest->contents)};
}

content::WebContents* ContentsForRequest(ShaarEngineContext* context,
                                         shaar_engine* engine,
                                         shaar_window* window,
                                         shaar_tab* tab) {
  if (!context || !context->browser_tabs || !engine || !window)
    return nullptr;
  if (tab)
    return context->browser_tabs->FindWebContents(engine, window, tab);
  Browser* browser = context->browser_tabs->FindBrowser(engine, window);
  if (!browser || !browser->tab_strip_model())
    return nullptr;
  return browser->tab_strip_model()->GetActiveWebContents();
}

std::optional<windows_tabs::SelectedRegularTab> BindSelectedPage(
    ShaarEngineContext* context,
    shaar_engine* engine,
    shaar_window* window,
    shaar_tab* tab,
    content::WebContents** contents_out) {
  content::WebContents* contents =
      ContentsForRequest(context, engine, window, tab);
  if (!contents || !lifecycle::EngineIsReady(engine))
    return std::nullopt;
  const GURL& page = contents->GetLastCommittedURL();
  if (!PageCanHostInstall(page))
    return std::nullopt;
  auto identity =
      windows_tabs::Registry().FindSelectedRegularTab(engine, contents);
  if (!identity || identity->profile_id.empty() ||
      identity->window_id.empty() || identity->tab_id.empty())
    return std::nullopt;
  if (tab && identity->tab != tab)
    return std::nullopt;
  if (contents_out)
    *contents_out = contents;
  return identity;
}

bool RequestStillCurrent(ShaarEngineContext* context,
                         const PendingInstall& pending) {
  if (!lifecycle::EngineIsReady(pending.engine))
    return false;
  content::WebContents* contents =
      ContentsForRequest(context, pending.engine, pending.window, pending.tab);
  if (!contents)
    return false;
  auto identity =
      windows_tabs::Registry().FindSelectedRegularTab(pending.engine, contents);
  if (!identity)
    return false;
  return identity->window == pending.window && identity->tab == pending.tab &&
         identity->profile_id == pending.profile_id &&
         identity->window_id == pending.window_id &&
         identity->tab_id == pending.tab_id &&
         contents->GetLastCommittedURL() == pending.page_url;
}

bool EmitForTab(const windows_tabs::SelectedRegularTab& tab,
                const std::string& json) {
  if (!shaar::EngineIsLive(tab.engine))
    return false;
  return shaar::EmitEvent(tab.engine, SHAAR_EVENT_EXTENSION,
                          {tab.profile_id.data(), tab.profile_id.size()}, {},
                          {tab.window_id.data(), tab.window_id.size()},
                          {tab.tab_id.data(), tab.tab_id.size()},
                          {json.data(), json.size()}) == SHAAR_OK;
}

bool EmitForEngine(shaar_engine* engine,
                   const windows_tabs::SelectedRegularTab& identity,
                   const std::string& json) {
  return engine == lifecycle::ActiveEngine() && EmitForTab(identity, json);
}

// The tab whose window shows the notice. It need not be the selected tab.
std::optional<windows_tabs::SelectedRegularTab> TabForNotice(
    shaar_engine* engine,
    content::WebContents* contents) {
  if (!engine || !contents)
    return std::nullopt;
  content::WebContents* owner = OwnerTabContentsForPopup(engine, contents);
  return windows_tabs::Registry().FindRegularTab(engine,
                                                 owner ? owner : contents);
}

// The browser's own record of a click or key press in the last few seconds.
bool HasUserGesture(content::WebContents* contents) {
  return contents &&
         contents->GetPrimaryMainFrame()->HasTransientUserActivation();
}

void AddPermissionList(base::DictValue* payload,
                       const char* key,
                       base::ListValue values) {
  if (!values.empty())
    payload->Set(key, std::move(values));
}

std::optional<extensions::PermissionsManager::UserSiteAccess> SiteAccessValue(
    std::string_view access) {
  using Access = extensions::PermissionsManager::UserSiteAccess;
  if (access == "onClick")
    return Access::kOnClick;
  if (access == "onSite")
    return Access::kOnSite;
  if (access == "onAllSites")
    return Access::kOnAllSites;
  return std::nullopt;
}

bool DeveloperModeEnabled(Profile* profile) {
  PrefService* prefs = profile ? profile->GetPrefs() : nullptr;
  if (!prefs || !prefs->FindPreference(prefs::kExtensionsUIDeveloperMode))
    return false;
  return prefs->GetBoolean(prefs::kExtensionsUIDeveloperMode);
}

// Chromium's error text is dropped: it can contain the path of the folder.
void OnUnpackedLoaded(DeclinedInstall request,
                      scoped_refptr<extensions::UnpackedInstaller>,
                      const extensions::Extension* extension,
                      const base::FilePath&,
                      const std::u16string&) {
  if (!extension)
    DeclineInstall(InstallDecline::kLoadFailed, std::move(request), {});
}

void StartUnpackedLoad(Profile* profile,
                       const base::FilePath& path,
                       DeclinedInstall request) {
  scoped_refptr<extensions::UnpackedInstaller> installer =
      extensions::UnpackedInstaller::Create(profile);
  if (!installer) {
    DeclineInstall(InstallDecline::kLoadFailed, std::move(request), {});
    return;
  }
  installer->set_be_noisy_on_failure(false);
  installer->set_completion_callback(
      base::BindOnce(&OnUnpackedLoaded, std::move(request), installer));
  installer->Load(path);
}

}  // namespace

UnpackedFolderStatus InspectUnpackedFolder(const base::FilePath& path,
                                           base::FilePath* resolved) {
  // Reject parent references on the caller's path before resolving links.
  if (!path.IsAbsolute() || path.ReferencesParent() || path.empty())
    return UnpackedFolderStatus::kInvalid;
  const base::FilePath folder = base::MakeAbsoluteFilePath(path);
  if (folder.empty() || base::IsLink(folder) || !base::DirectoryExists(folder))
    return UnpackedFolderStatus::kInvalid;
  const base::FilePath manifest =
      base::MakeAbsoluteFilePath(folder.AppendASCII("manifest.json"));
  if (manifest.empty() || base::IsLink(manifest) ||
      !base::PathExists(manifest) || base::DirectoryExists(manifest))
    return UnpackedFolderStatus::kInvalid;
  base::FilePath relative;
  if (!folder.AppendRelativePath(manifest, &relative) || relative.empty() ||
      relative.ReferencesParent())
    return UnpackedFolderStatus::kInvalid;
  if (!ParseUnpackedExtension(folder))
    return UnpackedFolderStatus::kInvalid;
  if (resolved)
    *resolved = folder;
  return UnpackedFolderStatus::kOk;
}

UnpackedFolderStatus InspectUnpackedFolder(const base::FilePath& path) {
  base::FilePath resolved;
  return InspectUnpackedFolder(path, &resolved);
}

std::optional<std::string_view> InstallPromptEventType(int prompt_type) {
  switch (prompt_type) {
    case extensions::InstallPromptData::INSTALL_PROMPT:
    case extensions::InstallPromptData::EXTERNAL_INSTALL_PROMPT:
    case extensions::InstallPromptData::REMOTE_INSTALL_PROMPT:
      return "install";
    case extensions::InstallPromptData::RE_ENABLE_PROMPT:
      return "re-enable";
    case extensions::InstallPromptData::PERMISSIONS_PROMPT:
      return "permissions";
    case extensions::InstallPromptData::REPAIR_PROMPT:
      return "repair";
    default:
      return std::nullopt;
  }
}

std::string_view InstallDeclineReason(InstallDecline reason) {
  switch (reason) {
    case InstallDecline::kNoCallback:
      return "noCallback";
    case InstallDecline::kEngineNotReady:
      return "engineNotReady";
    case InstallDecline::kInvalidMetadata:
      return "invalidMetadata";
    case InstallDecline::kNoSelectedTab:
      return "noSelectedTab";
    case InstallDecline::kPageNotAllowed:
      return "pageNotAllowed";
    case InstallDecline::kTooManyPending:
      return "tooManyPending";
    case InstallDecline::kSerializationFailed:
      return "serializationFailed";
    case InstallDecline::kEventNotDelivered:
      return "eventNotDelivered";
    case InstallDecline::kTimedOut:
      return "timedOut";
    case InstallDecline::kPageChanged:
      return "pageChanged";
    case InstallDecline::kDeveloperModeOff:
      return "developerModeOff";
    case InstallDecline::kFolderChanged:
      return "folderChanged";
    case InstallDecline::kLoadFailed:
      return "loadFailed";
  }
}

std::optional<InstallDecline> CheckInstallPrompt(
    const InstallPromptFacts& facts) {
  if (!facts.has_callback)
    return InstallDecline::kNoCallback;
  if (!facts.engine_ready)
    return InstallDecline::kEngineNotReady;
  if (!facts.metadata_valid)
    return InstallDecline::kInvalidMetadata;
  if (!facts.has_selected_tab)
    return InstallDecline::kNoSelectedTab;
  if (!facts.page_allowed)
    return InstallDecline::kPageNotAllowed;
  if (facts.pending_count >= kMaxPendingInstalls)
    return InstallDecline::kTooManyPending;
  return std::nullopt;
}

std::optional<InstallDecline> CheckAcceptedFolder(
    bool developer_mode,
    const base::FilePath& path,
    std::string_view manifest_sha256,
    base::FilePath* resolved) {
  if (!developer_mode)
    return InstallDecline::kDeveloperModeOff;
  if (InspectUnpackedFolder(path, resolved) != UnpackedFolderStatus::kOk)
    return InstallDecline::kFolderChanged;
  const auto manifest = ReadManifest(resolved->AppendASCII("manifest.json"));
  if (!manifest ||
      crypto::SHA256HashString(manifest->contents) != manifest_sha256)
    return InstallDecline::kFolderChanged;
  return std::nullopt;
}

void DeclineInstall(
    InstallDecline reason,
    DeclinedInstall declined,
    extensions::ExtensionInstallPromptClient::DoneCallback done) {
  const std::string_view text = InstallDeclineReason(reason);
  // Release builds print errors only.
  LOG(ERROR) << "Shaar extension install declined: " << text;
  Decline(std::move(done));
  if (!declined.tab)
    return;
  base::DictValue payload;
  payload.Set("schemaVersion", 1);
  payload.Set("kind", "installDeclined");
  payload.Set("reason", text);
  payload.Set("userGesture", declined.user_gesture);
  if (!declined.request_id.empty())
    payload.Set("requestId", declined.request_id);
  std::string json;
  if (!base::JSONWriter::Write(payload, &json))
    return;
  // A later task still gets through when this ran inside another event.
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(
                     [](const windows_tabs::SelectedRegularTab& tab,
                        const std::string& json) { EmitForTab(tab, json); },
                     *std::move(declined.tab), std::move(json)));
}

void AddPendingInstallForTesting(
    const std::string& request_id,
    const windows_tabs::SelectedRegularTab& tab,
    bool user_gesture,
    extensions::ExtensionInstallPromptClient::DoneCallback done) {
  PendingInstall pending;
  pending.engine = tab.engine;
  pending.window = tab.window;
  pending.tab = tab.tab;
  pending.profile_id = tab.profile_id;
  pending.window_id = tab.window_id;
  pending.tab_id = tab.tab_id;
  pending.user_gesture = user_gesture;
  pending.done = std::move(done);
  AddPending(request_id, std::move(pending));
}

std::optional<InstallConsentDetails> BuildInstallConsentDetails(
    const extensions::Extension& extension,
    const extensions::PermissionSet& permissions) {
  extensions::InstallPromptData prompt(extensions::InstallPromptData::INSTALL_PROMPT);
  prompt.set_extension(&extension);
  prompt.AddPermissionSet(permissions);

  InstallConsentDetails details;
  for (size_t index = 0; index < prompt.GetPermissionCount(); ++index) {
    if (details.permissions.size() >= kMaxListedPermissions)
      return std::nullopt;
    std::string permission = base::UTF16ToUTF8(prompt.GetPermission(index));
    if (!TextFits(permission, kMaxPermissionBytes))
      return std::nullopt;
    details.permissions.push_back(std::move(permission));
  }
  for (const auto& pattern : permissions.effective_hosts()) {
    if (details.host_permissions.size() >= kMaxListedPermissions)
      return std::nullopt;
    std::string host = pattern.GetAsString();
    if (!TextFits(host, kMaxPermissionBytes))
      return std::nullopt;
    details.host_permissions.push_back(std::move(host));
  }
  return details;
}

bool DeveloperModePayloadValid(const base::DictValue& input) {
  return HasOnlyKeys(input, {"schemaVersion", "action", "enabled"}) &&
         input.FindBool("enabled").has_value();
}

bool UnpackedPayloadValid(const base::DictValue& input) {
  const std::string* path = input.FindString("path");
  if (!path || path->empty() || path->size() > 4096)
    return false;
  if (input.FindString("tabId")) {
    const std::string* tab_id = input.FindString("tabId");
    if (tab_id->empty() || tab_id->size() > 128)
      return false;
    return HasOnlyKeys(input, {"schemaVersion", "action", "path", "tabId"});
  }
  if (input.contains("tabId"))
    return false;
  return HasOnlyKeys(input, {"schemaVersion", "action", "path"});
}

bool SiteAccessPayloadValid(const base::DictValue& input) {
  const std::string* id = input.FindString("extensionId");
  const std::string* access = input.FindString("access");
  const std::string* origin = input.FindString("origin");
  if (!HasOnlyKeys(input, {"schemaVersion", "action", "extensionId", "access",
                           "origin"}) ||
      !id || !ExtensionIdIsAcceptable(*id) || !access || !origin)
    return false;
  return SiteAccessValue(*access).has_value() && OriginPayload(*origin);
}

shaar_error_code ApplyDeveloperMode(Profile* profile,
                                    bool enabled,
                                    shaar_reply_fn reply,
                                    void* reply_context,
                                    shaar_request_id request_id,
                                    shaar_error* error) {
  (void)error;
  PrefService* prefs = profile ? profile->GetPrefs() : nullptr;
  if (!prefs || !prefs->FindPreference(prefs::kExtensionsUIDeveloperMode)) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_NOT_READY);
    return SHAAR_OK;
  }
  prefs->SetBoolean(prefs::kExtensionsUIDeveloperMode, enabled);
  ReplyUpdated(reply, reply_context, request_id);
  return SHAAR_OK;
}

shaar_error_code BeginUnpackedLoad(ShaarEngineContext* context,
                                   shaar_engine* engine,
                                   shaar_window* window,
                                   shaar_tab* tab,
                                   Profile* profile,
                                   const base::DictValue& input,
                                   shaar_reply_fn reply,
                                   void* reply_context,
                                   shaar_request_id request_id,
                                   shaar_error* error) {
  if (!DeveloperModeEnabled(profile)) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_POLICY_BLOCKED);
    return SHAAR_OK;
  }
  const std::string* path_text = input.FindString("path");
  if (!path_text)
    return Fail(SHAAR_INVALID_ARGUMENT, "invalid unpacked extension request",
                error);
  const base::FilePath path = base::FilePath::FromUTF8Unsafe(*path_text);
  base::FilePath unpacked;
  if (InspectUnpackedFolder(path, &unpacked) != UnpackedFolderStatus::kOk) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_IO_ERROR);
    return SHAAR_OK;
  }
  std::optional<ParsedUnpackedExtension> parsed_extension =
      ParseUnpackedExtension(unpacked);
  if (!parsed_extension || !parsed_extension->extension->permissions_data()) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_IO_ERROR);
    return SHAAR_OK;
  }
  const extensions::Extension& extension = *parsed_extension->extension;
  const std::string extension_id = extension.id();
  std::unique_ptr<const extensions::PermissionSet> prompt_permissions =
      extensions::util::GetInstallPromptPermissionSetForExtension(&extension,
                                                                  profile);
  std::optional<InstallConsentDetails> consent =
      prompt_permissions
          ? BuildInstallConsentDetails(extension, *prompt_permissions)
          : std::nullopt;
  if (!ExtensionIdIsAcceptable(extension_id) ||
      Pending().size() >= kMaxPendingInstalls || !consent) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_NOT_READY);
    return SHAAR_OK;
  }
  content::WebContents* contents = nullptr;
  auto identity = BindSelectedPage(context, engine, window, tab, &contents);
  if (!identity || !contents) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_NOT_READY);
    return SHAAR_OK;
  }
  const std::string* requested_tab = input.FindString("tabId");
  if (requested_tab && *requested_tab != identity->tab_id) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_WRONG_PROFILE);
    return SHAAR_OK;
  }

  const std::string id = NewRequestID();
  base::DictValue payload;
  payload.Set("schemaVersion", 1);
  payload.Set("kind", "installRequested");
  payload.Set("type", "install");
  payload.Set("requestId", id);
  payload.Set("id", extension_id);
  payload.Set("name", extension.name());
  payload.Set("version", extension.VersionString());
  payload.Set("sourceURL", contents->GetLastCommittedURL().spec());
  base::ListValue permission_list;
  for (auto& permission : consent->permissions)
    permission_list.Append(std::move(permission));
  base::ListValue host_permission_list;
  for (auto& host : consent->host_permissions)
    host_permission_list.Append(std::move(host));
  AddPermissionList(&payload, "permissions", std::move(permission_list));
  AddPermissionList(&payload, "hostPermissions",
                    std::move(host_permission_list));
  payload.Set("permissionsComplete", true);
  std::string json;
  if (!base::JSONWriter::Write(payload, &json)) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_CHROMIUM_ERROR);
    return SHAAR_OK;
  }

  PendingInstall pending;
  pending.kind = PendingInstall::Kind::kUnpacked;
  pending.engine = engine;
  pending.window = identity->window;
  pending.tab = identity->tab;
  pending.profile_id = identity->profile_id;
  pending.window_id = identity->window_id;
  pending.tab_id = identity->tab_id;
  pending.page_url = contents->GetLastCommittedURL();
  pending.unpacked_path = unpacked;
  pending.manifest_sha256 = parsed_extension->manifest_sha256;
  // The person picked this folder in the app.
  pending.user_gesture = true;
  AddPending(id, std::move(pending));
  if (!EmitForEngine(engine, *identity, json)) {
    // The refused reply already tells the app.
    Pending().erase(id);
    ReplyRefused(reply, reply_context, request_id, SHAAR_NOT_READY);
    return SHAAR_OK;
  }
  Reply(reply, reply_context, request_id, SHAAR_OK,
        "{\"schemaVersion\":1,\"prompted\":true}");
  return SHAAR_OK;
}

shaar_error_code ApplySiteAccess(ShaarEngineContext* context,
                                 shaar_engine* engine,
                                 shaar_window* window,
                                 shaar_tab* tab,
                                 Profile* profile,
                                 const base::DictValue& input,
                                 shaar_reply_fn reply,
                                 void* reply_context,
                                 shaar_request_id request_id,
                                 shaar_error* error) {
  (void)error;
  const std::string* extension_id = input.FindString("extensionId");
  const std::string* access_text = input.FindString("access");
  const std::string* origin_text = input.FindString("origin");
  const auto access =
      access_text ? SiteAccessValue(*access_text) : std::nullopt;
  if (!extension_id || !access || !origin_text) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_POLICY_BLOCKED);
    return SHAAR_OK;
  }
  content::WebContents* contents = nullptr;
  auto identity = BindSelectedPage(context, engine, window, tab, &contents);
  if (!identity || !contents) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_NOT_READY);
    return SHAAR_OK;
  }
  if (contents->GetBrowserContext() != profile) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_WRONG_PROFILE);
    return SHAAR_OK;
  }
  const url::Origin expected = url::Origin::Create(GURL(*origin_text));
  const url::Origin actual =
      url::Origin::Create(contents->GetLastCommittedURL());
  if (!expected.IsSameOriginWith(actual)) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_WRONG_PROFILE);
    return SHAAR_OK;
  }
  auto* registry = extensions::ExtensionRegistry::Get(profile);
  const extensions::Extension* extension =
      registry ? registry->GetExtensionById(
                     *extension_id, extensions::ExtensionRegistry::EVERYTHING)
               : nullptr;
  auto* permissions = extensions::PermissionsManager::Get(profile);
  const extensions::PermissionsData* permissions_data =
      extension ? extension->permissions_data() : nullptr;
  const GURL page = contents->GetLastCommittedURL();
  // UpdateSiteAccess CHECKs these. Refuse instead of terminating the process.
  if (!extension || !permissions_data || !permissions ||
      permissions_data->IsRestrictedUrl(page, nullptr) ||
      !permissions->CanAffectExtension(*extension) ||
      !permissions->CanUserSelectSiteAccess(*extension, page, *access)) {
    ReplyRefused(reply, reply_context, request_id, SHAAR_POLICY_BLOCKED);
    return SHAAR_OK;
  }
  extensions::SitePermissionsHelper(profile).UpdateSiteAccess(
      *extension, contents, *access, expected);
  ReplyUpdated(reply, reply_context, request_id);
  return SHAAR_OK;
}

shaar_error_code ResolveInstallDecision(ShaarEngineContext* context,
                                        shaar_engine* engine,
                                        shaar_window* window,
                                        shaar_tab* tab,
                                        Profile* profile,
                                        std::string_view profile_id,
                                        std::string_view request_id,
                                        bool accepted,
                                        shaar_reply_fn reply,
                                        void* reply_context,
                                        shaar_request_id abi_request,
                                        shaar_error* error) {
  auto found = Pending().find(std::string(request_id));
  if (found == Pending().end() || found->second.engine != engine)
    return Fail(SHAAR_NOT_FOUND, "extension install request was not found",
                error);
  PendingInstall pending = std::move(found->second);
  Pending().erase(found);
  const bool same_tab = (!window || pending.window == window) &&
                        (!tab || pending.tab == tab) &&
                        profile_id == pending.profile_id;
  if (!accepted) {
    Decline(std::move(pending.done));
    Reply(reply, reply_context, abi_request, SHAAR_OK,
          "{\"schemaVersion\":1,\"installed\":false}");
    return SHAAR_OK;
  }
  DeclinedInstall request =
      DeclinedRequest(std::string(request_id), pending);
  // The person has just accepted, whoever started the request.
  request.user_gesture = true;
  base::FilePath unpacked;
  std::optional<InstallDecline> problem;
  if (!same_tab || !RequestStillCurrent(context, pending)) {
    problem = InstallDecline::kPageChanged;
  } else if (pending.kind == PendingInstall::Kind::kUnpacked) {
    problem =
        CheckAcceptedFolder(DeveloperModeEnabled(profile),
                            pending.unpacked_path, pending.manifest_sha256,
                            &unpacked);
  }
  if (problem) {
    DeclineInstall(*problem, std::move(request), std::move(pending.done));
    Reply(reply, reply_context, abi_request, SHAAR_OK,
          "{\"schemaVersion\":1,\"installed\":false}");
    return SHAAR_OK;
  }
  if (pending.kind == PendingInstall::Kind::kDialog) {
    AcceptDialog(std::move(pending));
    Reply(reply, reply_context, abi_request, SHAAR_OK,
          "{\"schemaVersion\":1,\"installed\":true}");
    return SHAAR_OK;
  }
  StartUnpackedLoad(profile, unpacked, std::move(request));
  Reply(reply, reply_context, abi_request, SHAAR_OK,
        "{\"schemaVersion\":1,\"installed\":true}");
  return SHAAR_OK;
}

// Patch 0135 binds this when --shaar-embedder is set. The signature matches
// ExtensionInstallPrompt::ShowDialogCallback.
void ShaarShowInstallPrompt(
    std::unique_ptr<ExtensionInstallPromptShowParams> params,
    ExtensionInstallPrompt::DoneCallback done_callback,
    std::unique_ptr<extensions::InstallPromptData> prompt) {
  const extensions::Extension* extension =
      prompt ? prompt->extension() : nullptr;
  const std::optional<std::string_view> type =
      prompt ? InstallPromptEventType(static_cast<int>(prompt->type()))
             : std::nullopt;
  content::WebContents* contents =
      params ? params->GetParentWebContents() : nullptr;
  shaar_engine* engine = lifecycle::ActiveEngine();
  auto identity = contents ? windows_tabs::Registry().FindSelectedRegularTab(
                                 engine, contents)
                           : std::nullopt;
  if (!identity && contents && type && *type != "install") {
    if (content::WebContents* owner =
            shaar::extensions_host::OwnerTabContentsForPopup(engine, contents)) {
      identity = windows_tabs::Registry().FindSelectedRegularTab(engine, owner);
    }
  }
  const GURL page = contents ? contents->GetLastCommittedURL() : GURL();
  const bool allowed_page =
      PageCanHostInstall(page) ||
      (extension && type && *type != "install" &&
       shaar::extensions_host::ValidPopupOrigin(extension->id(), page));
  const bool named = extension && ExtensionIdIsAcceptable(extension->id()) &&
                     type && TextFits(extension->name(), 1024) &&
                     TextFits(extension->version().GetString(), 128);
  DeclinedInstall declined;
  declined.tab = identity ? identity : TabForNotice(engine, contents);
  declined.user_gesture = HasUserGesture(contents);
  const std::optional<InstallDecline> problem = CheckInstallPrompt(
      {.has_callback = !done_callback.is_null(),
       .engine_ready = lifecycle::EngineIsReady(engine),
       .metadata_valid = named,
       .has_selected_tab = identity.has_value(),
       .page_allowed = allowed_page,
       .pending_count = Pending().size()});
  if (problem) {
    DeclineInstall(*problem, std::move(declined), std::move(done_callback));
    return;
  }

  const std::string id = NewRequestID();
  base::DictValue payload;
  payload.Set("schemaVersion", 1);
  payload.Set("kind", "installRequested");
  payload.Set("type", *type);
  payload.Set("requestId", id);
  payload.Set("id", extension->id());
  payload.Set("name", extension->name());
  payload.Set("version", extension->version().GetString());
  payload.Set("sourceURL", page.spec());
  base::ListValue permissions;
  for (size_t index = 0; index < prompt->GetPermissionCount(); ++index) {
    if (permissions.size() >= kMaxListedPermissions)
      break;
    const std::string text = base::UTF16ToUTF8(prompt->GetPermission(index));
    if (text.empty() || text.size() > kMaxPermissionBytes)
      continue;
    permissions.Append(text);
  }
  AddPermissionList(&payload, "permissions", std::move(permissions));
  std::string json;
  if (!base::JSONWriter::Write(payload, &json)) {
    DeclineInstall(InstallDecline::kSerializationFailed, std::move(declined),
                   std::move(done_callback));
    return;
  }

  PendingInstall pending;
  pending.kind = PendingInstall::Kind::kDialog;
  pending.engine = engine;
  pending.window = identity->window;
  pending.tab = identity->tab;
  pending.profile_id = identity->profile_id;
  pending.window_id = identity->window_id;
  pending.tab_id = identity->tab_id;
  pending.page_url = page;
  pending.withhold_on_accept =
      prompt->ShouldWithheldPermissionsOnDialogAccept();
  pending.user_gesture = declined.user_gesture;
  pending.done = std::move(done_callback);
  AddPending(id, std::move(pending));
  if (!EmitForEngine(engine, *identity, json))
    DeclinePending(id, InstallDecline::kEventNotDelivered);
}

}  // namespace shaar::extensions_host
