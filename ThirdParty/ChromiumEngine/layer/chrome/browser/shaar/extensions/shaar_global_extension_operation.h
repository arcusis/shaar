// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_GLOBAL_EXTENSION_OPERATION_H_
#define CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_GLOBAL_EXTENSION_OPERATION_H_

#include <optional>
#include <set>
#include <string>

#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/public/shaar_engine.h"

// Handles SHAAR_OP_EXTENSION_GLOBAL_SET. The scope is exactly one regular
// profile, the acting profile. Its existing storage seeds a promotion. A
// demotion restores the shared data into every loaded regular profile that has
// the extension installed (the acting profile need not be one), and changes the
// global set only after all of those copies succeeded. Arguments,
// schemaVersion 1:
//   {"action":"sync","extensionIds":[...]}
//   {"action":"promote","extensionId":"...","extensionIds":[...]}
//   {"action":"demote","extensionId":"...","extensionIds":[...]}
// `extensionIds` is always the full global set after the change. The reply is
//   {"schemaVersion":1,"applied":true,"globalExtensionIds":[...]}
// and completes once any storage copy has finished.
shaar_error_code HandleGlobalExtensionOperation(shaar::ShaarEngineContext*,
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

namespace shaar::extensions_host {

enum class GlobalExtensionAction { kSync, kPromote, kDemote };

struct GlobalExtensionRequest {
  GlobalExtensionAction action = GlobalExtensionAction::kSync;
  // Empty for kSync.
  std::string extension_id;
  std::set<std::string> extension_ids;
};

// Parses and validates one request body. Returns nullopt for anything that is
// not the exact schema above.
std::optional<GlobalExtensionRequest> ParseGlobalExtensionRequest(
    shaar_bytes args);

}  // namespace shaar::extensions_host

#endif  // CHROME_BROWSER_SHAAR_EXTENSIONS_SHAAR_GLOBAL_EXTENSION_OPERATION_H_
