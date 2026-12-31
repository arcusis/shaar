// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_DEVTOOLS_SHAAR_DEVTOOLS_FOLDER_PERMISSION_H_
#define CHROME_BROWSER_SHAAR_DEVTOOLS_SHAAR_DEVTOOLS_FOLDER_PERMISSION_H_

#include <string>

#include "base/functional/callback.h"

namespace content {
class WebContents;
}

namespace shaar::devtools {

// Host window facts checked before presenting a DevTools folder access sheet.
// AppKit queues a second sheet behind a closing folder chooser automatically,
// so an attached sheet must not cause a refusal.
struct FolderPermissionHostState {
  bool has_window = false;
  bool window_visible = false;
  bool window_miniaturized = false;
};

// Folder access may be requested only over a visible, non-miniaturized host
// window.
bool CanPromptForDirectoryPermission(const FolderPermissionHostState& state);

// Presents a native macOS sheet asking the user to confirm granting DevTools
// read/write access to a chosen folder. Always invokes `callback` at most once
// on the UI thread and never auto-approves.
void ConfirmDirectoryPermission(content::WebContents* web_contents,
                                const std::u16string& title,
                                const std::u16string& body,
                                const std::u16string& allow_label,
                                const std::u16string& cancel_label,
                                base::OnceCallback<void(bool)> callback);

}  // namespace shaar::devtools

#endif  // CHROME_BROWSER_SHAAR_DEVTOOLS_SHAAR_DEVTOOLS_FOLDER_PERMISSION_H_
