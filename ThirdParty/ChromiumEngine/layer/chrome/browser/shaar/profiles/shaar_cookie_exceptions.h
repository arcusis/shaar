// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_PROFILES_SHAAR_COOKIE_EXCEPTIONS_H_
#define CHROME_BROWSER_SHAAR_PROFILES_SHAAR_COOKIE_EXCEPTIONS_H_

#include <string_view>

#include "base/containers/span.h"

class Profile;

namespace shaar::profiles {

struct CookieException {
  std::string_view embedded_domain;
  std::string_view top_host;
};

void ApplyCookieExceptions(Profile* profile);

// Retired pairs are eligible for cleanup only. Never grant them.
void RefreshCookieExceptions(Profile* profile,
                             base::span<const CookieException> active,
                             base::span<const CookieException> retired = {});

}  // namespace shaar::profiles

#endif  // CHROME_BROWSER_SHAAR_PROFILES_SHAAR_COOKIE_EXCEPTIONS_H_
