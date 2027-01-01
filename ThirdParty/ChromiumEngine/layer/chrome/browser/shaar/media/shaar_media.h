// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_MEDIA_SHAAR_MEDIA_H_
#define CHROME_BROWSER_SHAAR_MEDIA_SHAAR_MEDIA_H_

#include <string>
#include <memory>
#include <optional>

#include "base/values.h"
#include "chrome/browser/shaar/engine/shaar_module_registry.h"
#include "services/media_session/public/mojom/media_session.mojom.h"

namespace content {
class MediaSession;
class WebContents;
}

namespace shaar::media {

class MediaTracker;
using MediaTrackerPtr = std::unique_ptr<MediaTracker, void (*)(MediaTracker*)>;

MediaTrackerPtr CreateMediaTracker(
    shaar_engine* engine, content::WebContents* contents,
    std::string profile_id, std::string session_id,
    std::string window_id, std::string tab_id);
bool ObservesSessionForTesting(const MediaTracker* tracker);
void RetargetMediaTracker(MediaTracker* tracker,
                          content::WebContents* new_contents);

// Mutes or unmutes a tab for the user. It counts until the user changes it;
// without this reason Chromium takes a mute back with the next page.
void SetTabMuted(content::WebContents* contents, bool muted);

// Ducks tab audio via MediaSession multiplier (< 1.0) or soft-ramps back
// to 1.0 and stops ducking. Does not alter page JS volume or tab mute state.
void SetTabDucking(content::WebContents* contents, double multiplier);

// A tab that is put to sleep gets new contents, which would be heard again. They
// take the mute over with its reason, so that Chromium's sound setting of the
// site still decides about its own mute when the tab wakes up.
void CarryMuteOver(content::WebContents* old_contents,
                   content::WebContents* new_contents);

void BindRuntimeServices();
std::u16string VolumeScriptForTesting(double value);
std::u16string ElementActionScriptForTesting(uint32_t command, double value);

// Pure helpers used by the handler and its focused unit tests.
void ApplyPictureInPictureState(base::DictValue& state, bool active);
bool ValidPosition(double position, std::optional<double> duration,
                   double rate, double age_ms);
bool IsValidControl(uint32_t command, double value, bool has_value);
bool PerformCallAction(content::MediaSession* session,
                       media_session::mojom::MediaSessionAction action);
bool MapSessionAction(uint32_t command,
                     media_session::mojom::MediaSessionAction* action);

}  // namespace shaar::media

shaar_error_code HandleMediaOperation(
    shaar::ShaarEngineContext*, shaar_engine*, shaar_scope, shaar_window*,
    shaar_tab*, shaar_operation, shaar_bytes, shaar_request_id, shaar_reply_fn,
    void*, shaar_error*);
extern "C" void shaar_media_register(ShaarModuleRegistry* registry);

#endif  // CHROME_BROWSER_SHAAR_MEDIA_SHAAR_MEDIA_H_
