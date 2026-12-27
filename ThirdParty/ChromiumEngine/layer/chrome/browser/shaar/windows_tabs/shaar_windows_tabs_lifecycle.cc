// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/public/shaar_engine.h"

#include <pthread.h>

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/uuid.h"
#include "base/json/json_writer.h"
#include "base/location.h"
#include "base/logging.h"
#include "base/memory/raw_ptr.h"
#include "base/memory/ref_counted_memory.h"
#include "base/memory/weak_ptr.h"
#include "base/no_destructor.h"
#include "base/process/process.h"
#include "base/scoped_observation.h"
#include "base/strings/string_util.h"
#include "base/task/sequenced_task_runner.h"
#include "base/time/time.h"
#include "base/timer/timer.h"
#include "base/values.h"
#include "components/favicon/content/content_favicon_driver.h"
#include "components/favicon/core/favicon_driver_observer.h"
#include "chrome/browser/browser_process.h"
#include "chrome/browser/printing/print_view_manager.h"
#include "chrome/browser/printing/print_view_manager_common.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/shaar/devtools/shaar_devtools.h"
#include "chrome/browser/shaar/extensions/shaar_extensions.h"
#include "chrome/browser/shaar/javascript_dialogs/shaar_javascript_dialogs.h"
#include "chrome/browser/shaar/lifecycle/shaar_lifecycle.h"
#include "chrome/browser/shaar/media/shaar_media.h"
#include "chrome/browser/shaar/devtools/shaar_agent_bridge.h"
#include "chrome/browser/shaar/private_sessions/shaar_private_sessions.h"
#include "chrome/browser/shaar/profiles/shaar_profiles.h"
#include "chrome/browser/shaar/navigation/shaar_local_file_url.h"
#include "chrome/browser/shaar/navigation/shaar_navigation.h"
#include "chrome/browser/shaar/tab_lifecycle/shaar_tab_lifecycle.h"
#include "chrome/browser/shaar/windows_tabs/shaar_page_view_binding.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "chrome/browser/shaar/local_network/shaar_local_network_rule.h"
#include "chrome/browser/shaar/save_prompts/shaar_save_prompts.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/browser_window.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/browser_window/public/create_browser_window.h"
#include "chrome/browser/ui/browser_window/public/browser_collection_observer.h"
#include "chrome/browser/ui/browser_window/public/global_browser_collection.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/browser/ui/tabs/tab_strip_model_observer.h"
#include "components/sessions/core/session_id.h"
#include "components/tabs/public/tab_interface.h"
#include "content/browser/web_contents/web_contents_impl.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/navigation_handle.h"
#include "content/public/browser/render_process_host.h"
#include "content/public/browser/browser_context.h"
#include "content/public/browser/page.h"
#include "content/public/browser/render_frame_host.h"
#include "content/public/browser/render_widget_host.h"
#include "content/public/browser/save_page_type.h"
#include "content/public/browser/web_contents.h"
#include "content/public/browser/web_contents_observer.h"
#include "content/public/common/url_constants.h"
#include "net/base/filename_util.h"
#include "third_party/blink/public/mojom/window_features/window_features.mojom.h"
#include "ui/gfx/image/image.h"
#include "url/gurl.h"
#include "url/url_constants.h"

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
void PostCloseWebContents(content::WebContents* contents);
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
    pending_external_file_drop.Invalidate();
    RetargetDiscardedTab(this, new_contents);
  }
  void DidStartNavigation(content::NavigationHandle* handle) override {
    if (!handle)
      return;
    content::RenderWidgetHost* navigating_widget = nullptr;
    bool navigating_frame_is_local_root = false;
    if (content::RenderFrameHost* previous =
            content::RenderFrameHost::FromID(
                handle->GetPreviousRenderFrameHostId())) {
      navigating_widget = previous->GetRenderWidgetHost();
      content::RenderFrameHost* parent = previous->GetParent();
      navigating_frame_is_local_root =
          navigating_widget != nullptr &&
          (!parent || parent->GetRenderWidgetHost() != navigating_widget);
    }
    pending_external_file_drop.OnNavigationStarted(
        handle->IsInPrimaryMainFrame(), navigating_frame_is_local_root,
        navigating_widget);
    if (engine_adopted_private && handle->IsInPrimaryMainFrame()) {
      const GURL& url = handle->GetURL();
      if (url.SchemeIsFile() ||
          (url.SchemeIs(url::kBlobScheme) &&
           !shaar::windows_tabs::IsAllowedPrivateAdoptionURL(url))) {
        PostCloseWebContents(web_contents());
      }
    }
  }
  void PrimaryPageChanged(content::Page& /*page*/) override {
    pending_external_file_drop.Invalidate();
  }
  void WasDiscarded() override {
    // Replace-path discard attaches tab helpers, including the favicon
    // driver, only after AboutToBeDiscarded returns.
    RebindFavicon(this);
    shaar::tab_lifecycle::NoteDiscarded(engine, profile_id, session_id,
                                        window_id, tab_id, web_contents());
  }
  void WebContentsDestroyed() override {
    pending_external_file_drop.Invalidate();
    shaar::save_prompts::DismissSavePromptsForDestroyedContents(
        web_contents());
    favicon_observation.Reset();
    // Drop the WebContents pointer before a queued view update can request it.
    shaar::agent_bridge::RevokeForTab(engine, this);
    Browser* closing = browser;
    auto& registry = shaar::windows_tabs::Registry();
    registry.UnbindTab(engine, window, this);
    // WebContentsDestroyed runs before TabStripEmpty closes the Browser.
    // Retire the Browser binding only when its tab strip is also empty so
    // closing the window closes every page in the strip.
    if (closing && registry.ShouldRetireBrowserOnTabDestroy(
                       closing,
                       shaar::windows_tabs::TabStripWillBeEmptyAfterDestroy(
                           closing->GetTabStripModel(), web_contents()))) {
      registry.RetireClosingBrowser(closing);
    }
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
  bool claimed_by_host = true;
  bool engine_adopted_private = false;
  shaar::windows_tabs::PendingExternalFileDropGate pending_external_file_drop;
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
  shaar::local_network::CarryOver(tab->web_contents(), new_contents);
  shaar::media::CarryMuteOver(tab->web_contents(), new_contents);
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
                                                                       contents) ||
            shaar::windows_tabs::Registry().HasBoundTabForBrowser(browser_,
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

void CloseBrowserWithoutWindow(base::WeakPtr<BrowserWindowInterface> created);

void PostSoon(base::OnceClosure task) {
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(FROM_HERE,
                                                          std::move(task));
}

// Off-the-record browsers that have closed. Chromium deletes a browser in a task
// of its own, after it has told everybody that it closed.
auto& ClosedBrowsers() {
  static base::NoDestructor<
      std::vector<base::WeakPtr<BrowserWindowInterface>>>
      browsers;
  return *browsers;
}

// Sessions of closed windows. They end when Chromium has deleted the browsers.
auto& EndingSessions() {
  static base::NoDestructor<
      std::vector<std::pair<shaar_engine*, shaar_private_session*>>>
      sessions;
  return *sessions;
}

base::RepeatingTimer& EndSessionsTimer() {
  static base::NoDestructor<base::RepeatingTimer> timer;
  return *timer;
}

// Nobody tells when a browser is deleted, so this looks for it now and then. A
// timer, because a browser that stays must not keep the main thread busy.
void EndSessionsSoon() {
  if (EndSessionsTimer().IsRunning())
    return;
  EndSessionsTimer().Start(FROM_HERE, base::Milliseconds(20),
                           base::BindRepeating([] {
                             if (shaar::windows_tabs::EndSessionsOfClosedWindows())
                               EndSessionsTimer().Stop();
                           }));
}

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

  void OnBrowserCreated(BrowserWindowInterface* created) override {
    if (!shaar::windows_tabs::IsKeptOffScreen(created->GetType()))
      return;
    // A Shaar window binds its browser right after creating it. Other callers
    // still use theirs, at the latest in a task they post after this one.
    PostSoon(base::BindOnce(
        &PostSoon,
        base::BindOnce(&CloseBrowserWithoutWindow, created->GetWeakPtr())));
  }

  void OnBrowserClosed(BrowserWindowInterface* closed) override {
    if (closed->GetProfile()->IsOffTheRecord())
      ClosedBrowsers().push_back(closed->GetWeakPtr());
    auto* browser = static_cast<Browser*>(closed);
    tab_observers_.erase(browser);
    auto& registry = shaar::windows_tabs::Registry();
    std::vector<shaar_engine*> engines;
    for (const auto& [window, handle] : Windows()) {
      if (std::ranges::find(engines, handle->engine) == engines.end())
        engines.push_back(handle->engine);
    }
    for (shaar_engine* engine : engines)
      shaar::extensions_host::ClosePopupsForBrowser(engine, browser);
    std::vector<shaar_window*> finished;
    for (const auto& [window, handle] : Windows()) {
      registry.CompleteBrowserClose(handle->engine, window, browser);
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
  shaar_engine* engine = found->second->engine;
  const std::string window_id = found->second->id;
  const std::string profile_id = found->second->profile_id;
  const std::string session_id = found->second->session_id;
  shaar_private_session* private_session = found->second->private_session;
  std::string().swap(found->second->id);
  std::string().swap(found->second->profile_id);
  std::string().swap(found->second->session_id);
  RetiredWindows().push_back(std::move(found->second));
  windows.erase(found);
  shaar::agent_bridge::RevokeForWindow(engine, window);
  shaar::extensions_host::ClosePopupsForWindow(engine, window);
  shaar::windows_tabs::Registry().UnbindWindow(engine, window);
  static constexpr char kClosed[] = R"({"kind":"closed","schemaVersion":1})";
  if (!profile_id.empty()) {
    shaar::EmitEvent(engine, SHAAR_EVENT_WINDOW,
                     {profile_id.data(), profile_id.size()},
                     {session_id.data(), session_id.size()},
                     {window_id.data(), window_id.size()}, {},
                     {kClosed, sizeof(kClosed) - 1});
  }
  if (!private_session)
    return;
  EndingSessions().emplace_back(engine, private_session);
  if (!shaar::windows_tabs::EndSessionsOfClosedWindows())
    EndSessionsSoon();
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
  if (!state || state->closing)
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
    shaar_engine* const source_engine = source->engine;
    shaar_profile* const source_profile = source->profile;
    const std::string profile_id(
        services->ProfileID(source_engine, source_profile));
    std::string native_id;
    if (!shaar::RequestAppWindow(source_engine, profile_id, request_type,
                                 user_gesture, std::nullopt, &native_id))
      return nullptr;
    shaar_window* window = WindowForNativeID(source_engine, native_id);
    if (!window)
      return nullptr;
    shaar::windows_tabs::ExpectPopup(window, nullptr);
    shaar_scope scope = {sizeof(shaar_scope), source_profile, nullptr};
    Profile* native_profile =
        services->ResolveProfile(source_engine, source_profile);
    return native_profile
               ? BrowserForScope(source_engine, window, scope, native_profile)
               : nullptr;
  }
  return nullptr;
}

void CloseWebContentsNow(content::WebContents* contents) {
  if (!contents)
    return;
  if (g_browser_process && g_browser_process->GetFeatures()) {
    if (auto* collection = GlobalBrowserCollection::GetInstance()) {
      if (BrowserWindowInterface* bwi =
              collection->FindBrowserWithTab(contents)) {
        if (TabStripModel* model = bwi->GetTabStripModel()) {
          const int index = model->GetIndexOfWebContents(contents);
          if (index >= 0) {
            model->CloseWebContentsAt(index, 0);
            return;
          }
        }
      }
    }
  }
  contents->Close();
}

void ClosePostedWebContents(base::WeakPtr<content::WebContents> weak_contents) {
  CloseWebContentsNow(weak_contents.get());
}

void DetachAndRetireTabSilently(shaar_tab* tab) {
  if (!tab)
    return;
  auto& tab_handles = TabHandles();
  auto found = tab_handles.find(tab);
  if (found == tab_handles.end())
    return;
  shaar::windows_tabs::Registry().UnbindTab(tab->engine, tab->window, tab);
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
}

void CloseUnclaimedAdoptedTab(uint64_t serial) {
  auto& tab_handles = TabHandles();
  auto found = std::find_if(tab_handles.begin(), tab_handles.end(),
                            [serial](const auto& item) {
                              return item.second->serial == serial;
                            });
  if (found == tab_handles.end())
    return;
  shaar_tab* tab = found->first;
  if (!LiveTab(tab) || tab->claimed_by_host)
    return;
  content::WebContents* contents = tab->web_contents();
  DetachAndRetireTabSilently(tab);
  CloseWebContentsNow(contents);
}

void PostCloseUnclaimedAdoptedTab(uint64_t serial) {
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(&CloseUnclaimedAdoptedTab, serial));
}

GURL PendingURLForContents(content::WebContents* contents) {
  if (!contents)
    return GURL();
  content::NavigationEntry* pending =
      contents->GetController().GetPendingEntry();
  return pending ? pending->GetURL() : GURL();
}

bool IsLiveBrowser(Browser* browser) {
  if (!browser)
    return false;
  if (!g_browser_process || !g_browser_process->GetFeatures())
    return true;
  auto* collection = GlobalBrowserCollection::GetInstance();
  if (!collection)
    return true;
  bool live = false;
  collection->ForEach([&](BrowserWindowInterface* candidate) {
    if (candidate == browser) {
      live = true;
      return false;
    }
    return true;
  });
  return live;
}

void CloseBrowser(Browser* browser) {
  if (TabStripModel* model = browser->GetTabStripModel()) {
    if (!model->empty())
      model->CloseAllTabs();
  }
  if (IsLiveBrowser(browser) && !browser->IsDeleteScheduled()) {
    if (ui::BaseWindow* native_window = browser->GetWindow())
      native_window->Close();
  }
}

// A page must never run where nobody can see or close it.
void CloseBrowserWithoutWindow(base::WeakPtr<BrowserWindowInterface> created) {
  auto* browser = static_cast<Browser*>(created.get());
  if (!browser || browser->IsDeleteScheduled() ||
      shaar::windows_tabs::Registry().OwnsBrowser(browser))
    return;
  LOG(WARNING) << "Closing a browser window that no Shaar window shows";
  CloseBrowser(browser);
}

// The page that opened `contents`: its window.opener, or else the tab whose
// link was opened, which a new-window link does not tell the page about.
content::WebContents* FindOpenerContents(TabStripModel* model,
                                         content::WebContents* contents) {
  if (content::RenderFrameHost* opener = contents->GetOpener())
    return content::WebContents::FromRenderFrameHost(opener);
  const int index = model->GetIndexOfWebContents(contents);
  if (index < 0)
    return nullptr;
  tabs::TabInterface* opener = model->GetOpenerOfTabAt(index);
  return opener ? opener->GetContents() : nullptr;
}

void AdoptEngineCreatedTab(Browser* browser, content::WebContents* contents) {
  if (!contents)
    return;
  if (!browser || !browser->GetTabStripModel()) {
    PostCloseWebContents(contents);
    return;
  }
  auto& registry = shaar::windows_tabs::Registry();
  const GURL visible_url = contents->GetVisibleURL();
  const GURL pending_url = PendingURLForContents(contents);
  content::WebContents* opener_contents =
      FindOpenerContents(browser->GetTabStripModel(), contents);
  content::WebContents* active_contents =
      browser->GetTabStripModel()->GetActiveWebContents();
  const bool is_active = active_contents == contents;

  for (const auto& [window, handle] : Windows()) {
    if (!LiveWindow(window))
      continue;
    auto* state = registry.FindWindowState(handle->engine, window);
    if (!state || state->closing)
      continue;

    if (window->kind == SHAAR_WINDOW_PRIVATE) {
      if (state->browser != browser)
        continue;
      auto* private_sessions = shaar::EngineContext().private_sessions;
      Profile* parent = nullptr;
      Profile* otr = nullptr;
      std::string_view profile_id;
      std::string_view session_id;
      if (!private_sessions || !window->private_session ||
          !private_sessions->Resolve(handle->engine, window->private_session,
                                     &parent, &otr, &profile_id, &session_id) ||
          !otr || browser->GetProfile() != otr ||
          contents->GetBrowserContext() != otr) {
        PostCloseWebContents(contents);
        return;
      }
      auto matches_private = [&](shaar_tab* candidate) {
        return candidate && candidate->engine == handle->engine &&
               candidate->window == window &&
               candidate->private_session == window->private_session &&
               LiveTab(candidate);
      };
      shaar_tab* opener = nullptr;
      shaar_tab* active_opener = nullptr;
      shaar_tab* same_window_opener = nullptr;
      for (const auto& [candidate, candidate_handle] : TabHandles()) {
        if (!matches_private(candidate))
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
        if (!same_window_opener)
          same_window_opener = candidate;
      }
      if (!opener)
        opener = active_opener ? active_opener : same_window_opener;
      const std::string opener_tab_id = opener ? opener->tab_id : std::string();
      const auto action = shaar::windows_tabs::DecideEngineCreatedTabAction(
          SHAAR_WINDOW_PRIVATE, visible_url, pending_url, opener != nullptr,
          is_active, handle->engine && handle->engine->on_event != nullptr);
      if (action == shaar::windows_tabs::TabAdoptionAction::kCloseImmediately) {
        PostCloseWebContents(contents);
        return;
      }
      const bool foreground =
          action == shaar::windows_tabs::TabAdoptionAction::kAdoptForeground;
      const std::string tab_id = base::ToUpperASCII(
          base::Uuid::GenerateRandomV4().AsLowercaseString());
      auto adopted = std::make_unique<shaar_tab>(contents, ++next_tab_serial);
      adopted->engine = handle->engine;
      adopted->window = window;
      adopted->browser = browser;
      adopted->profile = nullptr;
      adopted->private_session = window->private_session;
      adopted->profile_id = std::string(profile_id);
      adopted->session_id = std::string(session_id);
      adopted->window_id = window->id;
      adopted->tab_id = tab_id;
      adopted->claimed_by_host = false;
      adopted->engine_adopted_private = true;
      adopted->navigation =
          std::make_unique<shaar::navigation::NavigationObserver>(
              adopted->engine, contents, adopted->profile_id,
              adopted->session_id, adopted->window_id, adopted->tab_id);
      adopted->media = shaar::media::CreateMediaTracker(
          adopted->engine, contents, adopted->profile_id, adopted->session_id,
          adopted->window_id, adopted->tab_id);
      if (auto* driver =
              favicon::ContentFaviconDriver::FromWebContents(contents)) {
        adopted->favicon_observation.Observe(driver);
      }
      shaar_tab* raw = adopted.get();
      if (!registry.ReserveTab(raw->engine, window, raw, tab_id)) {
        adopted->favicon_observation.Reset();
        adopted->navigation.reset();
        adopted->media.reset();
        adopted->RetargetWebContents(nullptr);
        PostCloseWebContents(contents);
        return;
      }
      registry.BindTab(raw->engine, window, raw, tab_id, browser, contents);
      const uint64_t serial = raw->serial;
      TabHandles().emplace(raw, std::move(adopted));

      base::DictValue payload;
      payload.Set("kind", "opened");
      payload.Set("schemaVersion", 1);
      payload.Set("openerTabID", opener_tab_id);
      payload.Set("url", visible_url.spec());
      payload.Set("foreground", foreground);
      std::string json;
      if (!base::JSONWriter::Write(base::Value(std::move(payload)), &json)) {
        DetachAndRetireTabSilently(raw);
        PostCloseWebContents(contents);
        return;
      }
      if (shaar::EmitEventWithAfterDelivery(
              raw->engine, SHAAR_EVENT_TAB,
              {raw->profile_id.data(), raw->profile_id.size()},
              {raw->session_id.data(), raw->session_id.size()},
              {raw->window_id.data(), raw->window_id.size()},
              {raw->tab_id.data(), raw->tab_id.size()},
              {json.data(), json.size()},
              [serial]() { PostCloseUnclaimedAdoptedTab(serial); }) !=
          SHAAR_OK) {
        DetachAndRetireTabSilently(raw);
        PostCloseWebContents(contents);
        return;
      }
      return;
    }

    if (window->kind != SHAAR_WINDOW_REGULAR)
      continue;
    auto* services = shaar::EngineContext().profile_services;
    if (!services)
      continue;
    auto browser_profile = std::find_if(
        state->browsers_by_profile.begin(), state->browsers_by_profile.end(),
        [browser](const auto& entry) { return entry.second == browser; });
    if (browser_profile == state->browsers_by_profile.end())
      continue;
    const std::string browser_profile_id = browser_profile->first;
    auto matches_profile = [&](shaar_tab* candidate) {
      return candidate && candidate->engine == handle->engine &&
             candidate->profile_id == browser_profile_id &&
             candidate->profile && LiveTab(candidate) &&
             services->ResolveProfile(candidate->engine, candidate->profile) ==
                 browser->GetProfile();
    };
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
    shaar_profile* profile_handle = opener ? opener->profile : nullptr;
    std::string profile_id = opener ? opener->profile_id : std::string();
    const bool has_opener = opener != nullptr;
    const std::string opener_tab_id = opener ? opener->tab_id : std::string();
    if (!has_opener && !browser_profile_id.empty()) {
      shaar_profile* found =
          services->FindProfileByID(handle->engine, browser_profile_id);
      if (found &&
          services->ResolveProfile(handle->engine, found) ==
              browser->GetProfile()) {
        profile_handle = found;
        profile_id = browser_profile_id;
      }
    }
    const bool has_owner = shaar::windows_tabs::CanAdoptRegularEngineCreatedTab(
        has_opener, profile_handle != nullptr);
    const auto action = shaar::windows_tabs::DecideEngineCreatedTabAction(
        SHAAR_WINDOW_REGULAR, visible_url, pending_url, has_owner,
        is_active, handle->engine && handle->engine->on_event != nullptr);
    if (action == shaar::windows_tabs::TabAdoptionAction::kCloseImmediately) {
      PostCloseWebContents(contents);
      return;
    }
    const bool foreground =
        action == shaar::windows_tabs::TabAdoptionAction::kAdoptForeground;
    const std::string tab_id = base::ToUpperASCII(
        base::Uuid::GenerateRandomV4().AsLowercaseString());
    auto adopted = std::make_unique<shaar_tab>(contents, ++next_tab_serial);
    adopted->engine = handle->engine;
    adopted->window = window;
    adopted->browser = browser;
    adopted->profile = profile_handle;
    adopted->private_session = nullptr;
    adopted->profile_id = profile_id;
    adopted->window_id = window->id;
    adopted->tab_id = tab_id;
    adopted->claimed_by_host = false;
    adopted->navigation = std::make_unique<shaar::navigation::NavigationObserver>(
        adopted->engine, contents, adopted->profile_id, "", adopted->window_id,
        adopted->tab_id);
    adopted->media = shaar::media::CreateMediaTracker(
        adopted->engine, contents, adopted->profile_id, "", adopted->window_id,
        adopted->tab_id);
    if (auto* driver = favicon::ContentFaviconDriver::FromWebContents(contents))
      adopted->favicon_observation.Observe(driver);
    shaar_tab* raw = adopted.get();
    if (!registry.ReserveTab(raw->engine, window, raw, tab_id)) {
      adopted->favicon_observation.Reset();
      adopted->navigation.reset();
      adopted->media.reset();
      adopted->RetargetWebContents(nullptr);
      PostCloseWebContents(contents);
      return;
    }
    registry.BindTab(raw->engine, window, raw, tab_id, browser, contents);
    const uint64_t serial = raw->serial;
    TabHandles().emplace(raw, std::move(adopted));
    if (window->profile_id.empty())
      window->profile_id = profile_id;

    base::DictValue payload;
    payload.Set("kind", "opened");
    payload.Set("schemaVersion", 1);
    if (has_opener)
      payload.Set("openerTabID", opener_tab_id);
    payload.Set("url", visible_url.spec());
    payload.Set("foreground", foreground);
    std::string json;
    if (!base::JSONWriter::Write(base::Value(std::move(payload)), &json)) {
      DetachAndRetireTabSilently(raw);
      PostCloseWebContents(contents);
      return;
    }
    if (shaar::EmitEventWithAfterDelivery(
            raw->engine, SHAAR_EVENT_TAB,
            {raw->profile_id.data(), raw->profile_id.size()}, {},
            {raw->window_id.data(), raw->window_id.size()},
            {raw->tab_id.data(), raw->tab_id.size()},
            {json.data(), json.size()},
            [serial]() { PostCloseUnclaimedAdoptedTab(serial); }) != SHAAR_OK) {
      DetachAndRetireTabSilently(raw);
      PostCloseWebContents(contents);
      return;
    }
    return;
  }
  PostCloseWebContents(contents);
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

LocalFileLinkDecision ClassifyLocalFileLinkOpen(
    bool is_regular_non_otr,
    const GURL& source_committed_url,
    const GURL& target_url,
    WindowOpenDisposition disposition,
    GURL* normalized_target_url) {
  if (normalized_target_url)
    *normalized_target_url = GURL();
  if (!target_url.SchemeIsFile())
    return LocalFileLinkDecision::kNotApplicable;
  if (!is_regular_non_otr || !source_committed_url.SchemeIsFile())
    return LocalFileLinkDecision::kBlock;
  if (disposition == WindowOpenDisposition::CURRENT_TAB)
    return LocalFileLinkDecision::kAllowInCurrentTab;
  if (disposition != WindowOpenDisposition::NEW_FOREGROUND_TAB &&
      disposition != WindowOpenDisposition::NEW_BACKGROUND_TAB) {
    return LocalFileLinkDecision::kBlock;
  }
  if (!target_url.is_valid())
    return LocalFileLinkDecision::kBlock;
  // For local file-to-file links only, strip query and fragment so links like
  // chapter2.html#section open chapter2.html cleanly via shaar_tab_open_file
  // while keeping IsAllowedLocalFileURL strict for drops and host opens.
  GURL::Replacements strip_query_and_ref;
  strip_query_and_ref.ClearQuery();
  strip_query_and_ref.ClearRef();
  const GURL stripped = target_url.ReplaceComponents(strip_query_and_ref);
  if (!stripped.is_valid() ||
      !shaar::navigation::IsAllowedLocalFileURL(stripped.spec(), stripped)) {
    return LocalFileLinkDecision::kBlock;
  }
  if (normalized_target_url)
    *normalized_target_url = stripped;
  return disposition == WindowOpenDisposition::NEW_BACKGROUND_TAB
             ? LocalFileLinkDecision::kRouteToAppBackground
             : LocalFileLinkDecision::kRouteToAppForeground;
}

PendingExternalFileDropGate::PendingExternalFileDropGate() = default;
PendingExternalFileDropGate::~PendingExternalFileDropGate() = default;

uint64_t PendingExternalFileDropGate::Register(
    const void* target_widget,
    std::vector<base::FilePath> dropped_files) {
  pending_.reset();
  if (!target_widget || dropped_files.empty())
    return 0;
  if (dropped_files.size() > kMaxUnhandledFileDropCount)
    dropped_files.resize(kMaxUnhandledFileDropCount);
  if (++next_token_ == 0)
    ++next_token_;
  pending_ = Entry{next_token_, target_widget, std::move(dropped_files)};
  return pending_->token;
}

void PendingExternalFileDropGate::Invalidate() {
  pending_.reset();
}

void PendingExternalFileDropGate::OnNavigationStarted(
    bool is_primary_main_frame,
    bool navigating_frame_is_local_root,
    const void* navigating_widget) {
  if (!pending_)
    return;
  if (is_primary_main_frame ||
      (navigating_frame_is_local_root && navigating_widget &&
       pending_->target_widget == navigating_widget)) {
    pending_.reset();
  }
}

std::optional<std::vector<base::FilePath>> PendingExternalFileDropGate::Consume(
    const void* target_widget,
    uint64_t drop_token,
    bool unhandled_file_drop) {
  if (!pending_ || drop_token == 0 || pending_->token != drop_token)
    return std::nullopt;
  Entry entry = std::move(*pending_);
  pending_.reset();
  if (!unhandled_file_drop || !target_widget ||
      entry.target_widget != target_widget) {
    return std::nullopt;
  }
  return std::move(entry.dropped_files);
}

std::vector<std::string> FilterUnhandledExternalFileDropURLs(
    const std::vector<base::FilePath>& dropped_files) {
  std::vector<std::string> urls;
  const size_t limit =
      std::min(dropped_files.size(), kMaxUnhandledFileDropCount);
  urls.reserve(limit);
  for (size_t i = 0; i < limit; ++i) {
    const base::FilePath& path = dropped_files[i];
    if (path.empty() || !path.IsAbsolute() || path.ReferencesParent() ||
        path.EndsWithSeparator()) {
      continue;
    }
    const GURL url = net::FilePathToFileURL(path);
    if (!url.is_valid() ||
        !shaar::navigation::IsAllowedLocalFileURL(url.spec(), url)) {
      continue;
    }
    urls.push_back(url.spec());
  }
  return urls;
}

std::optional<std::string> BuildUnhandledFileDropPayload(
    const std::vector<std::string>& urls,
    bool foreground) {
  if (urls.empty())
    return std::nullopt;
  base::DictValue payload;
  payload.Set("kind", "unhandled_file_drop");
  payload.Set("schemaVersion", 1);
  payload.Set("foreground", foreground);
  base::ListValue url_list;
  const size_t limit = std::min(urls.size(), kMaxUnhandledFileDropCount);
  for (size_t i = 0; i < limit; ++i) {
    url_list.Append(urls[i]);
  }
  payload.Set("urls", std::move(url_list));
  std::string json;
  if (!base::JSONWriter::Write(base::Value(std::move(payload)), &json) ||
      json.empty()) {
    return std::nullopt;
  }
  return json;
}

namespace {

void EmitValidatedFileOpenEvent(shaar_tab* tab,
                                const std::vector<std::string>& urls,
                                bool foreground) {
  if (!tab || !tab->engine)
    return;
  const std::optional<std::string> json =
      BuildUnhandledFileDropPayload(urls, foreground);
  if (!json)
    return;
  shaar::EmitEvent(tab->engine, SHAAR_EVENT_TAB,
                   {tab->profile_id.data(), tab->profile_id.size()}, {},
                   {tab->window_id.data(), tab->window_id.size()},
                   {tab->tab_id.data(), tab->tab_id.size()},
                   {json->data(), json->size()});
}

bool IsRegularNonOTRTab(shaar_tab* tab, content::WebContents* contents) {
  if (!tab || !contents || !tab->window || !LiveWindow(tab->window))
    return false;
  if (tab->window->kind != SHAAR_WINDOW_REGULAR ||
      tab->private_session != nullptr) {
    return false;
  }
  content::BrowserContext* context = contents->GetBrowserContext();
  return context && !context->IsOffTheRecord();
}

}  // namespace

void HandleUnhandledExternalFileDrop(
    content::WebContents* web_contents,
    const std::vector<base::FilePath>& dropped_files) {
  if (!web_contents || dropped_files.empty())
    return;
  shaar_tab* tab = FindPageTab(web_contents);
  if (!IsRegularNonOTRTab(tab, web_contents))
    return;
  const std::vector<std::string> urls =
      FilterUnhandledExternalFileDropURLs(dropped_files);
  EmitValidatedFileOpenEvent(tab, urls, /*foreground=*/true);
}

bool HandleFileOpenURLFromTab(content::WebContents* source,
                              const GURL& target_url,
                              WindowOpenDisposition disposition) {
  if (!target_url.SchemeIsFile())
    return false;
  if (!source)
    return true;
  shaar_tab* tab = FindPageTab(source);
  GURL normalized_target;
  const LocalFileLinkDecision decision = ClassifyLocalFileLinkOpen(
      IsRegularNonOTRTab(tab, source), source->GetLastCommittedURL(),
      target_url, disposition, &normalized_target);
  switch (decision) {
    case LocalFileLinkDecision::kNotApplicable:
    case LocalFileLinkDecision::kAllowInCurrentTab:
      return false;
    case LocalFileLinkDecision::kRouteToAppForeground:
      EmitValidatedFileOpenEvent(tab, {normalized_target.spec()},
                                 /*foreground=*/true);
      return true;
    case LocalFileLinkDecision::kRouteToAppBackground:
      EmitValidatedFileOpenEvent(tab, {normalized_target.spec()},
                                 /*foreground=*/false);
      return true;
    case LocalFileLinkDecision::kBlock:
      return true;
  }
  return true;
}

uint64_t RegisterPendingExternalFileDrop(
    content::WebContents* web_contents,
    content::RenderWidgetHost* target_rwh,
    std::vector<base::FilePath> dropped_files) {
  if (!web_contents)
    return 0;
  shaar_tab* tab = FindPageTab(web_contents);
  if (!tab)
    return 0;
  tab->pending_external_file_drop.Invalidate();
  if (!target_rwh || dropped_files.empty() ||
      !IsRegularNonOTRTab(tab, web_contents)) {
    return 0;
  }
  return tab->pending_external_file_drop.Register(target_rwh,
                                                  std::move(dropped_files));
}

void CompletePendingExternalFileDrop(content::WebContents* web_contents,
                                     content::RenderWidgetHost* target_rwh,
                                     uint64_t drop_token,
                                     bool unhandled_file_drop) {
  if (!web_contents)
    return;
  shaar_tab* tab = FindPageTab(web_contents);
  if (!tab)
    return;
  const std::optional<std::vector<base::FilePath>> files =
      tab->pending_external_file_drop.Consume(target_rwh, drop_token,
                                              unhandled_file_drop);
  if (!files)
    return;
  HandleUnhandledExternalFileDrop(web_contents, *files);
}

void CancelPendingExternalFileDrop(content::WebContents* web_contents) {
  if (!web_contents)
    return;
  if (shaar_tab* tab = FindPageTab(web_contents))
    tab->pending_external_file_drop.Invalidate();
}

std::optional<PageTab> FindTabOfPage(content::WebContents* contents) {
  std::optional<PageTab> tab = FindTabOfLeavingPage(contents);
  if (tab && Registry().EngineQuitRequested(tab->engine))
    return std::nullopt;
  return tab;
}

std::optional<PageTab> FindTabOfLeavingPage(content::WebContents* contents) {
  shaar_tab* tab = contents ? FindPageTab(contents) : nullptr;
  if (!tab || !shaar::lifecycle::EngineIsReady(tab->engine))
    return std::nullopt;
  const auto* window = Registry().FindWindowState(tab->engine, tab->window);
  if (!window || window->closing)
    return std::nullopt;
  return PageTab{tab->engine,
                 tab->window,
                 tab,
                 tab->profile_id,
                 tab->session_id,
                 tab->window_id,
                 tab->tab_id,
                 Registry().IsSelectedWebContents(tab->engine, tab->window, tab,
                                                  contents)};
}

bool WindowOfPageIsClosing(content::WebContents* contents) {
  shaar_tab* tab = contents ? FindPageTab(contents) : nullptr;
  const auto* window =
      tab ? Registry().FindWindowState(tab->engine, tab->window) : nullptr;
  return window && window->closing;
}

namespace {

bool HasOpenPrivateWindow(const Profile* profile) {
  return std::ranges::any_of(Windows(), [&](const auto& entry) {
    const auto& [window, handle] = entry;
    if (handle->kind != SHAAR_WINDOW_PRIVATE)
      return false;
    const auto* state = Registry().FindWindowState(handle->engine, window);
    return state && state->browser && !state->closing &&
           state->browser->GetProfile()->GetOriginalProfile() == profile;
  });
}

// Asks the app to open `url` for the page in `source`.
bool RequestOpenURL(const shaar_tab& source,
                    const GURL& url,
                    std::string_view disposition) {
  // The app may close the tab while it handles the event.
  shaar_engine* const engine = source.engine;
  const std::string profile_id = source.profile_id;
  const std::string session_id = source.session_id;
  const std::string window_id = source.window_id;
  const std::string tab_id = source.tab_id;
  base::DictValue payload;
  payload.Set("schemaVersion", 1);
  payload.Set("kind", "openURLRequested");
  payload.Set("sourceWindowID", window_id);
  payload.Set("sourceTabID", tab_id);
  payload.Set("profileID", profile_id);
  payload.Set("url", url.spec());
  payload.Set("disposition", disposition);
  std::string body;
  if (!base::JSONWriter::Write(base::Value(std::move(payload)), &body))
    return false;
  shaar::EmitEvent(engine, SHAAR_EVENT_DEVTOOLS,
                   {profile_id.data(), profile_id.size()},
                   {session_id.data(), session_id.size()},
                   {window_id.data(), window_id.size()},
                   {tab_id.data(), tab_id.size()},
                   {body.data(), body.size()});
  return true;
}

void RequestPrivateWindow(const BrowserWindowInterface* browser,
                          const GURL& url) {
  content::WebContents* contents =
      browser->GetTabStripModel()->GetActiveWebContents();
  const shaar_tab* source = contents ? FindPageTab(contents) : nullptr;
  if (source && url.SchemeIsHTTPOrHTTPS() && url.spec().size() <= 8192)
    RequestOpenURL(*source, url, "newPrivateWindow");
}

}  // namespace

WindowOpenDisposition DispositionForNavigation(
    const BrowserWindowInterface* browser,
    const GURL& url,
    WindowOpenDisposition disposition) {
  if (!browser)
    return disposition;
  for (const auto& [window, handle] : Windows()) {
    if (handle->kind != SHAAR_WINDOW_PRIVATE)
      continue;
    const auto* state = Registry().FindWindowState(handle->engine, window);
    if (state && state->browser == browser)
      return DecidePrivateNavigation(!state->closing, url, disposition);
  }
  if (disposition == WindowOpenDisposition::OFF_THE_RECORD &&
      !HasOpenPrivateWindow(browser->GetProfile())) {
    RequestPrivateWindow(browser, url);
    return WindowOpenDisposition::IGNORE_ACTION;
  }
  return disposition;
}

void RequestPictureInPictureOpener(content::WebContents* contents) {
  shaar_tab* opener = contents ? FindPageTab(contents) : nullptr;
  if (!opener)
    return;
  if (!AsksForPictureInPictureOpener(opener->private_session != nullptr,
                                     contents->HasPictureInPictureDocument())) {
    return;
  }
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
  if (shaar::local_network::IsRefused(source)) {
    const bool opener_is_shown =
        opener->browser &&
        opener->browser->GetTabStripModel()->GetActiveWebContents() == source;
    const std::optional<WindowOpenDisposition> without_window =
        shaar::local_network::DispositionWithoutWindow(disposition,
                                                       opener_is_shown);
    if (!without_window) {
      contents->reset();
      return true;
    }
    disposition = *without_window;
  }

  const GURL& effective_url =
      !target_url.is_empty() ? target_url : (*contents)->GetVisibleURL();
  if (effective_url.SchemeIsFile()) {
    GURL normalized_target;
    const LocalFileLinkDecision decision = ClassifyLocalFileLinkOpen(
        IsRegularNonOTRTab(opener, source), source->GetLastCommittedURL(),
        effective_url, disposition, &normalized_target);
    contents->reset();
    if (decision == LocalFileLinkDecision::kRouteToAppForeground ||
        decision == LocalFileLinkDecision::kRouteToAppBackground) {
      EmitValidatedFileOpenEvent(
          opener, {normalized_target.spec()},
          decision == LocalFileLinkDecision::kRouteToAppForeground);
    }
    return true;
  }

  // The website decides whether its source may be shown.
  const GURL source_of = WebsiteOfSourcePage(**contents);
  const bool shows_source = !source_of.is_empty();
  if (target_url.SchemeIs(content::kViewSourceScheme) != shows_source) {
    contents->reset();
    return true;
  }
  const GURL& page_url = shows_source ? source_of : target_url;

  shaar_engine* const opener_engine = opener->engine;
  shaar_profile* const opener_profile = opener->profile;
  shaar_private_session* const opener_private_session = opener->private_session;
  const std::string opener_profile_id = opener->profile_id;
  const std::string opener_session_id = opener->session_id;
  const std::string opener_tab_id = opener->tab_id;
  const shaar_window_kind opener_window_kind = opener->window->kind;
  const bool is_private = opener_window_kind == SHAAR_WINDOW_PRIVATE;
  const GURL visible_url =
      shows_source ? source_of : (*contents)->GetVisibleURL();
  const GURL pending_url = PendingURLForContents(contents->get());
  if (is_private && (!IsAllowedPrivateAdoptionURL(page_url) ||
                     !IsAllowedPrivateAdoptionURL(visible_url) ||
                     !IsAllowedPrivateAdoptionURL(pending_url))) {
    contents->reset();
    return true;
  }
  shaar_window* destination = opener->window;
  bool in_new_window = false;
  Browser* browser = opener->browser;
  if (is_private) {
    if (!opener_private_session ||
        !shaar::EngineContext().private_sessions) {
      contents->reset();
      return true;
    }
    Profile* parent = nullptr;
    Profile* otr = nullptr;
    std::string_view profile_id;
    std::string_view session_id;
    if (!shaar::EngineContext().private_sessions->Resolve(
            opener_engine, opener_private_session, &parent, &otr,
            &profile_id, &session_id) ||
        !otr || (*contents)->GetBrowserContext() != otr) {
      contents->reset();
      return true;
    }
    shaar_scope scope = {sizeof(shaar_scope), nullptr, opener_private_session};
    browser = BrowserForScope(opener_engine, destination, scope, otr);
  } else if (user_gesture &&
             (disposition == WindowOpenDisposition::NEW_WINDOW ||
              disposition == WindowOpenDisposition::NEW_POPUP ||
              disposition == WindowOpenDisposition::SINGLETON_TAB)) {
    std::string request_type =
        disposition == WindowOpenDisposition::NEW_WINDOW ? "normal" : "popup";
    std::string native_id;
    if (!shaar::RequestAppWindow(opener_engine, opener_profile_id,
                                 request_type, user_gesture,
                                 PopupBounds(disposition, window_features),
                                 &native_id)) {
      contents->reset();
      return true;
    }
    destination = WindowForNativeID(opener_engine, native_id);
    if (!destination) {
      contents->reset();
      return true;
    }
    in_new_window = true;
    shaar_scope scope = {sizeof(shaar_scope), opener_profile, nullptr};
    auto* services = shaar::EngineContext().profile_services;
    Profile* profile = services
                           ? services->ResolveProfile(opener_engine,
                                                      opener_profile)
                           : nullptr;
    browser = profile
                  ? BrowserForScope(opener_engine, destination, scope, profile)
                  : nullptr;
  }
  auto* destination_state =
      destination ? Registry().FindWindowState(opener_engine, destination)
                  : nullptr;
  const bool destination_ready = destination && destination_state &&
                                 !destination_state->closing && browser &&
                                 browser->GetTabStripModel() != nullptr;
  const TabAdoptionAction action = DecidePageAdoptionAction(
      opener_window_kind, disposition, user_gesture, page_url, visible_url,
      destination_ready, opener_engine && opener_engine->on_event != nullptr);
  if (action != TabAdoptionAction::kAdoptForeground &&
      action != TabAdoptionAction::kAdoptBackground) {
    contents->reset();
    return true;
  }

  // Swift UUID.uuidString is uppercased before calling runtime methods. Keep
  // generated identities in that same canonical form so subsequent native
  // lookups find the tab adopted from AddNewContents.
  const std::string tab_id = base::ToUpperASCII(
      base::Uuid::GenerateRandomV4().AsLowercaseString());
  const std::string destination_id = destination->id;
  content::WebContents* raw_contents = contents->get();
  const bool foreground = action == TabAdoptionAction::kAdoptForeground;
  if (foreground && in_new_window)
    shaar::windows_tabs::ExpectPopup(destination, raw_contents);
  PendingNativeTabInsertions().insert(raw_contents);
  browser->GetTabStripModel()->AppendWebContents(std::move(*contents),
                                                 foreground);
  PendingNativeTabInsertions().erase(raw_contents);
  auto handle = std::make_unique<shaar_tab>(raw_contents, ++next_tab_serial);
  handle->engine = opener_engine;
  handle->window = destination;
  handle->browser = browser;
  handle->profile = opener_profile;
  handle->private_session = opener_private_session;
  handle->profile_id = opener_profile_id;
  handle->session_id = opener_session_id;
  handle->window_id = destination_id;
  handle->tab_id = tab_id;
  handle->claimed_by_host = false;
  handle->engine_adopted_private = is_private;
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
  const uint64_t serial = adopted->serial;
  TabHandles().emplace(adopted, std::move(handle));
  if (destination->profile_id.empty())
    destination->profile_id = opener_profile_id;

  base::DictValue payload;
  payload.Set("kind", "opened");
  payload.Set("schemaVersion", 1);
  payload.Set("openerTabID", opener_tab_id);
  payload.Set("url", shows_source
                         ? shaar::navigation::PageReadableURL(target_url)
                         : target_url.spec());
  payload.Set("foreground", foreground);
  std::string json;
  if (!base::JSONWriter::Write(base::Value(std::move(payload)), &json)) {
    DetachAndRetireTabSilently(adopted);
    CloseWebContentsNow(raw_contents);
    return true;
  }
  if (shaar::EmitEventWithAfterDelivery(
          adopted->engine, SHAAR_EVENT_TAB,
          {adopted->profile_id.data(), adopted->profile_id.size()},
          {adopted->session_id.data(), adopted->session_id.size()},
          {adopted->window_id.data(), adopted->window_id.size()},
          {adopted->tab_id.data(), adopted->tab_id.size()},
          {json.data(), json.size()},
          [serial]() { PostCloseUnclaimedAdoptedTab(serial); }) != SHAAR_OK) {
    DetachAndRetireTabSilently(adopted);
    CloseWebContentsNow(raw_contents);
    return true;
  }
  return true;
}

}  // namespace shaar::windows_tabs

namespace shaar::lifecycle {
void DrainPendingRequests(shaar_engine* engine) __attribute__((weak_import));
}  // namespace shaar::lifecycle

namespace shaar::windows_tabs {
bool EndSessionsOfClosedWindows() {
  // The end of a session is an event, and the app can open or close a window
  // then. So everything is looked at again for each session.
  while (true) {
    std::erase_if(ClosedBrowsers(),
                  [](const auto& browser) { return !browser; });
    if (!ClosedBrowsers().empty())
      return false;
    if (EndingSessions().empty())
      return true;
    const auto [engine, session] = EndingSessions().back();
    EndingSessions().pop_back();
    if (auto* sessions = shaar::EngineContext().private_sessions)
      sessions->ReleaseChild(engine, session);
  }
}

void StopObservingLifecycle() {
  // The engine lets go of its private sessions itself when it shuts down, and
  // Chromium deletes their profiles, after the browsers.
  EndSessionsTimer().Stop();
  EndingSessions().clear();
  ClosedBrowsers().clear();
  if (shaar::lifecycle::DrainPendingRequests)
    shaar::lifecycle::DrainPendingRequests(nullptr);
  Observer().StopObserving();
  std::vector<shaar_tab*> tabs;
  tabs.reserve(TabHandles().size());
  for (const auto& [tab, handle] : TabHandles())
    tabs.push_back(tab);
  for (shaar_tab* tab : tabs) {
    auto found = TabHandles().find(tab);
    if (found == TabHandles().end())
      continue;
    shaar_tab* handle = found->second.get();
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
  return selected && RequestOpenURL(*selected, url, "newForegroundTab");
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
  shaar::javascript_dialogs::LeavePendingBeforeUnloadInWindow(
      engine, std::string(window->id));
  // The answers can end the last page, and the window with it.
  state = LiveWindow(window) ? registry.FindWindowState(engine, window)
                             : nullptr;
  if (!state)
    return Result(SHAAR_OK, error);
  const std::vector<Browser*> pending(state->pending_closes.begin(),
                                      state->pending_closes.end());
  shaar::extensions_host::ClosePopupsForWindow(engine, window);
  if (pending.empty()) {
    FinalizeWindow(window);
    return Result(SHAAR_OK, error);
  }
  for (Browser* browser : pending) {
    if (!IsLiveBrowser(browser)) {
      registry.CompleteBrowserClose(engine, window, browser);
      continue;
    }
    CloseBrowser(browser);
  }
  if (registry.WindowCloseReady(engine, window))
    FinalizeWindow(window);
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
  if (!shaar::EngineIsLive(engine))
    return Result(SHAAR_NOT_FOUND, error);
  const std::string_view wanted_window(window_id.data, window_id.size);
  const std::string_view wanted_tab(tab_id.data, tab_id.size);
  auto& registry = shaar::windows_tabs::Registry();
  for (const auto& [tab, handle] : TabHandles()) {
    if (!LiveTab(tab) || tab->engine != engine ||
        tab->window_id != wanted_window || tab->tab_id != wanted_tab)
      continue;
    shaar_window* owner = LiveWindow(tab->window);
    if (!owner || owner->engine != engine || owner->id != wanted_window)
      continue;
    auto* state = registry.FindWindowState(engine, owner);
    if (!state || state->closing)
      continue;
    if (owner->kind == SHAAR_WINDOW_PRIVATE) {
      auto* private_sessions = shaar::EngineContext().private_sessions;
      if (!private_sessions || !owner->private_session ||
          tab->private_session != owner->private_session ||
          tab->profile != nullptr || tab->session_id.empty() ||
          tab->session_id != owner->session_id ||
          !private_sessions->Resolve(engine, owner->private_session, nullptr,
                                     nullptr, nullptr, nullptr)) {
        continue;
      }
    } else if (tab->private_session != nullptr || !tab->profile) {
      continue;
    }
    tab->claimed_by_host = true;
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
  shaar::profiles::MaybeWarmSpareRenderer(profile);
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

// The contents of `tab` for a call that needs nothing else from it.
static shaar_error_code LiveTabContents(shaar_tab* tab,
                                        content::WebContents** contents) {
  if (!pthread_main_np() || !tab)
    return SHAAR_INVALID_ARGUMENT;
  if (!LiveTab(tab))
    return SHAAR_NOT_FOUND;
  *contents = shaar::windows_tabs::Registry().FindWebContents(
      tab->engine, tab->window, tab);
  return *contents ? SHAAR_OK : SHAAR_NOT_FOUND;
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_tab_set_local_network_refused(
    shaar_tab* tab, int refused, shaar_error* error) {
  content::WebContents* contents = nullptr;
  const shaar_error_code status = LiveTabContents(tab, &contents);
  if (status != SHAAR_OK)
    return Result(status, error);
  return Result(shaar::local_network::SetRefused(contents, refused != 0)
                    ? SHAAR_OK
                    : SHAAR_CHROMIUM_ERROR,
                error);
}

extern "C" SHAAR_EXPORT shaar_error_code shaar_tab_load_allowed_local_url(
    shaar_tab* tab, shaar_bytes url, shaar_error* error) {
  content::WebContents* contents = nullptr;
  const shaar_error_code status = LiveTabContents(tab, &contents);
  if (status != SHAAR_OK)
    return Result(status, error);
  if (!url.size || !ValidURL(url))
    return Result(SHAAR_INVALID_ARGUMENT, error);
  if (!shaar::local_network::IsRefused(contents))
    return Result(SHAAR_CONFLICT, error);
  std::string target;
  const shaar_error_code validation = shaar::navigation::ValidateURL(
      std::string(url.data, url.size), &target);
  if (validation != SHAAR_OK)
    return Result(validation, error);
  if (!shaar::local_network::AllowHostOf(contents, GURL(target)))
    return Result(SHAAR_INVALID_ARGUMENT, error);
  const shaar_error_code started = shaar::navigation::Navigate(
      contents, target, /*user_initiated=*/false);
  if (started != SHAAR_OK)
    shaar::local_network::EndAllowance(contents);
  return Result(started, error);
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

void PostCloseWebContents(content::WebContents* contents) {
  if (!contents)
    return;
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE,
      base::BindOnce(&ClosePostedWebContents, contents->GetWeakPtr()));
}

namespace {

thread_local std::string g_private_runtime_audit_json;

shaar_error_code FailAudit(shaar_error_code code,
                           const char* message,
                           shaar_error* error) {
  if (!error)
    return code;
  const uint32_t supplied_size = error->size;
  if (supplied_size >= offsetof(shaar_error, code) + sizeof(error->code))
    error->code = code;
  if (supplied_size >=
      offsetof(shaar_error, platform_code) + sizeof(error->platform_code))
    error->platform_code = 0;
  if (supplied_size >= offsetof(shaar_error, message) + sizeof(error->message))
    error->message = {message, std::strlen(message)};
  return code;
}

bool TestingEnabled() {
  const char* testing = std::getenv("SHAAR_ENGINE_TESTING");
  return testing && std::strcmp(testing, "1") == 0;
}

bool MarkedProbeRoot(const shaar_engine* engine) {
  if (!engine)
    return false;
  const base::FilePath data_root = base::MakeAbsoluteFilePath(
      base::FilePath::FromUTF8Unsafe(engine->data_root));
  if (data_root.empty())
    return false;
  const base::FilePath root = data_root.DirName();
  if (data_root != root.Append("Chromium") ||
      root.BaseName().value().rfind("arcusis-engine-probe-", 0) != 0)
    return false;
  std::string marker;
  return base::ReadFileToString(root.Append(".arcusis-probe"), &marker) &&
         marker == "arcusis-engine-probe-v1\n";
}

shaar_error_code EngineAcceptsProbe(shaar_engine* engine, shaar_error* error) {
  if (!engine)
    return FailAudit(SHAAR_INVALID_ARGUMENT, "missing engine", error);
  if (!pthread_main_np())
    return FailAudit(SHAAR_INVALID_ARGUMENT, "main thread required", error);
  if (!shaar::EngineIsLive(engine) || !shaar::lifecycle::EngineIsReady(engine))
    return FailAudit(SHAAR_NOT_READY, "engine is not ready", error);
  if (!TestingEnabled())
    return FailAudit(SHAAR_POLICY_BLOCKED, "verification mode required", error);
  if (!MarkedProbeRoot(engine))
    return FailAudit(SHAAR_POLICY_BLOCKED, "foreign probe root", error);
  return SHAAR_OK;
}

}  // namespace

extern "C" SHAAR_EXPORT shaar_error_code shaar_test_private_runtime_audit(
    shaar_engine* engine,
    shaar_bytes* out_json,
    shaar_error* error) {
  if (out_json)
    *out_json = {};
  if (!out_json)
    return FailAudit(SHAAR_INVALID_ARGUMENT, "missing private runtime audit",
                     error);
  const shaar_error_code probe_status = EngineAcceptsProbe(engine, error);
  if (probe_status != SHAAR_OK)
    return probe_status;

  shaar::windows_tabs::PrivateRuntimeAuditSnapshot snapshot;
  if (g_browser_process && g_browser_process->profile_manager()) {
    std::unordered_set<const Profile*> otr_profiles;
    for (Profile* profile :
         g_browser_process->profile_manager()->GetLoadedProfiles()) {
      if (!profile)
        continue;
      if (profile->IsOffTheRecord()) {
        otr_profiles.insert(profile);
        if (profile->IsPrimaryOTRProfile())
          snapshot.has_primary_otr = true;
      } else {
        if (Profile* primary =
                profile->GetPrimaryOTRProfile(/*create_if_needed=*/false)) {
          snapshot.has_primary_otr = true;
          otr_profiles.insert(primary);
        }
        for (Profile* otr : profile->GetAllOffTheRecordProfiles()) {
          if (otr)
            otr_profiles.insert(otr);
        }
      }
    }
    snapshot.otr_profile_count = static_cast<int>(otr_profiles.size());
  }

  if (g_browser_process && g_browser_process->GetFeatures()) {
    if (auto* collection = GlobalBrowserCollection::GetInstance()) {
      collection->ForEach([&](BrowserWindowInterface* bwi) {
        if (!bwi)
          return true;
        Profile* profile = bwi->GetProfile();
        if (!profile || !profile->IsOffTheRecord())
          return true;
        ++snapshot.otr_browser_count;
        if (TabStripModel* model = bwi->GetTabStripModel())
          snapshot.otr_tab_strip_web_contents_count += model->count();
        return true;
      });
    }
  }

  for (content::WebContentsImpl* wc :
       content::WebContentsImpl::GetAllWebContents()) {
    if (!wc)
      continue;
    content::BrowserContext* context = wc->GetBrowserContext();
    if (context && context->IsOffTheRecord())
      ++snapshot.otr_web_contents_count;
  }

  for (auto it = content::RenderProcessHost::AllHostsIterator(); !it.IsAtEnd();
       it.Advance()) {
    content::RenderProcessHost* host = it.GetCurrentValue();
    if (!host)
      continue;
    content::BrowserContext* context = host->GetBrowserContext();
    if (!context || !context->IsOffTheRecord())
      continue;
    ++snapshot.otr_render_process_host_count;
    if (host->IsInitializedAndNotDead() && host->GetProcess().IsValid())
      ++snapshot.otr_live_renderer_process_count;
  }

  g_private_runtime_audit_json =
      shaar::windows_tabs::FormatPrivateRuntimeAuditJSON(snapshot);
  *out_json = {g_private_runtime_audit_json.data(),
               g_private_runtime_audit_json.size()};
  return FailAudit(SHAAR_OK, "", error);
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
  std::unique_ptr<shaar_tab> owned = std::move(found->second);
  tab_handles.erase(found);
  const std::string profile_id = owned->profile_id;
  const std::string session_id = owned->session_id;
  const std::string window_id = owned->window_id;
  const std::string tab_id = owned->tab_id;
  shaar_engine* engine = owned->engine;
  shaar_window* window = owned->window;
  std::string().swap(owned->favicon_png);
  std::string().swap(owned->profile_id);
  std::string().swap(owned->session_id);
  std::string().swap(owned->window_id);
  std::string().swap(owned->tab_id);
  RetiredTabs().push_back(std::move(owned));
  shaar::extensions_host::ClosePopupsForTab(engine, tab);
  tab->favicon_observation.Reset();
  tab->navigation.reset();
  tab->media.reset();
  tab->RetargetWebContents(nullptr);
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

namespace shaar::windows_tabs {

void SetWindowProfileIDForTesting(shaar_window* window,
                                  std::string profile_id) {
  auto found = Windows().find(window);
  if (found != Windows().end())
    found->second->profile_id = std::move(profile_id);
}

void FinalizeWindowForTesting(shaar_window* window) {
  FinalizeWindow(window);
}

uint64_t RegisterTabForTesting(shaar_engine* engine,
                               shaar_window* window,
                               std::string profile_id,
                               std::string tab_id,
                               content::WebContents* contents) {
  if (!engine || !window || !LiveWindow(window))
    return 0;
  auto handle = std::make_unique<shaar_tab>(contents, ++next_tab_serial);
  handle->engine = engine;
  handle->window = window;
  handle->profile_id = std::move(profile_id);
  handle->window_id = window->id;
  handle->tab_id = std::move(tab_id);
  shaar_tab* raw = handle.get();
  const uint64_t serial = raw->serial;
  Registry().ReserveTab(engine, window, raw, handle->tab_id);
  TabHandles().emplace(raw, std::move(handle));
  return serial;
}

void EndPageForTesting(uint64_t serial) {
  for (const auto& [tab, handle] : TabHandles()) {
    if (handle->serial == serial)
      Registry().UnbindTab(handle->engine, handle->window, tab);
  }
}

void CleanupTabForTesting(uint64_t serial) {
  CleanupTab(serial);
}

shaar_window* AddPrivateWindowForTesting(shaar_engine* engine,
                                         shaar_private_session* session,
                                         std::string window_id,
                                         BrowserWindowInterface* browser) {
  auto handle = std::make_unique<shaar_window>();
  handle->generation = ++next_window_generation;
  handle->engine = engine;
  handle->kind = SHAAR_WINDOW_PRIVATE;
  handle->private_session = session;
  handle->id = window_id;
  shaar_window* raw = handle.get();
  if (!Registry().ReserveWindow(engine, raw, std::move(window_id)))
    return nullptr;
  Registry().BindWindow(engine, raw, static_cast<Browser*>(browser));
  Windows().emplace(raw, std::move(handle));
  return raw;
}

void ReportBrowserClosedForTesting(BrowserWindowInterface* browser) {
  Observer().OnBrowserClosed(browser);
}

}  // namespace shaar::windows_tabs
