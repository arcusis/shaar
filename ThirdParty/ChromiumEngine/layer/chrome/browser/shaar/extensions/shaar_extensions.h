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
#include "base/files/file_path.h"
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
// Resolves the owning regular tab's WebContents when a prompt originates from
// an embedded extension popup (for example chrome.permissions.request).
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
