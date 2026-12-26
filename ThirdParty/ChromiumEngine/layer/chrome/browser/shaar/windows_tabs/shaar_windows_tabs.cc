// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"

#include <algorithm>
#include <cstdint>
#include <unordered_map>
#include <unordered_set>
#include <utility>

#include "base/functional/bind.h"
#include "base/location.h"
#include "base/no_destructor.h"
#include "base/task/sequenced_task_runner.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/shaar/devtools/shaar_devtools_panel.h"
#include "chrome/browser/shaar/devtools/shaar_devtools_viewports.h"
#include "chrome/browser/shaar/windows_tabs/shaar_page_view_binding.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "chrome/browser/ui/browser_window/public/desktop_browser_window_capabilities.h"
#include "chrome/browser/ui/incognito_allowed_url.h"
#include "chrome/browser/ui/tabs/tab_strip_model.h"
#include "chrome/browser/ui/tabs/tab_strip_model_observer.h"
#include "content/public/browser/navigation_controller.h"
#include "content/public/browser/navigation_entry.h"
#include "content/public/browser/web_contents.h"
#include "content/public/common/url_constants.h"
#include "third_party/blink/public/mojom/window_features/window_features.mojom.h"
#include "ui/gfx/geometry/rect.h"
#include "url/gurl.h"
#include "url/url_constants.h"

namespace shaar::windows_tabs {

bool ShouldEmitTabActivation(const TabStripSelectionChange& selection) {
  return selection.active_tab_changed() && !selection.selected_tabs_were_removed &&
         selection.new_contents;
}

std::optional<RequestedWindowBounds> PopupBounds(
    WindowOpenDisposition disposition,
    const blink::mojom::WindowFeatures& features) {
  const gfx::Rect& bounds = features.bounds;
  if (disposition != WindowOpenDisposition::NEW_POPUP || bounds.IsEmpty())
    return std::nullopt;
  // Chromium has already moved the bounds onto the screen, below the menu bar,
  // so only the page's own flags tell a position from the default.
  return RequestedWindowBounds{
      .x = bounds.x(),
      .y = bounds.y(),
      .width = bounds.width(),
      .height = bounds.height(),
      .has_origin = features.has_x || features.has_y};
}

bool IsTabDisposition(WindowOpenDisposition disposition) {
  return disposition != WindowOpenDisposition::NEW_PICTURE_IN_PICTURE;
}

bool IsKeptOffScreen(BrowserWindowInterface::Type type) {
  return type == BrowserWindowInterface::TYPE_NORMAL ||
         type == BrowserWindowInterface::TYPE_APP;
}

bool IsAllowedPrivateAdoptionURL(const GURL& url) {
  if (url.is_empty())
    return true;
  if (!url.is_valid())
    return false;
  const std::string& spec = url.spec();
  if (std::any_of(spec.begin(), spec.end(),
                  [](unsigned char c) { return c <= 0x20 || c == 0x7f; })) {
    return false;
  }
  if (url.SchemeIsHTTPOrHTTPS())
    return !url.host().empty();
  if (url.SchemeIs(url::kBlobScheme)) {
    const GURL inner(url.GetContentPiece());
    return inner.is_valid() && inner.SchemeIsHTTPOrHTTPS() &&
           !inner.host().empty() && !inner.has_username() &&
           !inner.has_password() && inner.path().size() > 1 &&
           inner.path().front() == '/';
  }
  return spec == "about:blank";
}

GURL WebsiteOfSourcePage(content::WebContents& contents) {
  content::NavigationEntry* entry = contents.GetController().GetVisibleEntry();
  return entry && entry->IsViewSourceMode() &&
                 entry->GetURL().SchemeIsHTTPOrHTTPS()
             ? entry->GetURL()
             : GURL();
}

WindowOpenDisposition DecidePrivateNavigation(
    bool window_is_open,
    const GURL& url,
    WindowOpenDisposition disposition) {
  // Settings, history and similar pages have no private version.
  if (!IsURLAllowedInIncognito(url))
    return WindowOpenDisposition::IGNORE_ACTION;
  if (disposition == WindowOpenDisposition::CURRENT_TAB)
    return disposition;
  if (!window_is_open)
    return WindowOpenDisposition::IGNORE_ACTION;
  if (disposition != WindowOpenDisposition::NEW_WINDOW &&
      disposition != WindowOpenDisposition::NEW_POPUP &&
      disposition != WindowOpenDisposition::OFF_THE_RECORD) {
    return disposition;
  }
  return IsAllowedPrivateAdoptionURL(url)
             ? WindowOpenDisposition::NEW_FOREGROUND_TAB
             : WindowOpenDisposition::IGNORE_ACTION;
}

bool AsksForPictureInPictureOpener(bool is_private, bool has_floating_document) {
  return is_private || has_floating_document;
}

TabAdoptionAction DecidePageAdoptionAction(shaar_window_kind kind,
                                           WindowOpenDisposition disposition,
                                           bool /*user_gesture*/,
                                           const GURL& target_url,
                                           const GURL& visible_url,
                                           bool has_destination_browser,
                                           bool has_event_callback) {
  if (!IsTabDisposition(disposition))
    return TabAdoptionAction::kLeaveToChromium;
  if (!has_destination_browser || !has_event_callback)
    return TabAdoptionAction::kCloseImmediately;
  if (kind == SHAAR_WINDOW_PRIVATE &&
      (!IsAllowedPrivateAdoptionURL(target_url) ||
       !IsAllowedPrivateAdoptionURL(visible_url))) {
    return TabAdoptionAction::kCloseImmediately;
  }
  return disposition == WindowOpenDisposition::NEW_BACKGROUND_TAB
             ? TabAdoptionAction::kAdoptBackground
             : TabAdoptionAction::kAdoptForeground;
}

TabAdoptionAction DecideEngineCreatedTabAction(
    std::optional<shaar_window_kind> kind,
    const GURL& visible_url,
    const GURL& pending_url,
    bool has_opener,
    bool is_active_contents,
    bool has_event_callback) {
  if (!kind || !has_opener || !has_event_callback ||
      visible_url.SchemeIs(content::kViewSourceScheme)) {
    return TabAdoptionAction::kCloseImmediately;
  }
  if (*kind == SHAAR_WINDOW_PRIVATE &&
      (!IsAllowedPrivateAdoptionURL(visible_url) ||
       !IsAllowedPrivateAdoptionURL(pending_url))) {
    return TabAdoptionAction::kCloseImmediately;
  }
  return is_active_contents ? TabAdoptionAction::kAdoptForeground
                            : TabAdoptionAction::kAdoptBackground;
}

bool CanAdoptRegularEngineCreatedTab(bool has_opener, bool has_known_profile) {
  return has_opener || has_known_profile;
}

bool TabStripWillBeEmptyAfterDestroy(const TabStripModel* model,
                                     const content::WebContents* destroying) {
  if (!model)
    return true;
  const int count = model->count();
  if (count == 0)
    return true;
  return count == 1 && destroying && model->GetWebContentsAt(0) == destroying;
}

std::string FormatPrivateRuntimeAuditJSON(
    const PrivateRuntimeAuditSnapshot& snapshot) {
  std::string json = "{\"schemaVersion\":1,\"hasPrimaryOTR\":";
  json += snapshot.has_primary_otr ? "true" : "false";
  json += ",\"otrProfileCount\":";
  json += std::to_string(snapshot.otr_profile_count);
  json += ",\"otrBrowserCount\":";
  json += std::to_string(snapshot.otr_browser_count);
  json += ",\"otrTabStripWebContentsCount\":";
  json += std::to_string(snapshot.otr_tab_strip_web_contents_count);
  json += ",\"otrWebContentsCount\":";
  json += std::to_string(snapshot.otr_web_contents_count);
  json += ",\"otrRenderProcessHostCount\":";
  json += std::to_string(snapshot.otr_render_process_host_count);
  json += ",\"otrLiveRendererProcessCount\":";
  json += std::to_string(snapshot.otr_live_renderer_process_count);
  json += "}";
  return json;
}

namespace {
int g_host_activation_depth = 0;
}  // namespace

bool HostActivationInProgress() {
  return g_host_activation_depth > 0;
}

ScopedHostActivation::ScopedHostActivation() {
  ++g_host_activation_depth;
}

ScopedHostActivation::~ScopedHostActivation() {
  --g_host_activation_depth;
}

namespace {
BrowserTabRegistryImpl g_registry;

struct BrowserCloseWatch {
  uint64_t id;
  base::CallbackListSubscription subscription;
};

std::unordered_map<uintptr_t, BrowserCloseWatch>& BrowserCloseWatches() {
  static base::NoDestructor<std::unordered_map<uintptr_t, BrowserCloseWatch>>
      watches;
  return *watches;
}

uint64_t NextBrowserCloseWatchId() {
  static uint64_t next_id = 0;
  return ++next_id;
}
}  // namespace

BrowserTabRegistryImpl& Registry() {
  return g_registry;
}

void BrowserTabRegistryImpl::BeginEngineQuit(shaar_engine* engine) {
  if (engine) {
    shaar::devtools::ClosePanelLeasesForEngine(engine);
    shaar::devtools::CloseViewportLeasesForEngine(engine);
    quitting_engines_.insert(engine);
  }
}

void BrowserTabRegistryImpl::CancelEngineQuit(shaar_engine* engine) {
  quitting_engines_.erase(engine);
}

bool BrowserTabRegistryImpl::EngineQuitRequested(shaar_engine* engine) const {
  return quitting_engines_.contains(engine);
}

BrowserTabRegistryImpl::WindowState* BrowserTabRegistryImpl::FindWindowState(
    shaar_engine* engine, shaar_window* window) {
  for (auto& entry : windows_)
    if (entry.engine == engine && entry.handle == window)
      return &entry;
  return nullptr;
}

bool BrowserTabRegistryImpl::ReserveWindow(shaar_engine* engine,
                                           shaar_window* window,
                                           std::string id) {
  if (!engine || !window || id.empty() || EngineQuitRequested(engine))
    return false;
  for (const auto& entry : windows_)
    if (entry.handle == window ||
        (entry.engine == engine && entry.window_id == id))
      return false;
  windows_.push_back({engine, window, nullptr, std::move(id), nullptr, {}, {}});
  return true;
}

bool BrowserTabRegistryImpl::HasTabID(shaar_engine* engine,
                                      shaar_window* window,
                                      std::string_view id) const {
  for (const auto& entry : tabs_)
    if (entry.engine == engine && entry.window == window && entry.id == id)
      return true;
  return false;
}

bool BrowserTabRegistryImpl::ReserveTab(shaar_engine* engine,
                                        shaar_window* window,
                                        shaar_tab* tab,
                                        std::string id) {
  if (!engine || !window || !tab || id.empty() || EngineQuitRequested(engine) ||
      !FindWindowState(engine, window) || HasTabID(engine, window, id))
    return false;
  for (const auto& entry : tabs_)
    if (entry.handle == tab)
      return false;
  tabs_.push_back({engine, window, tab, std::move(id), nullptr, nullptr});
  return true;
}

void BrowserTabRegistryImpl::UnbindTab(shaar_engine* engine,
                                       shaar_window* window,
                                       shaar_tab* tab) {
  shaar::devtools::ClosePanelLeaseForTab(FindWebContents(engine, window, tab));
  shaar::devtools::CloseViewportLeaseForTab(FindWebContents(engine, window, tab));
  std::erase_if(tabs_, [engine, window, tab](const TabEntry& entry) {
    return entry.engine == engine && entry.window == window &&
           entry.handle == tab;
  });
}

void BrowserTabRegistryImpl::DetachBrowserBindings(WindowState* state,
                                                   Browser* browser) {
  if (!state || !browser)
    return;
  std::erase_if(state->browsers_by_profile,
                [browser](const auto& entry) { return entry.second == browser; });
  if (state->browser == browser)
    state->browser = nullptr;
  if (state->active_browser == browser) {
    state->active_browser = nullptr;
    state->active_profile_id.clear();
  }
  if (!state->browsers_by_profile.empty()) {
    const auto& [id, remaining] = *state->browsers_by_profile.begin();
    if (!state->browser)
      state->browser = remaining;
    if (!state->active_browser) {
      state->active_browser = remaining;
      state->active_profile_id = id;
    }
  }
}

void BrowserTabRegistryImpl::UnbindBrowser(shaar_engine* engine,
                                           shaar_window* window,
                                           Browser* browser) {
  auto* state = FindWindowState(engine, window);
  if (!state || !browser)
    return;
  const bool retired = retired_browsers_.contains(browser);
  if (retired) {
    bool owned = state->browser == browser || state->active_browser == browser;
    if (!owned) {
      for (const auto& [id, registered] : state->browsers_by_profile) {
        if (registered == browser) {
          owned = true;
          break;
        }
      }
    }
    if (owned)
      state->draining_browsers.insert(browser);
  } else {
    state->pending_closes.erase(browser);
    state->draining_browsers.erase(browser);
  }
  DetachBrowserBindings(state, browser);
}

void BrowserTabRegistryImpl::CompleteBrowserClose(shaar_engine* engine,
                                                  shaar_window* window,
                                                  Browser* browser) {
  auto* state = FindWindowState(engine, window);
  if (!state || !browser)
    return;
  state->pending_closes.erase(browser);
  state->draining_browsers.erase(browser);
  DetachBrowserBindings(state, browser);
}

void BrowserTabRegistryImpl::RetireClosingBrowser(Browser* browser) {
  if (!browser) {
    return;
  }
  const bool inserted = retired_browsers_.insert(browser).second;
  if (inserted) {
    for (const auto& state : windows_) {
      UnbindBrowser(state.engine, state.handle, browser);
    }
  }
  // Drop the subscription after Notify returns. Erasing it here would reset
  // the callback list node while RegisterBrowserDidClose is still running.
  const uintptr_t address = reinterpret_cast<uintptr_t>(browser);
  const auto watch = BrowserCloseWatches().find(address);
  if (watch == BrowserCloseWatches().end()) {
    return;
  }
  const uint64_t watch_id = watch->second.id;
  base::SequencedTaskRunner::GetCurrentDefault()->PostTask(
      FROM_HERE, base::BindOnce(
                     [](uintptr_t closing_address, uint64_t closing_watch_id) {
                       auto& watches = BrowserCloseWatches();
                       auto current = watches.find(closing_address);
                       if (current != watches.end() &&
                           current->second.id == closing_watch_id) {
                         watches.erase(current);
                       }
                     },
                     address, watch_id));
}

bool BrowserTabRegistryImpl::BrowserHasBoundTabs(Browser* browser) const {
  if (!browser)
    return false;
  for (const auto& entry : tabs_)
    if (entry.browser == browser)
      return true;
  return false;
}

bool BrowserTabRegistryImpl::OwnsBrowser(Browser* browser) const {
  return browser && std::ranges::any_of(windows_, [&](const WindowState& state) {
    return state.browser == browser || state.pending_closes.contains(browser) ||
           state.draining_browsers.contains(browser) ||
           std::ranges::any_of(
               state.browsers_by_profile,
               [&](const auto& entry) { return entry.second == browser; });
  });
}

bool BrowserTabRegistryImpl::HasBoundTabForBrowser(
    Browser* browser, content::WebContents* contents) const {
  if (!browser || !contents)
    return false;
  for (const auto& entry : tabs_)
    if (entry.browser == browser && entry.contents == contents)
      return true;
  return false;
}

bool BrowserTabRegistryImpl::ShouldRetireBrowserOnTabDestroy(
    Browser* browser, bool tab_strip_empty) const {
  return browser && !BrowserHasBoundTabs(browser) && tab_strip_empty;
}

bool BrowserTabRegistryImpl::IsClosingBrowser(Browser* browser) const {
  return browser && retired_browsers_.contains(browser);
}

bool BrowserTabRegistryImpl::ReleaseIfClosing(Browser* browser) {
  if (!browser)
    return false;
  if (retired_browsers_.contains(browser)) {
    RetireClosingBrowser(browser);
    return true;
  }
  if (browser->IsDeleteScheduled()) {
    RetireClosingBrowser(browser);
    return true;
  }
  const auto* capabilities = browser->capabilities();
  if (capabilities && capabilities->IsAttemptingToCloseBrowser()) {
    RetireClosingBrowser(browser);
    return true;
  }
  return false;
}

void BrowserTabRegistryImpl::WatchBrowserClose(Browser* browser) {
  if (!browser) {
    return;
  }
  MarkBrowserCreated(browser);
  const uintptr_t address = reinterpret_cast<uintptr_t>(browser);
  if (BrowserCloseWatches().contains(address)) {
    return;
  }
  base::WeakPtr<BrowserWindowInterface> weak_browser = browser->GetWeakPtr();
  BrowserCloseWatches().emplace(
      address,
      BrowserCloseWatch{NextBrowserCloseWatchId(),
                        browser->RegisterBrowserDidClose(base::BindRepeating(
                            [](base::WeakPtr<BrowserWindowInterface> closing,
                               BrowserWindowInterface*) {
                              if (closing) {
                                Registry().RetireClosingBrowser(
                                    static_cast<Browser*>(closing.get()));
                              }
                            },
                            std::move(weak_browser)))});
}

void BrowserTabRegistryImpl::MarkBrowserCreated(Browser* browser) {
  if (!browser || !retired_browsers_.erase(browser)) {
    return;
  }
  // Replace any watch left under this address when the allocator reused it.
  BrowserCloseWatches().erase(reinterpret_cast<uintptr_t>(browser));
}

bool BrowserTabRegistryImpl::BeginWindowClose(shaar_engine* engine,
                                              shaar_window* window) {
  auto* state = FindWindowState(engine, window);
  if (!state)
    return false;
  if (state->closing)
    return true;
  state->closing = true;
  if (state->browser)
    state->pending_closes.insert(state->browser);
  for (const auto& [id, browser] : state->browsers_by_profile)
    if (browser)
      state->pending_closes.insert(browser);
  for (Browser* browser : state->draining_browsers)
    if (browser)
      state->pending_closes.insert(browser);
  return true;
}

bool BrowserTabRegistryImpl::WindowCloseReady(shaar_engine* engine,
                                              shaar_window* window) const {
  for (const auto& state : windows_)
    if (state.engine == engine && state.handle == window) {
      if (!state.closing || !state.pending_closes.empty())
        return false;
      return !std::ranges::any_of(tabs_, [engine, window](const TabEntry& tab) {
        return tab.engine == engine && tab.window == window;
      });
    }
  return false;
}

Browser* BrowserTabRegistryImpl::FindBrowser(shaar_engine* engine,
                                             shaar_window* window) {
  for (const auto& entry : windows_)
    if (entry.engine == engine && entry.handle == window)
      return entry.browser;
  return nullptr;
}

Browser* BrowserTabRegistryImpl::FindBrowserForProfile(
    shaar_engine* engine, shaar_window* window, std::string_view profile_id) {
  WindowState* state = FindWindowState(engine, window);
  if (!state || profile_id.empty() || state->closing)
    return nullptr;
  auto found = state->browsers_by_profile.find(std::string(profile_id));
  return found == state->browsers_by_profile.end() ? nullptr : found->second;
}

bool BrowserTabRegistryImpl::IsSelectedWebContents(
    shaar_engine* engine, shaar_window* window, shaar_tab* tab,
    content::WebContents* contents) {
  WindowState* state = FindWindowState(engine, window);
  Browser* owner = FindBrowserForTab(engine, window, tab);
  return state && contents && owner && state->active_browser == owner &&
         FindWebContents(engine, window, tab) == contents &&
         owner->tab_strip_model()->GetActiveWebContents() == contents;
}

std::optional<SelectedRegularTab> BrowserTabRegistryImpl::FindRegularTab(
    shaar_engine* engine, content::WebContents* contents) const {
  if (!engine || !contents || EngineQuitRequested(engine))
    return std::nullopt;
  for (const auto& tab : tabs_) {
    if (tab.engine != engine || tab.contents != contents || !tab.browser ||
        tab.browser->GetProfile()->IsOffTheRecord())
      continue;
    for (const auto& window : windows_) {
      if (window.engine != engine || window.handle != tab.window ||
          window.closing)
        continue;
      for (const auto& [profile_id, browser] : window.browsers_by_profile) {
        if (browser == tab.browser)
          return SelectedRegularTab{engine, tab.window, tab.handle, profile_id,
                                    window.window_id, tab.id};
      }
    }
  }
  return std::nullopt;
}

std::optional<SelectedRegularTab>
BrowserTabRegistryImpl::FindSelectedRegularTab(
    shaar_engine* engine, content::WebContents* contents) const {
  if (!engine || !contents || EngineQuitRequested(engine))
    return std::nullopt;
  for (const auto& tab : tabs_) {
    if (tab.engine != engine || tab.contents != contents || !tab.browser ||
        tab.browser->GetProfile()->IsOffTheRecord())
      continue;
    for (const auto& window : windows_) {
      if (window.engine != engine || window.handle != tab.window ||
          window.closing || window.active_browser != tab.browser ||
          tab.browser->tab_strip_model()->GetActiveWebContents() != contents)
        continue;
      for (const auto& [profile_id, browser] : window.browsers_by_profile) {
        if (browser == tab.browser)
          return SelectedRegularTab{engine, tab.window, tab.handle, profile_id,
                                    window.window_id, tab.id};
      }
    }
  }
  return std::nullopt;
}

std::optional<SelectedRegularTab>
BrowserTabRegistryImpl::FindRegularTabForBrowser(
    Browser* browser, content::WebContents* contents) const {
  if (!browser || !contents)
    return std::nullopt;
  for (const auto& tab : tabs_) {
    if (tab.browser != browser || tab.contents != contents)
      continue;
    for (const auto& window : windows_) {
      if (window.engine != tab.engine || window.handle != tab.window ||
          window.closing || window.active_browser != browser)
        continue;
      for (const auto& [profile_id, registered_browser] :
           window.browsers_by_profile) {
        if (registered_browser == browser)
          return SelectedRegularTab{tab.engine, tab.window, tab.handle,
                                    profile_id, window.window_id, tab.id};
      }
    }
  }
  return std::nullopt;
}

content::WebContents* BrowserTabRegistryImpl::FindWebContents(
    shaar_engine* engine,
    shaar_window* window,
    shaar_tab* tab) {
  for (const auto& entry : tabs_)
    if (entry.engine == engine && entry.window == window &&
        entry.handle == tab)
      return entry.contents;
  return nullptr;
}

content::WebContents* BrowserTabRegistryImpl::FindWebContentsByID(
    shaar_engine* engine,
    shaar_window* window,
    std::string_view id) {
  for (const auto& entry : tabs_)
    if (entry.engine == engine && entry.window == window && entry.id == id)
      return entry.contents;
  return nullptr;
}

content::WebContents* BrowserTabRegistryImpl::FindWebContentsByID(
    shaar_engine* engine,
    std::string_view id) {
  for (const auto& entry : tabs_)
    if (entry.engine == engine && entry.id == id)
      return entry.contents;
  return nullptr;
}

std::string_view BrowserTabRegistryImpl::TabIDForContents(
    content::WebContents* contents) const {
  if (!contents)
    return {};
  for (const auto& entry : tabs_)
    if (entry.contents == contents)
      return entry.id;
  return {};
}

std::string_view BrowserTabRegistryImpl::TabID(shaar_engine* engine,
                                               shaar_window* window,
                                               shaar_tab* tab) {
  for (const auto& entry : tabs_)
    if (entry.engine == engine && entry.window == window &&
        entry.handle == tab)
      return entry.id;
  return {};
}

// BEGIN find
std::string_view BrowserTabRegistryImpl::WindowID(shaar_engine* engine,
                                                  shaar_window* window) {
  for (const auto& entry : windows_)
    if (entry.engine == engine && entry.handle == window)
      return entry.window_id;
  return {};
}

void BrowserTabRegistryImpl::BindWindowID(shaar_engine* engine,
                                          shaar_window* window,
                                          std::string window_id) {
  if (!engine || !window || window_id.empty())
    return;
  for (auto& entry : windows_) {
    if (entry.engine == engine && entry.handle == window) {
      entry.window_id = std::move(window_id);
      return;
    }
  }
}

void BrowserTabRegistryImpl::OnWindowOpened(shaar_engine* engine,
                                            shaar_window* window,
                                            Browser* browser,
                                            std::string window_id,
                                            std::string_view profile_id) {
  BindWindow(engine, window, browser);
  BindWindowID(engine, window, std::move(window_id));
  EnsureWindowState(engine, window, browser, profile_id);
}
// END find

void BrowserTabRegistryImpl::GetTabs(
    shaar_engine* engine,
    shaar_window* window,
    std::unordered_map<std::string, content::WebContents*>* tabs) {
  if (!tabs)
    return;
  tabs->clear();
  for (const auto& entry : tabs_)
    if (entry.engine == engine && entry.window == window)
      tabs->emplace(entry.id, entry.contents);
}

Browser* BrowserTabRegistryImpl::FindBrowserForTab(
    shaar_engine* engine, shaar_window* window, shaar_tab* tab) const {
  for (const auto& entry : tabs_)
    if (entry.engine == engine && entry.window == window &&
        entry.handle == tab)
      return entry.browser;
  return nullptr;
}

void BrowserTabRegistryImpl::GetTabsForBrowser(
    shaar_engine* engine, shaar_window* window, Browser* browser,
    std::unordered_map<std::string, content::WebContents*>* tabs) const {
  if (!tabs)
    return;
  tabs->clear();
  for (const auto& entry : tabs_)
    if (entry.engine == engine && entry.window == window &&
        entry.browser == browser && entry.contents)
      tabs->emplace(entry.id, entry.contents);
}

bool BrowserTabRegistryImpl::BindWindow(shaar_engine* engine,
                                        shaar_window* window,
                                        Browser* browser) {
  if (!engine || !window || !browser || retired_browsers_.contains(browser))
    return false;
  for (auto& entry : windows_) {
    if (entry.engine == engine && entry.handle == window) {
      entry.browser = browser;
      if (!entry.active_browser)
        entry.active_browser = browser;
      return true;
    }
  }
  windows_.push_back({engine, window, browser, {}, browser, {}, {}});
  return true;
}

BrowserTabRegistryImpl::WindowState* BrowserTabRegistryImpl::EnsureWindowState(
    shaar_engine* engine,
    shaar_window* window,
    Browser* browser,
    std::string_view profile_id) {
  if (browser && retired_browsers_.contains(browser))
    return nullptr;
  BindWindow(engine, window, browser);
  for (auto& entry : windows_) {
    if (entry.engine == engine && entry.handle == window) {
      if (!profile_id.empty()) {
        entry.browsers_by_profile.emplace(std::string(profile_id), browser);
        if (entry.active_profile_id.empty())
          entry.active_profile_id = profile_id;
      }
      return &entry;
    }
  }
  return nullptr;
}

void BrowserTabRegistryImpl::BindTab(shaar_engine* engine,
                                     shaar_window* window,
                                     shaar_tab* tab,
                                     std::string id,
                                     Browser* browser,
                                     content::WebContents* contents) {
  if (!engine || !window || !tab || id.empty() || !browser || !contents)
    return;
  for (auto& entry : tabs_) {
    if (entry.engine == engine && entry.window == window &&
        entry.handle == tab) {
      entry.id = std::move(id);
      entry.browser = browser;
      entry.contents = contents;
      return;
    }
  }
  tabs_.push_back({engine, window, tab, std::move(id), browser, contents});
}

void BrowserTabRegistryImpl::UnbindWindow(shaar_engine* engine,
                                          shaar_window* window) {
  std::erase_if(tabs_, [engine, window](const TabEntry& entry) {
    return entry.engine == engine && entry.window == window;
  });
  std::erase_if(windows_, [engine, window](const WindowState& entry) {
    return entry.engine == engine && entry.handle == window;
  });
  ReleasePageHost(window);
}

shaar_engine* BrowserTabRegistryImpl::FindWindowOwner(
    shaar_window* window) const {
  for (const auto& entry : windows_)
    if (entry.handle == window)
      return entry.engine;
  return nullptr;
}

shaar_window* BrowserTabRegistryImpl::FindTabWindow(shaar_tab* tab) const {
  for (const auto& entry : tabs_)
    if (entry.handle == tab)
      return entry.window;
  return nullptr;
}

bool ValidatePlacement(const std::vector<std::string>& requested_ids,
                       const std::vector<std::string>& current_ids,
                       const std::vector<std::string>& pinned_ids) {
  const std::unordered_set<std::string> current(current_ids.begin(),
                                                 current_ids.end());
  const std::unordered_set<std::string> requested(requested_ids.begin(),
                                                   requested_ids.end());
  const std::unordered_set<std::string> pinned(pinned_ids.begin(),
                                                pinned_ids.end());
  if (current.size() != current_ids.size() ||
      requested.size() != requested_ids.size() ||
      pinned.size() != pinned_ids.size() || requested != current)
    return false;
  bool encountered_unpinned = false;
  for (const auto& id : requested_ids) {
    if (pinned.contains(id)) {
      if (encountered_unpinned)
        return false;
    } else {
      encountered_unpinned = true;
    }
  }
  return std::all_of(pinned.begin(), pinned.end(),
                     [&current](const auto& id) { return current.contains(id); });
}

bool ApplyPlacement(TabStripModel* model,
                    const std::vector<std::string>& requested_ids,
                    const std::unordered_map<std::string,
                                             content::WebContents*>& current_tabs,
                    const std::vector<std::string>& pinned_ids) {
  std::vector<std::string> current_ids;
  current_ids.reserve(current_tabs.size());
  for (const auto& [id, contents] : current_tabs) {
    if (id.empty() || !contents)
      return false;
    current_ids.push_back(id);
  }
  if (!model || !ValidatePlacement(requested_ids, current_ids, pinned_ids) ||
      model->count() != static_cast<int>(current_tabs.size()))
    return false;

  // Pin state changes can relocate a tab. Apply them before resolving indices,
  // then locate each requested tab against the live model for each move.
  std::unordered_set<content::WebContents*> unique_contents;
  for (const auto& [id, contents] : current_tabs) {
    if (!unique_contents.insert(contents).second ||
        model->GetIndexOfWebContents(contents) < 0)
      return false;
  }
  const std::unordered_set<std::string> pinned(pinned_ids.begin(),
                                                pinned_ids.end());
  for (const auto& [id, contents] : current_tabs) {
    const int live_index = model->GetIndexOfWebContents(contents);
    if (live_index < 0 || model->IsTabPinned(live_index) == pinned.contains(id))
      continue;
    model->SetTabPinned(live_index, pinned.contains(id));
  }
  for (size_t target = 0; target < requested_ids.size(); ++target) {
    auto* contents = current_tabs.at(requested_ids[target]);
    const int from = model->GetIndexOfWebContents(contents);
    if (from >= 0 && from != static_cast<int>(target))
      model->MoveWebContentsAt(from, static_cast<int>(target), false);
  }
  return true;
}

}  // namespace shaar::windows_tabs
