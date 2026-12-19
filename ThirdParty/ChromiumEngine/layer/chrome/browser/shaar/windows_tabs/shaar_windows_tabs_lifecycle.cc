// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/public/shaar_engine.h"

#include <pthread.h>

#include <algorithm>
#include <cstdint>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

#include "base/files/file_path.h"
#include "base/functional/bind.h"
#include "base/uuid.h"
#include "base/json/json_writer.h"
#include "base/location.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/ref_counted_memory.h"
#include "base/no_destructor.h"
#include "base/scoped_observation.h"
#include "base/strings/string_util.h"
#include "base/task/sequenced_task_runner.h"
#include "base/values.h"
#include "components/favicon/content/content_favicon_driver.h"
#include "components/favicon/core/favicon_driver_observer.h"
#include "chrome/browser/printing/print_view_manager.h"
#include "chrome/browser/printing/print_view_manager_common.h"
#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/devtools/shaar_devtools.h"
#include "chrome/browser/shaar/extensions/shaar_extensions.h"
#include "chrome/browser/shaar/media/shaar_media.h"
#include "chrome/browser/shaar/devtools/shaar_agent_bridge.h"
#include "chrome/browser/shaar/private_sessions/shaar_private_sessions.h"
#include "chrome/browser/shaar/navigation/shaar_navigation.h"
#include "chrome/browser/shaar/tab_lifecycle/shaar_tab_lifecycle.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "chrome/browser/shaar/save_prompts/shaar_save_prompts.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/browser_window.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/browser_window/public/create_browser_window.h"
#include "chrome/browser/ui/browser_window/public/browser_collection_observer.h"
#include "chrome/browser/ui/browser_window/public/global_browser_collection.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/browser/ui/tabs/tab_strip_model_observer.h"
#include "components/sessions/core/session_id.h"
#include "content/public/browser/save_page_type.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "third_party/blink/public/mojom/window_features/window_features.mojom.h"
#include "ui/gfx/image/image.h"
#include "url/gurl.h"

struct shaar_window {
  uint64_t generation;
  shaar_engine* engine;
  shaar_window_kind kind;
  shaar_private_session* private_session;
  std::string id;
  std::string profile_id;
  std::string session_id;
};

void CleanupTab(uint64_t serial);
struct shaar_tab;
void RebindFavicon(shaar_tab* tab);
void RetargetDiscardedTab(shaar_tab* tab, content::WebContents* new_contents);

struct shaar_tab : content::WebContentsObserver,
                   favicon::FaviconDriverObserver {
  shaar_tab(content::WebContents* contents, uint64_t serial)
      : content::WebContentsObserver(contents), serial(serial) {}
  void RetargetWebContents(content::WebContents* contents) {
    Observe(contents);
  }
  void AboutToBeDiscarded(content::WebContents* new_contents) override {
    RetargetDiscardedTab(this, new_contents);
  }
  void WasDiscarded() override {
    // Replace-path discard attaches tab helpers, including the favicon
    // driver, only after AboutToBeDiscarded returns.
    RebindFavicon(this);
    shaar::tab_lifecycle::NoteDiscarded(engine, profile_id, session_id,
                                        window_id, tab_id, web_contents());
  }
  void WebContentsDestroyed() override {
    shaar::save_prompts::DismissSavePromptsForDestroyedContents(
        web_contents());
    favicon_observation.Reset();
    // Drop the WebContents pointer before a queued view update can request it.
    shaar::agent_bridge::RevokeForTab(engine, this);
    Browser* closing = browser;
    auto& registry = shaar::windows_tabs::Registry();
    registry.UnbindTab(engine, window, this);
    // WebContentsDestroyed runs before TabStripEmpty closes the Browser.
    // Drop the raw pointer while the object is still alive.
    if (closing && !registry.BrowserHasBoundTabs(closing))
      registry.RetireClosingBrowser(closing);
    base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&CleanupTab, serial));
  }
  void DidToggleFullscreenModeForTab(bool entered_fullscreen,
                                     bool will_cause_resize) override {
    if (!engine || tab_id.empty())
      return;
    base::DictValue payload;
    payload.Set("kind", "fullscreen");
    payload.Set("schemaVersion", 1);
    payload.Set("active", entered_fullscreen);
    std::string json;
    base::JSONWriter::Write(base::Value(std::move(payload)), &json);
    shaar::EmitEvent(engine, SHAAR_EVENT_TAB,
                     {profile_id.data(), profile_id.size()},
                     {session_id.data(), session_id.size()},
                     {window_id.data(), window_id.size()},
                     {tab_id.data(), tab_id.size()},
                     {json.data(), json.size()});
  }
  void OnFaviconUpdated(favicon::FaviconDriver* driver,
                        NotificationIconType icon_type,
                        const GURL& icon_url,
                        bool icon_url_changed,
                        const gfx::Image& image) override {
    if (icon_type != NON_TOUCH_16_DIP)
      return;
    favicon_png.clear();
    if (navigation)
      navigation->EmitInitialState();
  }
  const uint64_t serial;
  shaar_engine* engine;
  shaar_window* window;
  Browser* browser;
  shaar_profile* profile;
  shaar_private_session* private_session;
  std::string profile_id;
  std::string session_id;
  std::string window_id;
  std::string tab_id;
  std::unique_ptr<shaar::navigation::NavigationObserver> navigation;
  shaar::media::MediaTrackerPtr media{nullptr, nullptr};
  base::ScopedObservation<favicon::FaviconDriver,
                          favicon::FaviconDriverObserver>
      favicon_observation{this};
  std::string favicon_png;
};

void RebindFavicon(shaar_tab* tab) {
  if (!tab || tab->favicon_observation.IsObserving())
    return;
  content::WebContents* contents = tab->web_contents();
  if (!contents)
    return;
  if (auto* driver = favicon::ContentFaviconDriver::FromWebContents(contents))
    tab->favicon_observation.Observe(driver);
}

void RetargetDiscardedTab(shaar_tab* tab, content::WebContents* new_contents) {
  // The preserve path discards in place and passes the same WebContents.
  if (!tab || !new_contents || new_contents == tab->web_contents())
    return;
  const bool can_bind =
      tab->engine && tab->window && tab->browser && !tab->tab_id.empty();
  if (!can_bind) {
    shaar::windows_tabs::Registry().UnbindTab(tab->engine, tab->window, tab);
    tab->RetargetWebContents(nullptr);
    tab->favicon_observation.Reset();
    tab->navigation.reset();
    tab->media.reset();
    return;
  }
  auto& registry = shaar::windows_tabs::Registry();
  registry.UnbindTab(tab->engine, tab->window, tab);
  tab->RetargetWebContents(new_contents);
  registry.BindTab(tab->engine, tab->window, tab, tab->tab_id, tab->browser,
                   new_contents);
  if (registry.FindWebContents(tab->engine, tab->window, tab) != new_contents) {
    registry.UnbindTab(tab->engine, tab->window, tab);
    tab->RetargetWebContents(nullptr);
    tab->favicon_observation.Reset();
    tab->navigation.reset();
    tab->media.reset();
    return;
  }
  if (tab->navigation)
    tab->navigation->AboutToBeDiscarded(new_contents);
  if (tab->media)
    shaar::media::RetargetMediaTracker(tab->media.get(), new_contents);
  tab->favicon_observation.Reset();
}

namespace {

auto& Windows() {
  static base::NoDestructor<
      std::unordered_map<shaar_window*, std::unique_ptr<shaar_window>>>
      windows;
  return *windows;
}

auto& TabHandles() {
  static base::NoDestructor<
      std::unordered_map<shaar_tab*, std::unique_ptr<shaar_tab>>>
      tab_handles;
  return *tab_handles;
}

auto& PendingNativeTabInsertions() {
  static base::NoDestructor<std::unordered_set<content::WebContents*>> pending;
  return *pending;
}

// Keep retired addresses unavailable for the lifetime of the engine. The ABI
// passes opaque pointers without a generation token, so allocator reuse would
// otherwise allow a stale pointer to name a different live window or tab.
auto& RetiredWindows() {
  static base::NoDestructor<std::vector<std::unique_ptr<shaar_window>>> retired;
  return *retired;
}

auto& RetiredTabs() {
  static base::NoDestructor<std::vector<std::unique_ptr<shaar_tab>>> retired;
  return *retired;
}

uint64_t next_window_generation = 0;
uint64_t next_tab_serial = 0;

void AdoptEngineCreatedTab(Browser* browser, content::WebContents* contents);

shaar_window* LiveWindow(shaar_window* window) {
  auto& windows = Windows();
  auto found = windows.find(window);
  if (found == windows.end())
    return nullptr;
  shaar_window* owned = found->second.get();
  if (!owned->generation || !shaar::EngineIsLive(owned->engine) ||
      shaar::windows_tabs::Registry().FindWindowOwner(owned) != owned->engine)
    return nullptr;
  return owned;
}

bool LiveTab(shaar_tab* tab) {
  auto& tab_handles = TabHandles();
  auto found = tab_handles.find(tab);
  return found != tab_handles.end() && found->second->serial != 0 &&
         found->second->serial == tab->serial &&
         shaar::windows_tabs::Registry().FindTabWindow(tab) ==
             found->second->window;
}

void FinalizeWindow(shaar_window* window);

class TabActivationObserver final : public TabStripModelObserver {
 public:
  explicit TabActivationObserver(Browser* browser)
      : browser_(browser), model_(browser->GetTabStripModel()) {
    model_->AddObserver(this);
  }

  ~TabActivationObserver() override { model_->RemoveObserver(this); }

  void OnTabStripModelChanged(
      TabStripModel*,
      const TabStripModelChange& change,
      const TabStripSelectionChange& selection) override {
    if (change.type() == TabStripModelChange::kInserted) {
      for (const auto& inserted : change.GetInsert()->contents) {
        content::WebContents* contents = inserted.contents;
        if (!contents || PendingNativeTabInsertions().contains(contents) ||
            shaar::windows_tabs::Registry().FindRegularTabForBrowser(browser_,
                                                                       contents))
          continue;
        AdoptEngineCreatedTab(browser_, contents);
      }
    }
    if (!shaar::windows_tabs::ShouldEmitTabActivation(selection))
      return;
    auto identity = shaar::windows_tabs::Registry().FindRegularTabForBrowser(
        browser_, selection.new_contents);
    if (!identity)
      return;

    base::DictValue payload;
    payload.Set("kind", "activated");
    payload.Set("schemaVersion", 1);
    if (shaar::windows_tabs::HostActivationInProgress())
      payload.Set("source", "host");
    std::string json;
    if (!base::JSONWriter::Write(base::Value(std::move(payload)), &json))
      return;
    shaar::EmitEvent(identity->engine, SHAAR_EVENT_TAB,
                     {identity->profile_id.data(), identity->profile_id.size()},
                     {},
                     {identity->window_id.data(), identity->window_id.size()},
                     {identity->tab_id.data(), identity->tab_id.size()},
                     {json.data(), json.size()});
  }

 private:
  raw_ptr<Browser> browser_;
  raw_ptr<TabStripModel> model_;
};

class LifecycleObserver final : public BrowserCollectionObserver {
 public:
  void EnsureObserving() {
    if (!observation_.IsObserving()) {
      if (auto* collection = GlobalBrowserCollection::GetInstance())
        observation_.Observe(collection);
    }
  }

  void StopObserving() {
    observation_.Reset();
    tab_observers_.clear();
  }

  void ObserveTabStrip(Browser* browser) {
    if (browser && !tab_observers_.contains(browser))
      tab_observers_.emplace(browser,
                             std::make_unique<TabActivationObserver>(browser));
  }

  void OnBrowserClosed(BrowserWindowInterface* closed) override {
    auto* browser = static_cast<Browser*>(closed);
    tab_observers_.erase(browser);
    auto& registry = shaar::windows_tabs::Registry();
    for (const auto& [window, handle] : Windows())
      shaar::extensions_host::ClosePopupsForBrowser(handle->engine, browser);
    std::vector<shaar_window*> finished;
    for (const auto& [window, handle] : Windows()) {
      registry.UnbindBrowser(handle->engine, window, browser);
      if (registry.WindowCloseReady(handle->engine, window))
        finished.push_back(window);
    }
    for (const auto& [tab, handle] : TabHandles())
      if (handle->browser == browser)
        handle->browser = nullptr;
    for (shaar_window* window : finished)
      FinalizeWindow(window);
  }

 private:
  std::unordered_map<Browser*, std::unique_ptr<TabActivationObserver>>
      tab_observers_;
  base::ScopedObservation<GlobalBrowserCollection, BrowserCollectionObserver>
      observation_{this};
};

LifecycleObserver& Observer() {
  static base::NoDestructor<LifecycleObserver> observer;
  return *observer;
}

shaar_error_code Result(shaar_error_code status, shaar_error* error) {
  if (error && error->size >= offsetof(shaar_error, code) + sizeof(error->code))
    error->code = status;
  return status;
}

void FinalizeWindow(shaar_window* window) {
  auto& windows = Windows();
  auto found = windows.find(window);
  if (found == windows.end())
    return;
  for (const auto& [tab, handle] : TabHandles())
    if (handle->window == window)
      return;
  shaar_engine* engine = window->engine;
  shaar::agent_bridge::RevokeForWindow(engine, window);
  shaar::extensions_host::ClosePopupsForWindow(engine, window);
  const std::string window_id = window->id;
  const std::string profile_id = window->profile_id;
  const std::string session_id = window->session_id;
  shaar_private_session *private_session = window->private_session;
  shaar::windows_tabs::Registry().UnbindWindow(engine, window);
  std::string().swap(found->second->id);
  std::string().swap(found->second->profile_id);
  std::string().swap(found->second->session_id);
  RetiredWindows().push_back(std::move(found->second));
  windows.erase(found);
  static constexpr char kClosed[] = R"({"kind":"closed","schemaVersion":1})";
  if (!profile_id.empty()) {
    shaar::EmitEvent(engine, SHAAR_EVENT_WINDOW,
                     {profile_id.data(), profile_id.size()},
                     {session_id.data(), session_id.size()},
                     {window_id.data(), window_id.size()}, {},
                     {kClosed, sizeof(kClosed) - 1});
  }
  if (private_session && shaar::EngineContext().private_sessions)
    shaar::EngineContext().private_sessions->ReleaseChild(engine,
                                                          private_session);
}

bool ValidID(shaar_bytes bytes) {
  return bytes.data && bytes.size &&
         std::string_view(bytes.data, bytes.size).find('\0') ==
             std::string_view::npos;
}

bool ValidURL(shaar_bytes bytes) {
  return bytes.size == 0 ||
         (bytes.data && std::string_view(bytes.data, bytes.size).find('\0') ==
                            std::string_view::npos);
}

void RegisterEngineRequestedWindowHandler();

Browser* CreateHiddenBrowser(Profile* profile) {
  if (!profile)
    return nullptr;
  RegisterEngineRequestedWindowHandler();
  Observer().EnsureObserving();
  BrowserWindowCreateParams params(profile, false);
  params.omit_from_session_restore = true;
  params.should_trigger_session_restore = false;
  BrowserWindowInterface* created = CreateBrowserWindow(std::move(params));
  Browser* browser = static_cast<Browser*>(created);
  if (browser && profile->IsOffTheRecord() &&
      !shaar::RestorePrivateProfileAutofillPreferences(profile)) {
    if (BrowserWindow* native_window = BrowserWindow::FromBrowser(browser))
      native_window->Close();
    return nullptr;
  }
  if (browser) {
    Observer().ObserveTabStrip(browser);
    if (BrowserWindow* native_window = BrowserWindow::FromBrowser(browser))
      native_window->Hide();
    shaar::windows_tabs::Registry().WatchBrowserClose(browser);
  }
  return browser;
}

Profile* ResolveScope(shaar_engine* engine,
                      shaar_window* window,
                      shaar_scope scope,
                      shaar_error_code* status) {
  auto& context = shaar::EngineContext();
  if (scope.size < sizeof(shaar_scope) ||
      static_cast<bool>(scope.profile) ==
          static_cast<bool>(scope.private_session)) {
    *status = SHAAR_INVALID_ARGUMENT;
    return nullptr;
  }
  if (window->kind == SHAAR_WINDOW_PRIVATE) {
    if (scope.private_session != window->private_session ||
        !context.private_sessions) {
      *status = SHAAR_WRONG_SESSION;
      return nullptr;
    }
    Profile* parent = nullptr;
    Profile* otr = nullptr;
    std::string_view profile_id;
    std::string_view session_id;
    if (!context.private_sessions->Resolve(engine, scope.private_session,
                                           &parent, &otr, &profile_id,
                                           &session_id)) {
      *status = SHAAR_NOT_FOUND;
      return nullptr;
    }
    *status = SHAAR_OK;
    return otr;
  }
  if (scope.private_session || !scope.profile || !context.profile_services) {
    *status = SHAAR_WRONG_PROFILE;
    return nullptr;
  }
  Profile* profile =
      context.profile_services->ResolveProfile(engine, scope.profile);
  *status = profile ? SHAAR_OK : SHAAR_NOT_FOUND;
  return profile;
}

Browser* BrowserForScope(shaar_engine* engine,
                         shaar_window* window,
                         shaar_scope scope,
                         Profile* profile) {
  auto& registry = shaar::windows_tabs::Registry();
  auto* state = registry.FindWindowState(engine, window);
  if (!state)
    return nullptr;
  if (window->kind == SHAAR_WINDOW_PRIVATE) {
    if (state->browser && !registry.ReleaseIfClosing(state->browser))
      return state->browser;
    Browser* browser = CreateHiddenBrowser(profile);
    if (!browser || !registry.BindWindow(engine, window, browser))
      return nullptr;
    return browser;
  }
  const std::string id(shaar::EngineContext().profile_services->ProfileID(
      engine, scope.profile));
  if (id.empty())
    return nullptr;
  auto found = state->browsers_by_profile.find(id);
  if (found != state->browsers_by_profile.end() && found->second &&
      !registry.ReleaseIfClosing(found->second)) {
    return found->second;
  }
  Browser* browser = CreateHiddenBrowser(profile);
  if (!browser || !registry.EnsureWindowState(engine, window, browser, id))
    return nullptr;
  return browser;
}

shaar_window* WindowForNativeID(shaar_engine* engine, std::string_view id) {
  for (const auto& [window, handle] : Windows()) {
    if (handle->engine == engine && handle->id == id && LiveWindow(window))
      return window;
  }
  return nullptr;
}

Browser* CreateEngineRequestedBrowser(Profile* profile,
                                      BrowserWindowInterface::Type type,
                                      bool user_gesture) {
  auto* services = shaar::EngineContext().profile_services;
  const bool is_popup = type == BrowserWindowInterface::TYPE_POPUP ||
                        type == BrowserWindowInterface::TYPE_APP_POPUP;
  // Extension MV3 service workers (for example Bitwarden's FIDO2 passkey
  // confirmation dialog) call chrome.windows.create({type: 'popup'}) without a
  // Blink user gesture; allow managed popup windows while keeping normal/app
  // window creation gesture-gated.
  if (!profile || !services || (!user_gesture && !is_popup))
    return nullptr;

  for (const auto& [source, handle] : TabHandles()) {
    if (!LiveTab(source) || !source->profile ||
        services->ResolveProfile(source->engine, source->profile) != profile)
      continue;
    std::string request_type = "normal";
    if (type == BrowserWindowInterface::TYPE_POPUP ||
        type == BrowserWindowInterface::TYPE_APP_POPUP)
      request_type = "popup";
    else if (type == BrowserWindowInterface::TYPE_APP)
      request_type = "app";
    const std::string_view profile_id =
        services->ProfileID(source->engine, source->profile);
    std::string native_id;
    if (!shaar::RequestAppWindow(source->engine, profile_id, request_type,
                                 user_gesture, std::nullopt, &native_id))
      return nullptr;
    shaar_window* window = WindowForNativeID(source->engine, native_id);
    if (!window)
      return nullptr;
    shaar_scope scope = {sizeof(shaar_scope), source->profile, nullptr};
    Profile* native_profile = services->ResolveProfile(source->engine,
                                                        source->profile);
    return native_profile
               ? BrowserForScope(source->engine, window, scope, native_profile)
               : nullptr;
  }
  return nullptr;
}

void AdoptEngineCreatedTab(Browser* browser, content::WebContents* contents) {
  if (!browser || !contents || !browser->GetTabStripModel())
    return;
  auto* services = shaar::EngineContext().profile_services;
  if (!services)
    return;
  auto& registry = shaar::windows_tabs::Registry();
  for (const auto& [window, handle] : Windows()) {
    if (window->kind != SHAAR_WINDOW_REGULAR || !LiveWindow(window))
      continue;
    auto* state = registry.FindWindowState(handle->engine, window);
    if (!state)
      continue;
    auto browser_profile = std::find_if(
        state->browsers_by_profile.begin(), state->browsers_by_profile.end(),
        [browser](const auto& entry) { return entry.second == browser; });
    if (browser_profile == state->browsers_by_profile.end())
      continue;
    auto matches_profile = [&](shaar_tab* candidate) {
      return candidate && candidate->engine == handle->engine &&
             candidate->profile_id == browser_profile->first &&
             candidate->profile && LiveTab(candidate) &&
             services->ResolveProfile(candidate->engine, candidate->profile) ==
                 browser->GetProfile();
    };
    content::WebContents* opener_contents =
        content::WebContents::FromRenderFrameHost(contents->GetOpener());
    content::WebContents* active_contents =
        browser->GetTabStripModel()->GetActiveWebContents();
    shaar_tab* opener = nullptr;
    shaar_tab* active_opener = nullptr;
    shaar_tab* same_window_opener = nullptr;
    shaar_tab* profile_fallback = nullptr;
    for (const auto& [candidate, candidate_handle] : TabHandles()) {
      if (!matches_profile(candidate))
        continue;
      if (opener_contents && opener_contents != contents &&
          candidate->web_contents() == opener_contents) {
        opener = candidate;
        break;
      }
      if (!active_opener && active_contents && active_contents != contents &&
          candidate->web_contents() == active_contents) {
        active_opener = candidate;
      }
      if (!same_window_opener && candidate->window == window)
        same_window_opener = candidate;
      if (!profile_fallback)
        profile_fallback = candidate;
    }
    if (!opener)
      opener = active_opener ? active_opener
                             : (same_window_opener ? same_window_opener
                                                   : profile_fallback);
    if (!opener)
      continue;
    const std::string tab_id = base::ToUpperASCII(
        base::Uuid::GenerateRandomV4().AsLowercaseString());
    auto adopted = std::make_unique<shaar_tab>(contents, ++next_tab_serial);
    adopted->engine = handle->engine;
    adopted->window = window;
    adopted->browser = browser;
    adopted->profile = opener->profile;
    adopted->private_session = nullptr;
    adopted->profile_id = opener->profile_id;
    adopted->window_id = window->id;
    adopted->tab_id = tab_id;
    adopted->navigation = std::make_unique<shaar::navigation::NavigationObserver>(
        adopted->engine, contents, adopted->profile_id, "", adopted->window_id,
        adopted->tab_id);
    adopted->media = shaar::media::CreateMediaTracker(
        adopted->engine, contents, adopted->profile_id, "", adopted->window_id,
        adopted->tab_id);
    if (auto* driver = favicon::ContentFaviconDriver::FromWebContents(contents))
      adopted->favicon_observation.Observe(driver);
    shaar_tab* raw = adopted.get();
    if (!registry.ReserveTab(raw->engine, window, raw, tab_id))
      return;
    registry.BindTab(raw->engine, window, raw, tab_id, browser, contents);
    TabHandles().emplace(raw, std::move(adopted));
    if (window->profile_id.empty())
      window->profile_id = opener->profile_id;

    base::DictValue payload;
    payload.Set("kind", "opened");
    payload.Set("schemaVersion", 1);
    payload.Set("openerTabID", opener->tab_id);
    payload.Set("url", contents->GetVisibleURL().spec());
    payload.Set("foreground",
                browser->GetTabStripModel()->GetActiveWebContents() == contents);
    std::string json;
    if (!base::JSONWriter::Write(base::Value(std::move(payload)), &json))
      return;
    shaar::EmitEvent(raw->engine, SHAAR_EVENT_TAB,
                     {raw->profile_id.data(), raw->profile_id.size()}, {},
                     {raw->window_id.data(), raw->window_id.size()},
                     {raw->tab_id.data(), raw->tab_id.size()},
                     {json.data(), json.size()});
    return;
  }
}

// The live tab, regular or private, that shows `contents`.
shaar_tab* FindPageTab(content::WebContents* contents) {
  for (const auto& [candidate, handle] : TabHandles()) {
    if (LiveTab(candidate) && candidate->web_contents() == contents &&
        candidate->window &&
        (candidate->window->kind == SHAAR_WINDOW_REGULAR ||
         candidate->window->kind == SHAAR_WINDOW_PRIVATE)) {
      return candidate;
    }
  }
  return nullptr;
}

void RegisterEngineRequestedWindowHandler() {
  SetEngineRequestedWindowHandler(base::BindRepeating(
      [](Profile* profile, BrowserWindowInterface::Type type,
         bool user_gesture) -> BrowserWindowInterface* {
        return CreateEngineRequestedBrowser(profile, type, user_gesture);
      }));
}

}  // namespace

namespace shaar::windows_tabs {

shaar_error_code ValidateSelectedTabScope(shaar_engine* engine,
                                         shaar_scope scope,
                                         shaar_window* window,
                                         shaar_tab* tab,
                                         content::WebContents* contents) {
  if (!LiveWindow(window) || !LiveTab(tab) || window->engine != engine ||
      tab->engine != engine || tab->window != window ||
      tab->web_contents() != contents) {
    return SHAAR_NOT_FOUND;
  }
  // Two private sessions can share the same off-the-record Profile.
  if (tab->profile != scope.profile ||
      tab->private_session != scope.private_session) {
    return scope.private_session ? SHAAR_WRONG_SESSION : SHAAR_WRONG_PROFILE;
  }
  shaar_error_code status = SHAAR_NOT_FOUND;
  Profile* profile = ResolveScope(engine, window, scope, &status);
  if (!profile)
    return status == SHAAR_OK ? SHAAR_NOT_FOUND : status;
  auto& registry = Registry();
  auto* state = registry.FindWindowState(engine, window);
  if (!state || state->closing || !contents ||
      !registry.IsSelectedWebContents(engine, window, tab, contents)) {
    return SHAAR_CONFLICT;
  }
  if (contents->GetBrowserContext() != profile)
    return scope.private_session ? SHAAR_WRONG_SESSION : SHAAR_WRONG_PROFILE;
  return SHAAR_OK;
}

void RequestPictureInPictureOpener(content::WebContents* contents) {
  if (!contents || !contents->HasPictureInPictureDocument())
    return;
  shaar_tab* opener = FindPageTab(contents);
  if (!opener)
    return;
  base::DictValue payload;
  payload.Set("kind", "activationRequested");
  payload.Set("schemaVersion", 1);
  payload.Set("reason", "pictureInPicture");
  std::string json;
  base::JSONWriter::Write(base::Value(std::move(payload)), &json);
  shaar::EmitEvent(opener->engine, SHAAR_EVENT_TAB,
                   {opener->profile_id.data(), opener->profile_id.size()},
                   {opener->session_id.data(), opener->session_id.size()},
                   {opener->window_id.data(), opener->window_id.size()},
                   {opener->tab_id.data(), opener->tab_id.size()},
                   {json.data(), json.size()});
}

bool AdoptPageWebContents(content::WebContents* source,
                          std::unique_ptr<content::WebContents>* contents,
                          const GURL& target_url,
                          WindowOpenDisposition disposition,
                          const blink::mojom::WindowFeatures& window_features,
                          bool user_gesture) {
  if (!source || !contents || !*contents || !IsTabDisposition(disposition))
    return false;
  shaar_tab* opener = FindPageTab(source);
  if (!opener)
    return false;

  const bool is_private = opener->window->kind == SHAAR_WINDOW_PRIVATE;
  shaar_window* destination = opener->window;
  Browser* browser = opener->browser;
  if (is_private) {
    if (!opener->private_session ||
        !shaar::EngineContext().private_sessions) {
      contents->reset();
      return true;
    }
    Profile* parent = nullptr;
    Profile* otr = nullptr;
    std::string_view profile_id;
    std::string_view session_id;
    if (!shaar::EngineContext().private_sessions->Resolve(
            opener->engine, opener->private_session, &parent, &otr,
            &profile_id, &session_id) ||
        !otr || (*contents)->GetBrowserContext() != otr) {
      contents->reset();
      return true;
    }
    shaar_scope scope = {sizeof(shaar_scope), nullptr, opener->private_session};
    browser = BrowserForScope(opener->engine, destination, scope, otr);
  } else if (disposition == WindowOpenDisposition::NEW_WINDOW ||
             disposition == WindowOpenDisposition::NEW_POPUP ||
             disposition == WindowOpenDisposition::SINGLETON_TAB) {
    std::string request_type =
        disposition == WindowOpenDisposition::NEW_WINDOW ? "normal" : "popup";
    std::string native_id;
    if (!shaar::RequestAppWindow(opener->engine, opener->profile_id,
                                 request_type, user_gesture,
                                 PopupBounds(disposition, window_features),
                                 &native_id)) {
      contents->reset();
      return true;
    }
    destination = WindowForNativeID(opener->engine, native_id);
    if (!destination) {
      contents->reset();
      return true;
    }
    shaar_scope scope = {sizeof(shaar_scope), opener->profile, nullptr};
    Profile* profile = shaar::EngineContext().profile_services->ResolveProfile(
        opener->engine, opener->profile);
    browser = profile
                  ? BrowserForScope(opener->engine, destination, scope, profile)
                  : nullptr;
  }
  if (!destination || !browser || !browser->GetTabStripModel()) {
    contents->reset();
    return true;
  }

  // Swift UUID.uuidString is uppercased before calling runtime methods. Keep
  // generated identities in that same canonical form so subsequent native
  // lookups find the tab adopted from AddNewContents.
  const std::string tab_id = base::ToUpperASCII(
      base::Uuid::GenerateRandomV4().AsLowercaseString());
  content::WebContents* raw_contents = contents->get();
  const bool foreground =
      disposition != WindowOpenDisposition::NEW_BACKGROUND_TAB;
  PendingNativeTabInsertions().insert(raw_contents);
  browser->GetTabStripModel()->AppendWebContents(std::move(*contents),
                                                 foreground);
  PendingNativeTabInsertions().erase(raw_contents);
  auto handle = std::make_unique<shaar_tab>(raw_contents, ++next_tab_serial);
  handle->engine = opener->engine;
  handle->window = destination;
  handle->browser = browser;
  handle->profile = opener->profile;
  handle->private_session = opener->private_session;
  handle->profile_id = opener->profile_id;
  handle->session_id = opener->session_id;
  handle->window_id = destination->id;
  handle->tab_id = tab_id;
  handle->navigation = std::make_unique<shaar::navigation::NavigationObserver>(
      handle->engine, raw_contents, handle->profile_id, handle->session_id,
      handle->window_id, handle->tab_id);
  handle->media = shaar::media::CreateMediaTracker(
      handle->engine, raw_contents, handle->profile_id, handle->session_id,
      handle->window_id, handle->tab_id);
  if (auto* driver = favicon::ContentFaviconDriver::FromWebContents(raw_contents))
    handle->favicon_observation.Observe(driver);
  shaar_tab* adopted = handle.get();
  if (!Registry().ReserveTab(adopted->engine, destination, adopted, tab_id)) {
    handle->favicon_observation.Reset();
    handle->navigation.reset();
    handle->media.reset();
    handle->RetargetWebContents(nullptr);
    const int index = browser->GetTabStripModel()->GetIndexOfWebContents(raw_contents);
    if (index >= 0)
      browser->GetTabStripModel()->CloseWebContentsAt(index, 0);
    return true;
  }
  Registry().BindTab(adopted->engine, destination, adopted, tab_id, browser,
                     raw_contents);
  TabHandles().emplace(adopted, std::move(handle));
  if (destination->profile_id.empty())
    destination->profile_id = opener->profile_id;

  base::DictValue payload;
  payload.Set("kind", "opened");
  payload.Set("schemaVersion", 1);
  payload.Set("openerTabID", opener->tab_id);
  payload.Set("url", target_url.spec());
  payload.Set("foreground", foreground);
  std::string json;
  base::JSONWriter::Write(base::Value(std::move(payload)), &json);
  shaar::EmitEvent(adopted->engine, SHAAR_EVENT_TAB,
                   {adopted->profile_id.data(), adopted->profile_id.size()},
                   {adopted->session_id.data(), adopted->session_id.size()},
                   {adopted->window_id.data(), adopted->window_id.size()},
                   {adopted->tab_id.data(), adopted->tab_id.size()},
                   {json.data(), json.size()});
  return true;
}

}  // namespace shaar::windows_tabs

namespace shaar::lifecycle {
void DrainPendingRequests(shaar_engine* engine) __attribute__((weak_import));
}  // namespace shaar::lifecycle

namespace shaar::windows_tabs {
void StopObservingLifecycle() {
  if (shaar::lifecycle::DrainPendingRequests)
    shaar::lifecycle::DrainPendingRequests(nullptr);
  Observer().StopObserving();
  for (const auto& [tab, handle] : TabHandles()) {
    handle->favicon_observation.Reset();
    handle->navigation.reset();
    handle->media.reset();
    handle->RetargetWebContents(nullptr);
    handle->browser = nullptr;
  }
}

bool RouteDevToolsOpenURL(content::WebContents* source,
                          Profile* profile,
                          const GURL& url) {
  if (!pthread_main_np() || !profile || !url.is_valid() ||
      url.spec().size() > 8192 ||
      !(url.SchemeIsHTTPOrHTTPS() ||
        (url.SchemeIs("devtools") && url.host() == "devtools" &&
         (url.path() == "/bundled/js_app.html" ||
          url.path() == "/bundled/inspector.html" ||
          url.path() == "/bundled/node_app.html"))))
    return false;
  shaar_tab* selected = nullptr;
  for (const auto& [tab, handle] : TabHandles()) {
    if (!LiveTab(tab) || !LiveWindow(handle->window))
      continue;
    content::WebContents* contents = Registry().FindWebContents(
        handle->engine, handle->window, tab);
    if (!contents || (profile && contents->GetBrowserContext() != profile))
      continue;
    if (source) {
      if (contents != source)
        continue;
    } else if (!Registry().IsSelectedWebContents(handle->engine,
                                                handle->window, tab, contents)) {
      continue;
    }
    if (selected)
      return false;
    selected = tab;
  }
  if (!selected)
    return false;
  base::DictValue payload;
  payload.Set("schemaVersion", 1);
  payload.Set("kind", "openURLRequested");
  payload.Set("sourceWindowID", selected->window_id);
  payload.Set("sourceTabID", selected->tab_id);
  payload.Set("profileID", selected->profile_id);
  payload.Set("url", url.spec());
  payload.Set("disposition", "newForegroundTab");
  std::string body;
  if (!base::JSONWriter::Write(base::Value(std::move(payload)), &body))
    return false;
  shaar::EmitEvent(selected->engine, SHAAR_EVENT_DEVTOOLS,
                   {selected->profile_id.data(), selected->profile_id.size()},
                   {selected->session_id.data(), selected->session_id.size()},
                   {selected->window_id.data(), selected->window_id.size()},
                   {selected->tab_id.data(), selected->tab_id.size()},
                   {body.data(), body.size()});
  return true;
}
}  // namespace shaar::windows_tabs

extern "C" SHAAR_EXPORT shaar_error_code shaar_window_open(
    shaar_engine* engine,
    shaar_window_kind kind,
    shaar_private_session* private_session,
    shaar_bytes window_id,
    shaar_window** out,
    shaar_error* error) {
  if (out)
    *out = nullptr;
  if (!pthread_main_np() || !engine || !out)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  if (!shaar::EngineIsLive(engine))
    return Result(SHAAR_NOT_FOUND, error);
  if (!ValidID(window_id) ||
      (kind != SHAAR_WINDOW_REGULAR && kind != SHAAR_WINDOW_PRIVATE) ||
      (kind == SHAAR_WINDOW_REGULAR && private_session) ||
      (kind == SHAAR_WINDOW_PRIVATE && !private_session))
    return Result(SHAAR_INVALID_ARGUMENT, error);
  if (shaar::windows_tabs::Registry().EngineQuitRequested(engine))
    return Result(SHAAR_SHUTTING_DOWN, error);

  Profile* private_profile = nullptr;
  std::string private_profile_id;
  std::string private_session_id;
  if (kind == SHAAR_WINDOW_PRIVATE) {
    auto* services = shaar::EngineContext().private_sessions;
    Profile* parent = nullptr;
    std::string_view profile_id;
    std::string_view session_id;
    if (!services || !services->Resolve(engine, private_session, &parent,
                                        &private_profile, &profile_id,
                                        &session_id))
      return Result(SHAAR_NOT_FOUND, error);
    private_profile_id = profile_id;
    private_session_id = session_id;
  }

  auto handle = std::make_unique<shaar_window>();
  handle->generation = ++next_window_generation;
  handle->engine = engine;
  handle->kind = kind;
  handle->private_session = private_session;
  handle->id.assign(window_id.data, window_id.size);
  handle->profile_id = std::move(private_profile_id);
  handle->session_id = std::move(private_session_id);
  auto* raw = handle.get();
  auto& registry = shaar::windows_tabs::Registry();
  if (!registry.ReserveWindow(engine, raw,
                              std::string(window_id.data, window_id.size)))
    return Result(SHAAR_CONFLICT, error);
  if (private_profile) {
    auto *services = shaar::EngineContext().private_sessions;
    if (!services->RetainChild(engine, private_session)) {
      registry.UnbindWindow(engine, raw);
      return Result(SHAAR_NOT_FOUND, error);
    }
    Browser* browser = CreateHiddenBrowser(private_profile);
    if (!browser) {
      services->ReleaseChild(engine, private_session);
      registry.UnbindWindow(engine, raw);
      return Result(SHAAR_CHROMIUM_ERROR, error);
    }
    registry.BindWindow(engine, raw, browser);
  }
  Windows().emplace(raw, std::move(handle));
  *out = raw;
  return Result(SHAAR_OK, error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_window_close(
    shaar_window* window, shaar_error* error) {
  if (!pthread_main_np() || !window)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  window = LiveWindow(window);
  if (!window)
    return Result(SHAAR_NOT_FOUND, error);
  shaar_engine* engine = window->engine;
  auto& registry = shaar::windows_tabs::Registry();
  auto* state = registry.FindWindowState(engine, window);
  if (!state)
    return Result(SHAAR_NOT_FOUND, error);
  if (!registry.BeginWindowClose(engine, window))
    return Result(SHAAR_CONFLICT, error);
  shaar::extensions_host::ClosePopupsForWindow(engine, window);
  const std::vector<Browser*> pending(state->pending_closes.begin(),
                                      state->pending_closes.end());
  if (pending.empty()) {
    FinalizeWindow(window);
    return Result(SHAAR_OK, error);
  }
  for (Browser* browser : pending)
    if (browser && browser->GetWindow())
      browser->GetWindow()->Close();
  return Result(SHAAR_OK, error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_window_chrome_id(
    shaar_engine* engine,
    shaar_profile* profile_handle,
    shaar_window* window,
    int32_t* out,
    shaar_error* error) {
  if (out)
    *out = -1;
  if (!pthread_main_np() || !engine || !profile_handle || !window || !out)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  if (!shaar::EngineIsLive(engine))
    return Result(SHAAR_NOT_FOUND, error);
  window = LiveWindow(window);
  if (!window || window->engine != engine)
    return Result(SHAAR_NOT_FOUND, error);
  if (window->kind != SHAAR_WINDOW_REGULAR)
    return Result(SHAAR_WRONG_SESSION, error);

  auto* services = shaar::EngineContext().profile_services;
  Profile* profile = services ? services->ResolveProfile(engine, profile_handle)
                              : nullptr;
  const std::string_view profile_id =
      profile ? services->ProfileID(engine, profile_handle) : std::string_view();
  if (!profile || profile_id.empty())
    return Result(SHAAR_NOT_FOUND, error);

  Browser* browser = shaar::windows_tabs::Registry().FindBrowserForProfile(
      engine, window, profile_id);
  if (!browser || browser->GetProfile() != profile)
    return Result(SHAAR_NOT_FOUND, error);
  const SessionID& session_id = browser->GetSessionID();
  if (!session_id.is_valid())
    return Result(SHAAR_NOT_FOUND, error);
  *out = session_id.id();
  return Result(SHAAR_OK, error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_tab_find(
    shaar_engine* engine,
    shaar_bytes window_id,
    shaar_bytes tab_id,
    shaar_tab** out,
    shaar_error* error) {
  if (out)
    *out = nullptr;
  if (!pthread_main_np() || !engine || !out || !ValidID(window_id) ||
      !ValidID(tab_id))
    return Result(SHAAR_INVALID_ARGUMENT, error);
  for (const auto& [tab, handle] : TabHandles()) {
    if (!LiveTab(tab) || tab->engine != engine ||
        tab->window_id != std::string_view(window_id.data, window_id.size) ||
        tab->tab_id != std::string_view(tab_id.data, tab_id.size))
      continue;
    *out = tab;
    return Result(SHAAR_OK, error);
  }
  return Result(SHAAR_NOT_FOUND, error);
}

static void CleanupFailedOpenTab(shaar_tab* raw,
                                 Browser* browser,
                                 content::WebContents* raw_contents) {
  auto found = TabHandles().find(raw);
  if (found != TabHandles().end()) {
    found->second->favicon_observation.Reset();
    found->second->navigation.reset();
    found->second->media.reset();
    found->second->RetargetWebContents(nullptr);
  }
  const int index =
      browser->GetTabStripModel()->GetIndexOfWebContents(raw_contents);
  if (index >= 0)
    browser->GetTabStripModel()->CloseWebContentsAt(index, 0);
  TabHandles().erase(raw);
}

static shaar_error_code OpenTabInternal(shaar_scope scope,
                                        shaar_window* window,
                                        shaar_bytes tab_id,
                                        shaar_bytes url,
                                        int foreground,
                                        bool allow_local_file,
                                        shaar_tab** out,
                                        shaar_error* error) {
  if (out)
    *out = nullptr;
  if (!pthread_main_np() || !window || !out)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  window = LiveWindow(window);
  if (!window)
    return Result(SHAAR_NOT_FOUND, error);
  if (!ValidID(tab_id) || !ValidURL(url) ||
      (foreground != 0 && foreground != 1))
    return Result(SHAAR_INVALID_ARGUMENT, error);
  std::string target;
  shaar_engine* engine = window->engine;
  if (shaar::windows_tabs::Registry().EngineQuitRequested(engine))
    return Result(SHAAR_SHUTTING_DOWN, error);
  shaar_error_code status = SHAAR_OK;
  Profile* profile = ResolveScope(engine, window, scope, &status);
  if (!profile)
    return Result(status, error);
  bool pending_node_frontend = false;
  if (url.size) {
    const GURL requested(std::string(url.data, url.size));
    pending_node_frontend = requested.SchemeIs("devtools") &&
        shaar::devtools::HasPendingNodeFrontend(profile, requested);
    if (pending_node_frontend) {
      target = requested.spec();
    } else {
      const std::string requested_url(url.data, url.size);
      const shaar_error_code validation =
          allow_local_file
              ? shaar::navigation::ValidateOpenTabURL(requested_url, &target)
              : shaar::navigation::ValidateURL(requested_url, &target);
      if (validation != SHAAR_OK)
        return Result(validation, error);
    }
  }
  auto& registry = shaar::windows_tabs::Registry();
  auto* state = registry.FindWindowState(engine, window);
  if (!state || state->closing)
    return Result(SHAAR_NOT_FOUND, error);
  if (registry.HasTabID(engine, window,
                        std::string_view(tab_id.data, tab_id.size)))
    return Result(SHAAR_CONFLICT, error);
  Browser* browser = BrowserForScope(engine, window, scope, profile);
  if (!browser)
    return Result(SHAAR_CHROMIUM_ERROR, error);
  auto contents = content::WebContents::Create(
      content::WebContents::CreateParams(profile));
  if (!contents)
    return Result(SHAAR_CHROMIUM_ERROR, error);
  content::WebContents* raw_contents = contents.get();
  PendingNativeTabInsertions().insert(raw_contents);
  browser->GetTabStripModel()->AppendWebContents(std::move(contents),
                                                 foreground != 0);
  PendingNativeTabInsertions().erase(raw_contents);
  auto handle = std::make_unique<shaar_tab>(raw_contents, ++next_tab_serial);
  handle->engine = engine;
  handle->window = window;
  handle->browser = browser;
  handle->profile = scope.profile;
  handle->private_session = scope.private_session;
  handle->window_id = std::string(registry.WindowID(engine, window));
  handle->tab_id = std::string(tab_id.data, tab_id.size);
  if (scope.profile) {
    handle->profile_id = std::string(
        shaar::EngineContext().profile_services->ProfileID(engine, scope.profile));
  } else {
    Profile* parent = nullptr;
    Profile* otr = nullptr;
    std::string_view profile_id;
    std::string_view session_id;
    shaar::EngineContext().private_sessions->Resolve(
        engine, scope.private_session, &parent, &otr, &profile_id, &session_id);
    handle->profile_id = profile_id;
    handle->session_id = session_id;
  }
  handle->navigation = std::make_unique<shaar::navigation::NavigationObserver>(
      engine, raw_contents, handle->profile_id, handle->session_id,
      handle->window_id, handle->tab_id);
  handle->media = shaar::media::CreateMediaTracker(
      engine, raw_contents, handle->profile_id, handle->session_id,
      handle->window_id, handle->tab_id);
  if (auto* driver = favicon::ContentFaviconDriver::FromWebContents(
          raw_contents)) {
    handle->favicon_observation.Observe(driver);
  }
  auto* raw = handle.get();
  if (!registry.ReserveTab(engine, window, raw,
                           std::string(tab_id.data, tab_id.size))) {
    handle->favicon_observation.Reset();
    handle->navigation.reset();
    handle->media.reset();
    handle->RetargetWebContents(nullptr);
    const int index =
        browser->GetTabStripModel()->GetIndexOfWebContents(raw_contents);
    if (index >= 0)
      browser->GetTabStripModel()->CloseWebContentsAt(index, 0);
    return Result(SHAAR_CONFLICT, error);
  }
  registry.BindTab(engine, window, raw,
                   std::string(tab_id.data, tab_id.size), browser,
                   raw_contents);
  TabHandles().emplace(raw, std::move(handle));
  if (window->profile_id.empty())
    window->profile_id = TabHandles().at(raw)->profile_id;
  *out = raw;
  if (url.size) {
    if (pending_node_frontend) {
      if (!shaar::devtools::OpenPendingNodeFrontend(raw_contents, profile,
                                                    GURL(target))) {
        CleanupFailedOpenTab(raw, browser, raw_contents);
        *out = nullptr;
        return Result(SHAAR_CHROMIUM_ERROR, error);
      }
    } else {
      const shaar_error_code nav_status =
          allow_local_file ? shaar::navigation::OpenTabURL(raw_contents, target)
                           : shaar::navigation::Navigate(raw_contents, target, false);
      if (nav_status != SHAAR_OK) {
        CleanupFailedOpenTab(raw, browser, raw_contents);
        *out = nullptr;
        return Result(nav_status, error);
      }
    }
  }
  return Result(SHAAR_OK, error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_tab_open(
    shaar_scope scope,
    shaar_window* window,
    shaar_bytes tab_id,
    shaar_bytes url,
    int foreground,
    shaar_tab** out,
    shaar_error* error) {
  return OpenTabInternal(scope, window, tab_id, url, foreground,
                         /*allow_local_file=*/false, out, error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_tab_open_file(
    shaar_scope scope,
    shaar_window* window,
    shaar_bytes tab_id,
    shaar_bytes url,
    int foreground,
    shaar_tab** out,
    shaar_error* error) {
  return OpenTabInternal(scope, window, tab_id, url, foreground,
                         /*allow_local_file=*/true, out, error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_tab_close(
    shaar_tab* tab, shaar_error* error) {
  if (!pthread_main_np() || !tab)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  auto& tab_handles = TabHandles();
  auto found = tab_handles.find(tab);
  if (found == tab_handles.end() || !LiveTab(tab))
    return Result(SHAAR_NOT_FOUND, error);
  auto& registry = shaar::windows_tabs::Registry();
  content::WebContents* contents =
      registry.FindWebContents(tab->engine, tab->window, tab);
  Browser* browser = tab->browser;
  if (!contents || !browser)
    return Result(SHAAR_NOT_FOUND, error);
  TabStripModel* model = browser->GetTabStripModel();
  const int index = model->GetIndexOfWebContents(contents);
  if (index < 0)
    return Result(SHAAR_NOT_FOUND, error);
  model->CloseWebContentsAt(index, 0);
  return Result(SHAAR_OK, error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_tab_print(
    shaar_tab* tab, shaar_error* error) {
  if (!pthread_main_np() || !tab)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  auto& tab_handles = TabHandles();
  auto found = tab_handles.find(tab);
  if (found == tab_handles.end() || !LiveTab(tab))
    return Result(SHAAR_NOT_FOUND, error);
  content::WebContents* contents =
      shaar::windows_tabs::Registry().FindWebContents(tab->engine, tab->window, tab);
  Browser* browser = tab->browser;
  if (!contents || !browser ||
      browser->GetTabStripModel()->GetActiveWebContents() != contents) {
    return Result(SHAAR_NOT_READY, error);
  }
  auto* manager = printing::PrintViewManager::FromWebContents(contents);
  if (!manager) {
    printing::PrintViewManager::CreateForWebContents(contents);
    manager = printing::PrintViewManager::FromWebContents(contents);
  }
  content::RenderFrameHost* main_frame = contents->GetPrimaryMainFrame();
  if (!manager || !main_frame ||
      !printing::StartPrint(contents,
                            /*print_preview_disabled=*/true,
                            /*has_selection=*/false))
    return Result(SHAAR_NOT_READY, error);
  return Result(SHAAR_OK, error);
}

namespace shaar::windows_tabs {

std::optional<content::SavePageType> ToSavePageType(
    shaar_save_page_format format) {
  switch (format) {
    case SHAAR_SAVE_PAGE_HTML_ONLY:
      return content::SAVE_PAGE_TYPE_AS_ONLY_HTML;
    case SHAAR_SAVE_PAGE_SINGLE_FILE:
      return content::SAVE_PAGE_TYPE_AS_MHTML;
  }
  return std::nullopt;
}

std::optional<base::FilePath> ValidSavePagePath(shaar_bytes path) {
  if (!path.data || path.size == 0 || path.size > kMaxSavePagePathBytes)
    return std::nullopt;
  const std::string value(path.data, path.size);
  if (value.find('\0') != std::string::npos || !base::IsStringUTF8(value))
    return std::nullopt;
  const base::FilePath file(value);
  if (!file.IsAbsolute() || file.ReferencesParent() || file.EndsWithSeparator())
    return std::nullopt;
  return file;
}

}  // namespace shaar::windows_tabs

extern "C" SHAAR_EXPORT shaar_error_code shaar_tab_save_page(
    shaar_tab* tab, shaar_bytes path, shaar_save_page_format format,
    shaar_error* error) {
  if (!pthread_main_np() || !tab)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  const std::optional<content::SavePageType> type =
      shaar::windows_tabs::ToSavePageType(format);
  const std::optional<base::FilePath> file =
      shaar::windows_tabs::ValidSavePagePath(path);
  if (!type || !file)
    return Result(SHAAR_INVALID_ARGUMENT, error);
  auto& tab_handles = TabHandles();
  auto found = tab_handles.find(tab);
  if (found == tab_handles.end() || !LiveTab(tab))
    return Result(SHAAR_NOT_FOUND, error);
  content::WebContents* contents =
      shaar::windows_tabs::Registry().FindWebContents(tab->engine, tab->window, tab);
  Browser* browser = tab->browser;
  if (!contents || !browser ||
      browser->GetTabStripModel()->GetActiveWebContents() != contents) {
    return Result(SHAAR_NOT_READY, error);
  }
  if (!contents->IsSavable())
    return Result(SHAAR_UNSUPPORTED_CAPABILITY, error);
  // Chromium requires a resource directory even for single-file formats; it
  // is only created for complete pages, which this ABI does not offer.
  const base::FilePath resources =
      file->RemoveExtension().InsertBeforeExtensionASCII("_files");
  if (!contents->SavePage(*file, resources, *type))
    return Result(SHAAR_CHROMIUM_ERROR, error);
  return Result(SHAAR_OK, error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_tab_favicon_png(
    shaar_engine* engine, shaar_scope scope, shaar_window* window,
    shaar_tab* tab, shaar_bytes* out_png, shaar_error* error) {
  if (out_png)
    *out_png = {};
  if (!pthread_main_np() || !engine || !window || !tab || !out_png ||
      scope.size < sizeof(scope) ||
      static_cast<bool>(scope.profile) ==
          static_cast<bool>(scope.private_session)) {
    return Result(SHAAR_INVALID_ARGUMENT, error);
  }
  auto& tab_handles = TabHandles();
  auto found = tab_handles.find(tab);
  if (found == tab_handles.end() || !LiveTab(tab) || !LiveWindow(window) ||
      tab->engine != engine || tab->window != window) {
    return Result(SHAAR_NOT_FOUND, error);
  }
  if (tab->profile != scope.profile ||
      tab->private_session != scope.private_session) {
    return Result(scope.private_session ? SHAAR_WRONG_SESSION
                                        : SHAAR_WRONG_PROFILE, error);
  }
  content::WebContents* contents =
      shaar::windows_tabs::Registry().FindWebContents(engine, window, tab);
  if (!contents)
    return Result(SHAAR_NOT_FOUND, error);
  auto* driver = favicon::ContentFaviconDriver::FromWebContents(contents);
  if (!driver || !driver->FaviconIsValid())
    return Result(SHAAR_NOT_FOUND, error);
  scoped_refptr<base::RefCountedMemory> png =
      driver->GetFavicon().As1xPNGBytes();
  if (!png || png->size() == 0 || png->size() > 256 * 1024)
    return Result(SHAAR_NOT_FOUND, error);
  tab->favicon_png.assign(reinterpret_cast<const char*>(png->data()),
                          png->size());
  *out_png = {tab->favicon_png.data(), tab->favicon_png.size()};
  return Result(SHAAR_OK, error);
}

void CleanupTab(uint64_t serial) {
  auto& tab_handles = TabHandles();
  auto found = std::find_if(tab_handles.begin(), tab_handles.end(),
                            [serial](const auto& item) {
                              return item.second->serial == serial;
                            });
  if (found == tab_handles.end())
    return;
  shaar_tab* tab = found->first;
  shaar::extensions_host::ClosePopupsForTab(tab->engine, tab);
  const std::string profile_id = tab->profile_id;
  const std::string session_id = tab->session_id;
  const std::string window_id = tab->window_id;
  const std::string tab_id = tab->tab_id;
  shaar_engine* engine = tab->engine;
  shaar_window* window = tab->window;
  tab->favicon_observation.Reset();
  tab->navigation.reset();
  tab->media.reset();
  tab->RetargetWebContents(nullptr);
  std::string().swap(tab->favicon_png);
  std::string().swap(tab->profile_id);
  std::string().swap(tab->session_id);
  std::string().swap(tab->window_id);
  std::string().swap(tab->tab_id);
  RetiredTabs().push_back(std::move(found->second));
  tab_handles.erase(found);
  static constexpr char kClosed[] = R"({"kind":"closed","schemaVersion":1})";
  shaar::EmitEvent(engine, SHAAR_EVENT_TAB,
                   {profile_id.data(), profile_id.size()},
                   {session_id.data(), session_id.size()},
                   {window_id.data(), window_id.size()},
                   {tab_id.data(), tab_id.size()},
                   {kClosed, sizeof(kClosed) - 1});
  if (shaar::windows_tabs::Registry().WindowCloseReady(engine, window))
    FinalizeWindow(window);
}
