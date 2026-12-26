// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_CHOOSER_SHAAR_DEVICE_CHOOSER_H_
#define CHROME_BROWSER_SHAAR_CHOOSER_SHAAR_DEVICE_CHOOSER_H_

#include <memory>
#include <optional>
#include <string>

#include "base/functional/callback.h"
#include "base/values.h"
#include "chrome/browser/shaar/engine/shaar_module_registry.h"

namespace content {
class RenderFrameHost;
}

namespace permissions {
class ChooserController;
}

namespace shaar::chooser {

struct DeviceChooserDecision {
  std::string id;
  bool select = false;
  std::string option_id;
};

std::optional<DeviceChooserDecision> ParseDeviceChooserDecision(
    const base::DictValue& value);

base::OnceClosure ShowDeviceChooser(
    content::RenderFrameHost* owner,
    std::unique_ptr<permissions::ChooserController> controller);

}  // namespace shaar::chooser

shaar_error_code HandleDeviceChooserDecision(
    shaar::ShaarEngineContext*, shaar_engine*, shaar_scope, shaar_window*,
    shaar_tab*, shaar_operation, shaar_bytes, shaar_request_id, shaar_reply_fn,
    void*, shaar_error*);
extern "C" void shaar_device_chooser_register(ShaarModuleRegistry* registry);

#endif  // CHROME_BROWSER_SHAAR_CHOOSER_SHAAR_DEVICE_CHOOSER_H_
