// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_JAVASCRIPT_DIALOGS_SHAAR_JAVASCRIPT_DIALOGS_H_
#define CHROME_BROWSER_SHAAR_JAVASCRIPT_DIALOGS_SHAAR_JAVASCRIPT_DIALOGS_H_

#include <string_view>

#include "content/public/browser/javascript_dialog_manager.h"
#include "chrome/browser/shaar/engine/shaar_module_registry.h"

namespace content {
class WebContents;
}

namespace shaar::javascript_dialogs {

class Manager final : public content::JavaScriptDialogManager {
 public:
  Manager();
  ~Manager() override;

  void RunJavaScriptDialog(content::WebContents* web_contents,
                           content::RenderFrameHost* render_frame_host,
                           content::JavaScriptDialogType dialog_type,
                           const std::u16string& message_text,
                           const std::u16string& default_prompt_text,
                           DialogClosedCallback callback,
                           bool* did_suppress_message) override;
  void RunBeforeUnloadDialog(content::WebContents* web_contents,
                             content::RenderFrameHost* render_frame_host,
                             bool is_reload,
                             DialogClosedCallback callback) override;
  // DevTools Page.handleJavaScriptDialog answers Chromium itself and then
  // calls this, so the host must close the prompt it still shows.
  bool HandleJavaScriptDialog(content::WebContents* web_contents, bool accept,
                              const std::u16string* prompt_override) override;
  void CancelDialogs(content::WebContents* web_contents,
                     bool reset_state) override;
};

void Register(ShaarModuleRegistry* registry);
content::JavaScriptDialogManager* GetManager();
bool DialogMayBePresented(bool is_owned_tab, bool is_regular_profile,
                          bool before_unload);
// A private session answers only for its own pages, and a profile never for
// those. `dialog_session` is empty for a page in a regular window.
bool DialogBelongsToScope(std::string_view dialog_session, bool private_scope,
                          std::string_view scope_session);
bool SuppressedDialogAccepted(content::JavaScriptDialogType type);
// Each page waits in one alert, confirm or prompt at a time. The question
// whether to leave a page always has room, or the page would stay unseen.
bool HasRoomFor(content::WebContents* contents, bool before_unload);
// Answers Leave for every beforeunload prompt of `engine` the host still
// shows, and tells the host to close them.
void LeavePendingBeforeUnload(shaar_engine* engine);
// The same for the pages of one window, which has begun to close.
void LeavePendingBeforeUnloadInWindow(shaar_engine* engine,
                                      std::string_view window_id);
// Finishes every prompt of `contents` with `accepted` and tells the host to
// close it. False when `contents` has no prompt.
bool ClosePendingDialogs(content::WebContents* contents, bool accepted,
                         const std::u16string& input);
// Records a prompt without a host event, so tests can close it.
void AddPendingDialogForTesting(
    shaar_engine* engine, content::WebContents* contents, bool before_unload,
    content::JavaScriptDialogManager::DialogClosedCallback callback,
    std::string window_id = {});
shaar_error_code HandleJavaScriptDialogOperation(
    shaar::ShaarEngineContext*, shaar_engine*, shaar_scope, shaar_window*,
    shaar_tab*, shaar_operation, shaar_bytes, shaar_request_id, shaar_reply_fn,
    void*, shaar_error*);

}  // namespace shaar::javascript_dialogs

#endif  // CHROME_BROWSER_SHAAR_JAVASCRIPT_DIALOGS_SHAAR_JAVASCRIPT_DIALOGS_H_
