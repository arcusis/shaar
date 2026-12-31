// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_EXTENSIONS_H_
#define CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_EXTENSIONS_H_

#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/engine/shaar_module_registry.h"
#include "chrome/browser/shaar/public/shaar_engine.h"

#include <optional>
#include <string>
#include <string_view>
#include <vector>
#include "base/files/file_path.h"
#include "base/values.h"
#include "extensions/browser/error_map.h"
#include "extensions/common/install_warning.h"
#include "extensions/common/manifest.h"

class Browser;
class Profile;
class GURL;
namespace extensions {
class Extension;
}
namespace content {
class WebContents;
}

namespace shaar {
struct ExtensionsModuleHandlers {
  ShaarModuleRegistry::Handler submit = nullptr;
};
}  // namespace shaar

shaar_error_code HandleExtensionsOperation(shaar::ShaarEngineContext*,
                                           shaar_engine*,
                                           shaar_scope,
                                           shaar_window*,
                                           shaar_tab*,
                                           shaar_operation,
                                           shaar_bytes,
                                           shaar_request_id,
                                           shaar_reply_fn,
                                           void*,
                                           shaar_error*);

bool SharedHomeVersionSatisfied(std::string_view installed,
                                std::string_view approved);

namespace shaar::extensions_host {
// Component extensions remain installed in Chromium but are not user entries.
bool ShouldListLocation(extensions::mojom::ManifestLocation location);
// Encodes bounded manifest/runtime errors for an unpacked extension row.
base::ListValue EncodeExtensionErrors(
    const extensions::ErrorList& console_errors,
    const std::vector<extensions::InstallWarning>& install_warnings);
// Loopback Web Store fixtures are accepted only by verification engine runs.
bool WebStoreFitURLAllowed(const GURL& url, bool testing);
// Canonicalizes and restricts the verification component to the marked root.
bool ValidProbeExtensionPath(const base::FilePath& data_root,
                             const base::FilePath& requested);
bool ValidPopupOrigin(std::string_view extension_id, const GURL& url);
std::optional<std::string> OpenPopup(shaar_engine*,
                                     shaar_profile*,
                                     shaar_window*,
                                     shaar_tab*,
                                     Browser*,
                                     Profile*,
                                     const extensions::Extension&,
                                     const GURL&);
bool ClosePopup(shaar_engine*, shaar_profile*, std::string_view);
// Returns a popup tied to the exact owned tab only while its native window is hidden.
content::WebContents* ProbePopupContents(shaar_engine*, shaar_profile*,
                                         shaar_window*, shaar_tab*,
                                         std::string_view popup_id);
// Inputs evaluated when retargeting an open popup on owner tab close or
// resolving the active tab for an embedded popup prompt.
struct PopupTargetFacts {
  bool engine_quitting = false;
  bool window_closing = false;
  bool browser_closing = false;
  bool browser_is_off_the_record = false;
  bool browser_matches_window_profile = false;
  bool browser_is_active_in_window = false;
  bool active_tab_matches_browser = false;
  bool active_tab_matches_window = false;
  bool active_tab_is_closing_tab = false;
};

// True only when a popup may target the active tab of the same regular profile
// and window. Never crosses profiles, windows, or into a private window.
bool CanUsePopupTarget(const PopupTargetFacts& facts,
                       bool require_active_browser);

// Resolves the currently active regular tab's WebContents in the popup's own
// profile and window when a prompt originates from an embedded extension popup
// (for example chrome.permissions.request).
content::WebContents* OwnerTabContentsForPopup(shaar_engine*,
                                               content::WebContents* popup_contents);
bool RegisterBundledManager(Profile*);
std::string_view FrameworkDevToolsID(std::string_view name);
bool FrameworkDevToolsManifestIsLocal(std::string_view manifest);
bool ValidFrameworkDevToolsPath(const base::FilePath& root,
                                const base::FilePath& requested);
bool RegisterBundledFrameworkDevTools(Profile*, std::string* failure);
void ClosePopupsForWindow(shaar_engine*, shaar_window*);
void ClosePopupsForTab(shaar_engine*, shaar_tab*);
void ClosePopupsForBrowser(shaar_engine*, Browser*);
void ClosePopupsForEngine(shaar_engine*);
}  // namespace shaar::extensions_host

extern "C" void shaar_extensions_register(ShaarModuleRegistry* registry);

#endif  // CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_EXTENSIONS_H_
