// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_MEDIA_SHAAR_MEDIA_PERMISSION_H_
#define CHROME_BROWSER_SHAAR_MEDIA_SHAAR_MEDIA_PERMISSION_H_

#include <optional>
#include <string_view>

#include "base/functional/callback.h"
#include "chrome/browser/shaar/media/shaar_media_device_choice.h"
#include "chrome/browser/shaar/public/shaar_engine.h"

namespace content {
class WebContents;
struct MediaStreamRequest;
}

namespace shaar::media {

void StartCaptureObserving(shaar_engine* engine);
void StopCaptureObserving();

// Ends every use of the camera, the microphone or a shared screen that the page
// of a tab started.
void StopCapturing(content::WebContents* contents);

// Called only by Chromium's website camera/microphone handler. The callback
// owns the pending device decision and defaults to denial on every failure.
void RequestWebsiteMediaPermission(
    content::WebContents* contents, const content::MediaStreamRequest& request,
    base::OnceCallback<void(bool)> decision);

// A missing request returns nullopt. A stale or mismatched request resolves
// the held device callback as denied and returns false. An allowed request
// grants the chosen devices for the kinds it asked for (see
// ScopedPreferredCaptureDevices).
std::optional<bool> ResolveWebsiteMediaPermission(
    shaar_engine* engine, content::WebContents* contents,
    std::string_view request_id, bool accepted,
    const MediaDeviceChoice& devices);

}  // namespace shaar::media

#endif  // CHROME_BROWSER_SHAAR_MEDIA_SHAAR_MEDIA_PERMISSION_H_
