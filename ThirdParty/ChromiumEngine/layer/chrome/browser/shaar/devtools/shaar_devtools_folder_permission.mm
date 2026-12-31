// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/devtools/shaar_devtools_folder_permission.h"

#import <AppKit/AppKit.h>

#include <memory>
#include <utility>

#include "base/check.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"

namespace shaar::devtools {
namespace {

class DirectoryPermissionPrompt final : public content::WebContentsObserver {
 public:
  DirectoryPermissionPrompt(content::WebContents* web_contents,
                            NSWindow* host,
                            NSWindow* sheet,
                            base::OnceCallback<void(bool)> callback)
      : content::WebContentsObserver(web_contents),
        contents_(web_contents->GetWeakPtr()),
        host_(host),
        sheet_(sheet),
        callback_(std::move(callback)) {}

  ~DirectoryPermissionPrompt() override { Resolve(false); }

  void OnSheetResponse(NSModalResponse response) {
    const bool allowed =
        response == NSAlertFirstButtonReturn && contents_ != nullptr;
    Resolve(allowed);
  }

  void WebContentsDestroyed() override {
    if (host_ && sheet_) {
      [host_ endSheet:sheet_ returnCode:NSModalResponseCancel];
    }
    Resolve(false);
  }

 private:
  void Resolve(bool allowed) {
    Observe(nullptr);
    if (callback_) {
      std::move(callback_).Run(allowed);
    }
  }

  base::WeakPtr<content::WebContents> contents_;
  __weak NSWindow* host_ = nil;
  __weak NSWindow* sheet_ = nil;
  base::OnceCallback<void(bool)> callback_;
};

NSAlert* BuildDirectoryPermissionAlert(const std::u16string& title,
                                       const std::u16string& body,
                                       const std::u16string& allow_label,
                                       const std::u16string& cancel_label) {
  NSAlert* alert = [[NSAlert alloc] init];
  alert.alertStyle = NSAlertStyleInformational;
  alert.messageText = base::SysUTF16ToNSString(title);
  alert.informativeText = base::SysUTF16ToNSString(body);

  // Place Allow in the standard macOS confirmation slot, but clear its Return
  // key equivalent so accidental Enter never grants filesystem write access.
  NSButton* allow_button =
      [alert addButtonWithTitle:base::SysUTF16ToNSString(allow_label)];
  allow_button.keyEquivalent = @"";

  NSButton* cancel_button =
      [alert addButtonWithTitle:base::SysUTF16ToNSString(cancel_label)];
  cancel_button.keyEquivalent = @"\033";

  alert.window.initialFirstResponder = cancel_button;
  return alert;
}

}  // namespace

bool CanPromptForDirectoryPermission(const FolderPermissionHostState& state) {
  return state.has_window && state.window_visible &&
         !state.window_miniaturized && !state.has_attached_sheet;
}

void ConfirmDirectoryPermission(content::WebContents* web_contents,
                                const std::u16string& title,
                                const std::u16string& body,
                                const std::u16string& allow_label,
                                const std::u16string& cancel_label,
                                base::OnceCallback<void(bool)> callback) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (!web_contents) {
    std::move(callback).Run(false);
    return;
  }

  NSWindow* host = web_contents->GetTopLevelNativeWindow().GetNativeNSWindow();
  const FolderPermissionHostState state{
      .has_window = host != nil,
      .window_visible = host != nil && static_cast<bool>(host.visible),
      .window_miniaturized =
          host != nil && static_cast<bool>(host.miniaturized),
      .has_attached_sheet = host != nil && host.attachedSheet != nil,
  };
  if (!CanPromptForDirectoryPermission(state)) {
    std::move(callback).Run(false);
    return;
  }

  NSAlert* alert =
      BuildDirectoryPermissionAlert(title, body, allow_label, cancel_label);
  auto prompt = std::make_shared<DirectoryPermissionPrompt>(
      web_contents, host, alert.window, std::move(callback));
  [alert beginSheetModalForWindow:host
                completionHandler:^(NSModalResponse response) {
                  prompt->OnSheetResponse(response);
                }];
}

}  // namespace shaar::devtools
