// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_NAVIGATION_SHAAR_LOCAL_FILE_URL_H_
#define CHROME_BROWSER_SHAAR_NAVIGATION_SHAAR_LOCAL_FILE_URL_H_

#include <string_view>

class GURL;

namespace shaar::navigation {

// Shared local file URL validator used by both host-initiated `shaar_tab_open_file`
// and unhandled external OS file drop handling.
bool IsAllowedLocalFileURL(std::string_view raw_input, const GURL& parsed);

}  // namespace shaar::navigation

#endif  // CHROME_BROWSER_SHAAR_NAVIGATION_SHAAR_LOCAL_FILE_URL_H_
