// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_MEDIA_SHAAR_SYSTEM_CAPTURE_PICKER_H_
#define CHROME_BROWSER_SHAAR_MEDIA_SHAAR_SYSTEM_CAPTURE_PICKER_H_

#include <optional>

#include "base/functional/callback.h"
#include "content/public/browser/desktop_media_id.h"

// The picker of macOS for one window or one screen. The whole app has only one,
// and nothing can take it off the screen. So the next request has to wait until
// the person answered the first one, also when nobody needs that answer any
// more: otherwise it would go to the wrong page.
namespace shaar::desktop_capture {

// Runs on the UI thread, without a choice when the person cancelled, the picker
// failed or nobody answered it for minutes. A cancelled callback is not run.
using SystemChoice =
    base::OnceCallback<void(std::optional<content::DesktopMediaID>)>;

// False while the picker is open for another request.
bool OpenSystemPicker(content::DesktopMediaID::Type type, SystemChoice done);

// Lets go of a chosen window or screen that no capture will use.
void ReleaseSystemChoice(const content::DesktopMediaID& choice);

// The two calls into Chromium.
struct SystemPickerBackend {
  using Id = content::DesktopMediaID::Id;
  base::RepeatingCallback<void(content::DesktopMediaID::Type,
                               base::OnceCallback<void(Id)> created,
                               base::OnceCallback<void(Id)> chosen,
                               base::OnceClosure ended)>
      open;
  base::RepeatingCallback<void(content::DesktopMediaID)> close;
};
// Also forgets an open picker. Without a value the real one is back.
void SetSystemPickerBackendForTesting(
    std::optional<SystemPickerBackend> backend);

}  // namespace shaar::desktop_capture

#endif  // CHROME_BROWSER_SHAAR_MEDIA_SHAAR_SYSTEM_CAPTURE_PICKER_H_
