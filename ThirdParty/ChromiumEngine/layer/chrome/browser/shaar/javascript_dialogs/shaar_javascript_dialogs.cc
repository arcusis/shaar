// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/javascript_dialogs/shaar_javascript_dialogs.h"

#include <map>
#include <cstddef>
#include <optional>
#include <string>
#include <string_view>
#include <utility>
#include <vector>

#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/functional/bind.h"
#include "base/no_destructor.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "base/strings/utf_string_conversions.h"
#include "base/uuid.h"
#include "base/values.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/engine/shaar_module_registry.h"
#include "chrome/browser/shaar/lifecycle/shaar_lifecycle.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/web_contents.h"
#include "url/origin.h"

namespace shaar::javascript_dialogs {
namespace {

struct PendingDialog {
  shaar_engine* engine;
  content::WebContents* contents;
  std::string profile_id;
  // Empty for a page in a regular window.
  std::string session_id;
  std::string window_id;
  std::string tab_id;
  content::JavaScriptDialogManager::DialogClosedCallback callback;
  content::JavaScriptDialogType type;
  bool before_unload;
};

std::map<std::string, PendingDialog>& Pending() {
  static base::NoDestructor<std::map<std::string, PendingDialog>> pending;
  return *pending;
}

void Expire(std::string id);

// The tab whose dialog the host may show or answer. It does not have to be
// selected: the host refuses a dialog that nobody waits for. A quit still asks
// before closing a page, so its question is found during one too, and in a
// private window as well.
std::optional<windows_tabs::PageTab> FindDialogTab(
    shaar_engine* engine, content::WebContents* contents, bool before_unload) {
  if (before_unload) {
    auto tab = windows_tabs::FindTabOfLeavingPage(contents);
    return tab && tab->engine == engine ? tab : std::nullopt;
  }
  const auto tab = windows_tabs::Registry().FindRegularTab(engine, contents);
  if (!tab)
    return std::nullopt;
  return windows_tabs::PageTab{.engine = tab->engine,
                               .window = tab->window,
                               .tab = tab->tab,
                               .profile_id = tab->profile_id,
                               .window_id = tab->window_id,
                               .tab_id = tab->tab_id};
}

bool IsActiveOwnedTab(shaar_engine* engine, content::WebContents* contents,
                      bool before_unload, windows_tabs::PageTab* identity) {
  auto tab = FindDialogTab(engine, contents, before_unload);
  const bool regular_profile = contents && contents->GetBrowserContext() &&
      !contents->GetBrowserContext()->IsOffTheRecord();
  if (!DialogMayBePresented(tab.has_value(), regular_profile, before_unload))
    return false;
  *identity = std::move(*tab);
  return true;
}

// Whether the caller's profile or private session is the one of the page.
bool ScopeOwnsDialog(shaar::ShaarEngineContext* context, shaar_engine* engine,
                     shaar_scope scope, const PendingDialog& pending) {
  std::string_view session_id;
  if (scope.private_session) {
    if (!context->private_sessions ||
        !context->private_sessions->Resolve(engine, scope.private_session,
                                            nullptr, nullptr, nullptr,
                                            &session_id))
      return false;
  }
  return DialogBelongsToScope(pending.session_id,
                              scope.private_session != nullptr, session_id);
}

bool Start(shaar_engine* engine, content::WebContents* contents,
           content::JavaScriptDialogType type, const std::u16string& message,
           const std::u16string& default_prompt, bool before_unload,
           content::JavaScriptDialogManager::DialogClosedCallback* callback) {
  windows_tabs::PageTab identity;
  if (!callback || callback->is_null() || !lifecycle::EngineIsReady(engine) || !contents ||
      !IsActiveOwnedTab(engine, contents, before_unload, &identity) || !HasRoomFor(contents, before_unload))
    return false;
  const std::string id = base::Uuid::GenerateRandomV4().AsLowercaseString();
  base::DictValue payload;
  payload.Set("schemaVersion", 1);
  payload.Set("kind", "javascriptDialogRequested");
  payload.Set("id", id);
  payload.Set("dialogType", before_unload ? "beforeUnload" :
      type == content::JAVASCRIPT_DIALOG_TYPE_ALERT ? "alert" :
      type == content::JAVASCRIPT_DIALOG_TYPE_CONFIRM ? "confirm" : "prompt");
  payload.Set("pageURL", contents->GetLastCommittedURL().spec());
  payload.Set("origin",
              url::Origin::Create(contents->GetLastCommittedURL()).Serialize());
  payload.Set("message", before_unload ? "" : base::UTF16ToUTF8(message));
  payload.Set("defaultPrompt", before_unload ? "" : base::UTF16ToUTF8(default_prompt));
  std::string json;
  if (!base::JSONWriter::Write(payload, &json))
    return false;
  auto [it, inserted] = Pending().emplace(
      id, PendingDialog{engine, contents, identity.profile_id,
                        identity.session_id, identity.window_id, identity.tab_id,
                        std::move(*callback), type, before_unload});
  if (!inserted)
    return false;
  const auto emitted = EmitEvent(
      engine, SHAAR_EVENT_JAVASCRIPT_DIALOG,
      {identity.profile_id.data(), identity.profile_id.size()},
      {identity.session_id.data(), identity.session_id.size()},
      {identity.window_id.data(), identity.window_id.size()},
      {identity.tab_id.data(), identity.tab_id.size()}, {json.data(), json.size()});
  if (emitted != SHAAR_OK) {
    auto callback = std::move(it->second.callback);
    Pending().erase(it);
    std::move(callback).Run(false, {});
    return true;
  }
  // The host may have answered inside the event.
  if (Pending().contains(id)) {
    base::SequencedTaskRunner::GetCurrentDefault()->PostDelayedTask(
        FROM_HERE, base::BindOnce(&Expire, id), base::Minutes(2));
  }
  return true;
}

void Finish(const std::string& id, bool accepted, std::u16string input) {
  auto it = Pending().find(id);
  if (it == Pending().end())
    return;
  auto callback = std::move(it->second.callback);
  Pending().erase(it);
  std::move(callback).Run(accepted, input);
}

void EmitDismiss(const std::string& id, const PendingDialog& pending) {
  if (!lifecycle::EngineIsReady(pending.engine))
    return;
  base::DictValue payload;
  payload.Set("schemaVersion", 1);
  payload.Set("kind", "javascriptDialogDismissed");
  payload.Set("id", id);
  std::string json;
  if (!base::JSONWriter::Write(payload, &json))
    return;
  EmitEvent(pending.engine, SHAAR_EVENT_JAVASCRIPT_DIALOG,
            {pending.profile_id.data(), pending.profile_id.size()},
            {pending.session_id.data(), pending.session_id.size()},
            {pending.window_id.data(), pending.window_id.size()},
            {pending.tab_id.data(), pending.tab_id.size()},
            {json.data(), json.size()});
}

void Expire(std::string id) {
  auto it = Pending().find(id);
  if (it == Pending().end())
    return;
  PendingDialog pending = std::move(it->second);
  Pending().erase(it);
  EmitDismiss(id, pending);
  std::move(pending.callback).Run(SuppressedDialogAccepted(pending.type), {});
}

// Answers Leave for every open question whether to leave a page that `matches`.
template <typename Matches>
void LeaveMatching(Matches matches) {
  std::vector<std::string> ids;
  for (const auto& [id, pending] : Pending())
    if (pending.before_unload && matches(pending))
      ids.push_back(id);
  for (const auto& id : ids) {
    auto it = Pending().find(id);
    if (it != Pending().end())
      EmitDismiss(id, it->second);
    Finish(id, true, {});
  }
}

void ReplyLater(shaar_request_id request_id, shaar_reply_fn reply,
                void* reply_context) {
  shaar_result result{};
  result.size = sizeof(result);
  result.request_id = request_id;
  result.error.size = sizeof(result.error);
  result.error.code = SHAAR_OK;
  reply(reply_context, &result);
}

shaar_error_code Fail(shaar_error* error, shaar_error_code code) {
  if (error && error->size >= offsetof(shaar_error, code) + sizeof(error->code))
    error->code = code;
  return code;
}

}  // namespace

bool DialogMayBePresented(bool is_owned_tab, bool is_regular_profile,
                          bool before_unload) {
  // Without its question a page in a private window could not be closed, or
  // would lose what the user typed. No other dialog shows there.
  return is_owned_tab && (is_regular_profile || before_unload);
}

bool DialogBelongsToScope(std::string_view dialog_session, bool private_scope,
                          std::string_view scope_session) {
  return private_scope ? !dialog_session.empty() &&
                             dialog_session == scope_session
                       : dialog_session.empty();
}

bool SuppressedDialogAccepted(content::JavaScriptDialogType type) {
  return type == content::JAVASCRIPT_DIALOG_TYPE_ALERT;
}

bool HasRoomFor(content::WebContents* contents, bool before_unload) {
  if (before_unload)
    return true;
  size_t waiting = 0;
  for (const auto& [id, pending] : Pending()) {
    if (pending.before_unload)
      continue;
    if (pending.contents == contents)
      return false;
    ++waiting;
  }
  return waiting < 64;
}

Manager::Manager() = default;
Manager::~Manager() = default;

void Manager::RunJavaScriptDialog(
    content::WebContents* web_contents,
    content::RenderFrameHost* render_frame_host,
    content::JavaScriptDialogType dialog_type,
    const std::u16string& message_text,
    const std::u16string& default_prompt_text,
    DialogClosedCallback callback,
    bool* did_suppress_message) {
  *did_suppress_message = false;
  (void)render_frame_host;
  if (!Start(lifecycle::ActiveEngine(), web_contents, dialog_type, message_text,
             default_prompt_text, false, &callback)) {
    std::move(callback).Run(SuppressedDialogAccepted(dialog_type), {});
  }
}

void Manager::RunBeforeUnloadDialog(content::WebContents* web_contents,
                                    content::RenderFrameHost* render_frame_host,
                                    bool is_reload,
                                    DialogClosedCallback callback) {
  (void)render_frame_host;
  (void)is_reload;
  shaar_engine* engine = lifecycle::ActiveEngine();
  if (lifecycle::QuitSkipsBeforeUnload(engine) ||
      windows_tabs::WindowOfPageIsClosing(web_contents)) {
    std::move(callback).Run(true, {});
    return;
  }
  if (!Start(engine, web_contents, content::JAVASCRIPT_DIALOG_TYPE_CONFIRM,
             {}, {}, true, &callback))
    std::move(callback).Run(false, {});
}

void LeavePendingBeforeUnload(shaar_engine* engine) {
  LeaveMatching([engine](const PendingDialog& pending) {
    return pending.engine == engine;
  });
}

void LeavePendingBeforeUnloadInWindow(shaar_engine* engine,
                                      std::string_view window_id) {
  LeaveMatching([engine, window_id](const PendingDialog& pending) {
    return pending.engine == engine && pending.window_id == window_id;
  });
}

content::JavaScriptDialogManager* GetManager() {
  static base::NoDestructor<Manager> manager;
  return manager.get();
}

bool ClosePendingDialogs(content::WebContents* contents, bool accepted,
                         const std::u16string& input) {
  std::vector<std::string> ids;
  for (const auto& [id, pending] : Pending())
    if (contents && pending.contents == contents)
      ids.push_back(id);
  for (const auto& id : ids) {
    auto it = Pending().find(id);
    if (it != Pending().end())
      EmitDismiss(id, it->second);
    Finish(id, accepted, input);
  }
  return !ids.empty();
}

void AddPendingDialogForTesting(
    shaar_engine* engine, content::WebContents* contents, bool before_unload,
    content::JavaScriptDialogManager::DialogClosedCallback callback,
    std::string window_id) {
  const std::string id = base::Uuid::GenerateRandomV4().AsLowercaseString();
  Pending().emplace(
      id, PendingDialog{engine, contents, {}, {}, std::move(window_id), {},
                        std::move(callback),
                        content::JAVASCRIPT_DIALOG_TYPE_CONFIRM, before_unload});
}

bool Manager::HandleJavaScriptDialog(content::WebContents* web_contents,
                                     bool accept,
                                     const std::u16string* prompt_override) {
  // DevTools has answered Chromium already; the callback ignores a second run.
  return ClosePendingDialogs(web_contents, accept,
                             prompt_override ? *prompt_override : u"");
}

void Manager::CancelDialogs(content::WebContents* web_contents, bool reset_state) {
  (void)reset_state;
  ClosePendingDialogs(web_contents, false, {});
}

void Register(ShaarModuleRegistry* registry) {
  if (!registry)
    return;
  registry->Register(SHAAR_OP_JAVASCRIPT_DIALOG_REPLY,
                     SHAAR_OP_JAVASCRIPT_DIALOG_REPLY,
                     &HandleJavaScriptDialogOperation);
}

extern "C" void shaar_javascript_dialogs_register(
    ShaarModuleRegistry* registry) {
  Register(registry);
}

shaar_error_code HandleJavaScriptDialogOperation(
    shaar::ShaarEngineContext* context, shaar_engine* engine, shaar_scope scope,
    shaar_window* window, shaar_tab* tab, shaar_operation operation,
    shaar_bytes args_json, shaar_request_id request_id, shaar_reply_fn reply,
    void* reply_context, shaar_error* error) {
  if (operation != SHAAR_OP_JAVASCRIPT_DIALOG_REPLY || !context ||
      !context->browser_tabs || !window ||
      !tab || !reply || !request_id ||
      (scope.profile == nullptr) == (scope.private_session == nullptr) ||
      !args_json.data || args_json.size == 0 || args_json.size > 8192)
    return Fail(error, SHAAR_INVALID_ARGUMENT);
  auto parsed = base::JSONReader::Read(
      std::string_view(args_json.data, args_json.size), base::JSON_PARSE_RFC);
  if (!parsed || !parsed->is_dict() ||
      parsed->GetDict().FindInt("schemaVersion") != 1)
    return Fail(error, SHAAR_INVALID_ARGUMENT);
  const std::string* id = parsed->GetDict().FindString("id");
  const std::string* input = parsed->GetDict().FindString("input");
  const std::optional<bool> accepted = parsed->GetDict().FindBool("accepted");
  if (!id || !input || input->size() > 4096 || !accepted)
    return Fail(error, SHAAR_INVALID_ARGUMENT);
  auto pending = Pending().find(*id);
  content::WebContents* contents = context->browser_tabs->FindWebContents(
      engine, window, tab);
  if (pending == Pending().end() || pending->second.engine != engine ||
      !ScopeOwnsDialog(context, engine, scope, pending->second) ||
      pending->second.contents != contents || pending->second.tab_id !=
          shaar::windows_tabs::Registry().TabID(engine, window, tab))
    return Fail(error, SHAAR_NOT_FOUND);
  const bool allow = *accepted &&
      FindDialogTab(engine, contents, pending->second.before_unload).has_value();
  Finish(*id, allow, allow ? base::UTF8ToUTF16(*input) : std::u16string());
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(&ReplyLater, request_id, reply, reply_context));
  return SHAAR_OK;
}

}  // namespace shaar::javascript_dialogs
