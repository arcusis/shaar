// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_EXTENSION_INSTALL_H_
#define CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_EXTENSION_INSTALL_H_

#include <stddef.h>

#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "base/files/file_path.h"
#include "base/values.h"
#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/public/shaar_engine.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "extensions/browser/extension_install_prompt_client.h"

class Profile;
namespace extensions {
class Extension;
class PermissionSet;
}  // namespace extensions

namespace shaar::extensions_host {

enum class UnpackedFolderStatus {
  kOk,
  kInvalid,
};

// Absolute Manifest V3 directory. Parent references are rejected before the
// path is resolved. A directory link is followed to its real folder. The
// resolved manifest must stay inside that folder. `resolved` receives the
// real directory when inspection succeeds.
UnpackedFolderStatus InspectUnpackedFolder(const base::FilePath& path);
UnpackedFolderStatus InspectUnpackedFolder(const base::FilePath& path,
                                           base::FilePath* resolved);

// Prompt types the app can show. Anything else is declined.
std::optional<std::string_view> InstallPromptEventType(int prompt_type);

// Why the engine ended an install without an answer from the app, or against
// it. The last four come after the person accepted.
enum class InstallDecline {
  kNoCallback,
  kEngineNotReady,
  kInvalidMetadata,
  kNoSelectedTab,
  kPageNotAllowed,
  kTooManyPending,
  kSerializationFailed,
  kEventNotDelivered,
  kTimedOut,
  kPageChanged,
  kDeveloperModeOff,
  kFolderChanged,
  kLoadFailed,
};

// The fixed text used in the log and in the `installDeclined` event.
std::string_view InstallDeclineReason(InstallDecline reason);

struct InstallPromptFacts {
  bool has_callback = false;
  bool engine_ready = false;
  bool metadata_valid = false;
  bool has_selected_tab = false;
  bool page_allowed = false;
  size_t pending_count = 0;
};

// The first reason the app cannot be asked, or nullopt when it can.
std::optional<InstallDecline> CheckInstallPrompt(
    const InstallPromptFacts& facts);

// Why an accepted folder cannot be loaded, or nullopt. `resolved` receives the
// real directory. The manifest must still be the one the person was asked about.
std::optional<InstallDecline> CheckAcceptedFolder(
    bool developer_mode,
    const base::FilePath& path,
    std::string_view manifest_sha256,
    base::FilePath* resolved);

struct DeclinedInstall {
  // Without a tab no window owns the request, so it is only logged.
  std::optional<windows_tabs::SelectedRegularTab> tab;
  // Set once the app was asked, so it can withdraw its question.
  std::string request_id;
  // The app shows a notice only when a person started the request.
  bool user_gesture = false;
};

// Every install the engine ends on its own goes through here: it logs
// the reason, cancels the request in Chromium and tells the app.
void DeclineInstall(InstallDecline reason,
                    DeclinedInstall declined,
                    extensions::ExtensionInstallPromptClient::DoneCallback done);

// Registers a request as if the app had been asked, with its real timeout.
void AddPendingInstallForTesting(
    const std::string& request_id,
    const windows_tabs::SelectedRegularTab& tab,
    bool user_gesture,
    extensions::ExtensionInstallPromptClient::DoneCallback done);

struct InstallConsentDetails {
  std::vector<std::string> permissions;
  std::vector<std::string> host_permissions;
};

std::optional<InstallConsentDetails> BuildInstallConsentDetails(
    const extensions::Extension& extension,
    const extensions::PermissionSet& permissions);

bool DeveloperModePayloadValid(const base::DictValue& input);
bool UnpackedPayloadValid(const base::DictValue& input);
bool SiteAccessPayloadValid(const base::DictValue& input);

shaar_error_code ApplyDeveloperMode(Profile* profile,
                                    bool enabled,
                                    shaar_reply_fn reply,
                                    void* reply_context,
                                    shaar_request_id request_id,
                                    shaar_error* error);

shaar_error_code BeginUnpackedLoad(ShaarEngineContext* context,
                                   shaar_engine* engine,
                                   shaar_window* window,
                                   shaar_tab* tab,
                                   Profile* profile,
                                   const base::DictValue& input,
                                   shaar_reply_fn reply,
                                   void* reply_context,
                                   shaar_request_id request_id,
                                   shaar_error* error);

shaar_error_code ApplySiteAccess(ShaarEngineContext* context,
                                 shaar_engine* engine,
                                 shaar_window* window,
                                 shaar_tab* tab,
                                 Profile* profile,
                                 const base::DictValue& input,
                                 shaar_reply_fn reply,
                                 void* reply_context,
                                 shaar_request_id request_id,
                                 shaar_error* error);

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
                                        shaar_error* error);

}  // namespace shaar::extensions_host

#endif  // CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_EXTENSION_INSTALL_H_
