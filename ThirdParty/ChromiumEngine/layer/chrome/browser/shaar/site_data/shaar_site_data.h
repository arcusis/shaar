// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_SITE_DATA_SHAAR_SITE_DATA_H_
#define CHROME_BROWSER_SHAAR_SITE_DATA_SHAAR_SITE_DATA_H_

#include <string_view>
#include <string>

#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/engine/shaar_module_registry.h"

class GURL;

namespace shaar {
struct SiteDataModuleHandlers {
  ShaarModuleRegistry::Handler submit = nullptr;
};
}

shaar_error_code HandleSiteDataOperation(
    shaar::ShaarEngineContext*, shaar_engine*, shaar_scope, shaar_window*,
    shaar_tab*, shaar_operation, shaar_bytes, shaar_request_id, shaar_reply_fn,
    void*, shaar_error*);
extern "C" void shaar_site_data_register(ShaarModuleRegistry* registry);
bool IsValidSiteDataOriginForTesting(std::string_view origin);
// The clearing of SHAAR_OP_SITE_COOKIES_CLEAR without its checks of the selected
// tab, which need a browser window.
shaar_error_code ClearSiteCookiesForTesting(
    Profile* profile, const GURL& origin, shaar_engine* engine,
    std::string profile_id, shaar_reply_fn reply, void* context,
    shaar_request_id request_id, shaar_error* error);
std::string SiteSecurityLevelForTesting(std::string_view url,
                                        bool certificate_error);

#endif  // CHROME_BROWSER_SHAAR_SITE_DATA_SHAAR_SITE_DATA_H_
