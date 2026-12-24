// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#ifndef CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_WINDOWS_TABS_H_
#define CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_WINDOWS_TABS_H_

#include <cstddef>
#include <optional>
#include <memory>
#include <string>
#include <string_view>
#include <unordered_map>
#include <unordered_set>
#include <vector>

#include "base/files/file_path.h"
#include "chrome/browser/shaar/engine/shaar_engine_context.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/ui/browser_window/public/browser_window_interface.h"
#include "content/public/browser/save_page_type.h"
#include "third_party/blink/public/mojom/window_features/window_features.mojom-forward.h"
#include "ui/base/window_open_disposition.h"

class TabStripModel;
class Browser;
class BrowserWindowInterface;
class GURL;
class Profile;
namespace content {
class RenderWidgetHost;
class WebContents;
}
struct TabStripSelectionChange;

namespace shaar::windows_tabs {

// Save Page As. macOS PATH_MAX less the terminator.
inline constexpr size_t kMaxSavePagePathBytes = 1023;
// Chromium's save type for an ABI format; nothing for a value the ABI does
// not define.
std::optional<content::SavePageType> ToSavePageType(
    shaar_save_page_format format);
// The path if it is non-empty, at most kMaxSavePagePathBytes, UTF-8 without
// NUL, absolute, free of `..` and not a directory path; otherwise nothing.
std::optional<base::FilePath> ValidSavePagePath(shaar_bytes path);

// The bounds of a page's popup request. Nothing without both a width and a
// height, which Chromium reads as "use the default size".
std::optional<RequestedWindowBounds> PopupBounds(
    WindowOpenDisposition disposition,
    const blink::mojom::WindowFeatures& features);

// Document Picture-in-Picture is not a tab. Chromium's own floating window
// takes it, for regular and private openers alike.
bool IsTabDisposition(WindowOpenDisposition disposition);

// The app keeps Chromium's tabbed and web app windows off the screen, so a page
// in one is only seen through a Shaar window. Chromium's other windows, such as
// an extension's sign-in popup and undocked developer tools, do appear.
bool IsKeptOffScreen(BrowserWindowInterface::Type type);

// Web addresses (http, https, http/https-origin blob:, about:blank, or initial
// empty URL) may be adopted as private tabs; local file, data, and other
// non-web schemes are closed.
bool IsAllowedPrivateAdoptionURL(const GURL& url);

// The website whose source `contents` shows after the command View Page Source,
// and an empty address for every other page.
GURL WebsiteOfSourcePage(content::WebContents& contents);

enum class TabAdoptionAction {
  kAdoptForeground,
  kAdoptBackground,
  kCloseImmediately,
  kLeaveToChromium,
};

// Decides how AdoptPageWebContents handles a page-created WebContents.
// Chromium's PopupBlockerTabHelper enforces popup blocking before
// AddNewContents, so pages reaching this point are adopted regardless of
// `user_gesture`.
TabAdoptionAction DecidePageAdoptionAction(shaar_window_kind kind,
                                           WindowOpenDisposition disposition,
                                           bool user_gesture,
                                           const GURL& target_url,
                                           const GURL& visible_url,
                                           bool has_destination_browser,
                                           bool has_event_callback);

// Decides how AdoptEngineCreatedTab handles a WebContents inserted into a
// managed Browser's TabStripModel.
TabAdoptionAction DecideEngineCreatedTabAction(
    std::optional<shaar_window_kind> kind,
    const GURL& visible_url,
    const GURL& pending_url,
    bool has_opener,
    bool is_active_contents,
    bool has_event_callback);

// True when a regular window can adopt an engine-created tab (either via a live
// opener tab or via a known profile mapped to the Browser in an empty window).
bool CanAdoptRegularEngineCreatedTab(bool has_opener, bool has_known_profile);

// True when the TabStripModel has no remaining WebContents besides `destroying`.
bool TabStripWillBeEmptyAfterDestroy(const TabStripModel* model,
                                     const content::WebContents* destroying);

// Numeric-only snapshot of off-the-record browser runtime counts.
struct PrivateRuntimeAuditSnapshot {
  bool has_primary_otr = false;
  int otr_profile_count = 0;
  int otr_browser_count = 0;
  int otr_tab_strip_web_contents_count = 0;
  int otr_web_contents_count = 0;
  int otr_render_process_host_count = 0;
  int otr_live_renderer_process_count = 0;
};

std::string FormatPrivateRuntimeAuditJSON(
    const PrivateRuntimeAuditSnapshot& snapshot);

bool AdoptPageWebContents(content::WebContents* source,
                          std::unique_ptr<content::WebContents>* contents,
                          const GURL& target_url,
                          WindowOpenDisposition disposition,
                          const blink::mojom::WindowFeatures& window_features,
                          bool user_gesture);

// Maximum number of external dropped file paths accepted per unhandled drop,
// matching `IncomingFileOpenPolicy.maximumFiles`.
inline constexpr size_t kMaxUnhandledFileDropCount = 64;

// Classification for local file link opens (OpenURLFromTab / AddNewContents).
enum class LocalFileLinkDecision {
  kNotApplicable,
  kAllowInCurrentTab,
  kRouteToAppForeground,
  kRouteToAppBackground,
  kBlock,
};

LocalFileLinkDecision ClassifyLocalFileLinkOpen(
    bool is_regular_non_otr,
    const GURL& source_committed_url,
    const GURL& target_url,
    WindowOpenDisposition disposition,
    GURL* normalized_target_url = nullptr);

// Single-use, widget-bound, navigation/close-invalidated browser-side state
// for an in-flight external OS file drop awaiting a renderer reply.
class PendingExternalFileDropGate {
 public:
  PendingExternalFileDropGate();
  PendingExternalFileDropGate(const PendingExternalFileDropGate&) = delete;
  PendingExternalFileDropGate& operator=(const PendingExternalFileDropGate&) =
      delete;
  ~PendingExternalFileDropGate();

  uint64_t Register(const void* target_widget,
                    std::vector<base::FilePath> dropped_files);
  void Invalidate();
  // Invalidates pending state only when a navigation starts in the primary
  // main frame or in the local root frame owning the widget that received the
  // drop; same-process and unrelated subframe navigations leave the pending
  // drop active.
  void OnNavigationStarted(bool is_primary_main_frame,
                           bool navigating_frame_is_local_root,
                           const void* navigating_widget);
  std::optional<std::vector<base::FilePath>> Consume(
      const void* target_widget,
      uint64_t drop_token,
      bool unhandled_file_drop);
  bool HasPending() const { return pending_.has_value(); }

 private:
  struct Entry {
    uint64_t token = 0;
    const void* target_widget = nullptr;
    std::vector<base::FilePath> dropped_files;
  };

  uint64_t next_token_ = 0;
  std::optional<Entry> pending_;
};

// Lexically validates browser-captured OS file paths (capped at
// kMaxUnhandledFileDropCount) without blocking filesystem I/O on the UI thread,
// keeping paths whose file:// URLs pass shaar::navigation::IsAllowedLocalFileURL.
std::vector<std::string> FilterUnhandledExternalFileDropURLs(
    const std::vector<base::FilePath>& dropped_files);

// Serializes the SHAAR_EVENT_TAB payload for unhandled_file_drop, or returns
// std::nullopt when no valid URLs remain.
std::optional<std::string> BuildUnhandledFileDropPayload(
    const std::vector<std::string>& urls,
    bool foreground = true);

// Emits one SHAAR_EVENT_TAB (`kind: "unhandled_file_drop"`) for an unhandled
// external OS file drop on a live regular (non-private, non-OTR) Shaar tab.
void HandleUnhandledExternalFileDrop(
    content::WebContents* web_contents,
    const std::vector<base::FilePath>& dropped_files);

// Handles file: URL requests in BrowserWebContentsDelegate::OpenURLFromTab.
// Returns true when Shaar handled or blocked the request (caller returns
// nullptr), or false to allow an in-tab file: -> file: navigation.
bool HandleFileOpenURLFromTab(content::WebContents* source,
                              const GURL& target_url,
                              WindowOpenDisposition disposition);

// Browser-side lifecycle hooks called via WebContentsDelegate from WebDragDest.
uint64_t RegisterPendingExternalFileDrop(
    content::WebContents* web_contents,
    content::RenderWidgetHost* target_rwh,
    std::vector<base::FilePath> dropped_files);
void CompletePendingExternalFileDrop(content::WebContents* web_contents,
                                     content::RenderWidgetHost* target_rwh,
                                     uint64_t drop_token,
                                     bool unhandled_file_drop);
void CancelPendingExternalFileDrop(content::WebContents* web_contents);

// How a navigation that starts in a private window opens. A request for another
// window opens as a selected tab of the same window. IGNORE_ACTION means that
// the page may not open: the window is closing, or the address has no private
// version.
WindowOpenDisposition DecidePrivateNavigation(bool window_is_open,
                                              const GURL& url,
                                              WindowOpenDisposition disposition);

// Applies DecidePrivateNavigation when `browser` belongs to a private window.
// From a regular window, a link for a private window asks the app for one if
// none is open, and returns IGNORE_ACTION because the app then opens the page.
// Returns `disposition` unchanged in every other case.
WindowOpenDisposition DispositionForNavigation(
    const BrowserWindowInterface* browser,
    const GURL& url,
    WindowOpenDisposition disposition);

// Selecting a regular tab already sends "activated", so the app is asked only
// for a floating document. A private tab has no other event.
bool AsksForPictureInPictureOpener(bool is_private, bool has_floating_document);

// Back to Tab in a Document Picture-in-Picture window activates the opener.
// Chromium can only activate its hidden browser, so the app is asked to bring
// the tab forward. A private tab also asks for a floating video.
void RequestPictureInPictureOpener(content::WebContents* contents);

struct SelectedRegularTab {
  shaar_engine* engine;
  shaar_window* window;
  shaar_tab* tab;
  std::string profile_id;
  std::string window_id;
  std::string tab_id;
};

// The tab that shows a page, in a window of any kind.
struct PageTab {
  shaar_engine* engine = nullptr;
  shaar_window* window = nullptr;
  shaar_tab* tab = nullptr;
  std::string profile_id;
  // Empty in a regular window. Two sessions can share one browser context, so
  // only this ID tells their tabs apart.
  std::string session_id;
  std::string window_id;
  std::string tab_id;
  // The tab that its window shows.
  bool selected = false;
};

// Null without such a tab, while its window closes, and while the engine quits.
std::optional<PageTab> FindTabOfPage(content::WebContents* contents);
// The same lookup that still finds the tab while the engine quits: the quit
// runs every page's beforeunload handler, and the user must be asked.
std::optional<PageTab> FindTabOfLeavingPage(content::WebContents* contents);
// True from the moment the window of the page begins to close. It never opens
// again, so a page that stayed would live on unseen.
bool WindowOfPageIsClosing(content::WebContents* contents);

bool ShouldEmitTabActivation(const TabStripSelectionChange& selection);

// True while the host's own activate-tab operation changes the active tab.
// Activation events raised then are tagged so the host can tell them apart
// from activations a page or extension started.
bool HostActivationInProgress();

class ScopedHostActivation {
 public:
  ScopedHostActivation();
  ScopedHostActivation(const ScopedHostActivation&) = delete;
  ScopedHostActivation& operator=(const ScopedHostActivation&) = delete;
  ~ScopedHostActivation();
};

bool HasHiddenNativeWindow(content::WebContents* contents);
void UpdateDockedDevTools(content::WebContents* inspected,
                          content::WebContents* frontend);
// Routes a DevTools frontend request through the active Shaar-owned tab.
// A missing or ambiguous source is rejected, never shown in Chrome's Browser.
bool RouteDevToolsOpenURL(content::WebContents* source,
                          Profile* profile,
                          const GURL& url);

class BrowserTabRegistryImpl final : public shaar::BrowserTabRegistry {
 public:
  struct WindowState {
    shaar_engine* engine;
    shaar_window* handle;
    Browser* browser;
    // BEGIN find
    std::string window_id;
    // END find
    Browser* active_browser = nullptr;
    std::string active_profile_id;
    std::unordered_map<std::string, Browser*> browsers_by_profile;
    bool closing = false;
    std::unordered_set<Browser*> pending_closes;
    std::unordered_set<Browser*> draining_browsers;
  };
  Browser* FindBrowser(shaar_engine*, shaar_window*) override;
  Browser* FindBrowserForProfile(shaar_engine*, shaar_window*,
                                 std::string_view profile_id);
  bool IsSelectedWebContents(shaar_engine*, shaar_window*, shaar_tab*,
                             content::WebContents*) override;
  // Null while an engine quit runs, so no new prompt starts during it.
  std::optional<SelectedRegularTab> FindRegularTab(
      shaar_engine*, content::WebContents*) const;
  std::optional<SelectedRegularTab> FindSelectedRegularTab(
      shaar_engine*, content::WebContents*) const;
  std::optional<SelectedRegularTab> FindRegularTabForBrowser(
      Browser*, content::WebContents*) const;
  content::WebContents* FindWebContents(shaar_engine*, shaar_window*,
                                         shaar_tab*) override;
  content::WebContents* FindWebContentsByID(shaar_engine*, shaar_window*,
                                             std::string_view) override;
  content::WebContents* FindWebContentsByID(shaar_engine*, std::string_view);
  std::string_view TabID(shaar_engine*, shaar_window*, shaar_tab*) override;
  // The ID of the tab that shows `contents`, in any window. Empty if none does.
  std::string_view TabIDForContents(content::WebContents* contents) const;
  // BEGIN find
  std::string_view WindowID(shaar_engine*, shaar_window*) override;
  // Native window-open path: bind the reserved ABI handle to its public ID.
  void OnWindowOpened(shaar_engine*, shaar_window*, Browser*,
                      std::string window_id, std::string_view profile_id);
  void BindWindowID(shaar_engine*, shaar_window*, std::string window_id);
  // END find
  void GetTabs(shaar_engine*, shaar_window*,
               std::unordered_map<std::string, content::WebContents*>*) override;
  Browser* FindBrowserForTab(shaar_engine*, shaar_window*, shaar_tab*) const;
  void GetTabsForBrowser(
      shaar_engine*, shaar_window*, Browser*,
      std::unordered_map<std::string, content::WebContents*>*) const;
  // False when `browser` is null or was already retired while closing.
  bool BindWindow(shaar_engine*, shaar_window*, Browser*);
  bool ReserveWindow(shaar_engine*, shaar_window*, std::string id);
  bool ReserveTab(shaar_engine*, shaar_window*, shaar_tab*, std::string id);
  void UnbindTab(shaar_engine*, shaar_window*, shaar_tab*);
  void UnbindBrowser(shaar_engine*, shaar_window*, Browser*);
  void CompleteBrowserClose(shaar_engine*, shaar_window*, Browser*);
  // Drops every window's active reference while waiting for OnBrowserClosed.
  // Pointer identity only: safe after free.
  void RetireClosingBrowser(Browser*);
  bool BrowserHasBoundTabs(Browser*) const;
  // True while any window shows, or is still closing, `browser`.
  bool OwnsBrowser(Browser*) const;
  bool HasBoundTabForBrowser(Browser*, content::WebContents*) const;
  bool ShouldRetireBrowserOnTabDestroy(Browser*, bool tab_strip_empty) const;
  bool IsClosingBrowser(Browser*) const;
  // Retires a still-live cached Browser once unload has started. The first
  // call must happen while the object is alive; later calls only compare.
  bool ReleaseIfClosing(Browser*);
  // Called only for a freshly allocated live Browser. Allocators may reuse
  // the address of a Browser that was retired during close.
  void MarkBrowserCreated(Browser*);
  void WatchBrowserClose(Browser*);
  bool BeginWindowClose(shaar_engine*, shaar_window*);
  void BeginEngineQuit(shaar_engine*);
  void CancelEngineQuit(shaar_engine*);
  bool EngineQuitRequested(shaar_engine*) const;
  bool WindowCloseReady(shaar_engine*, shaar_window*) const;
  WindowState* FindWindowState(shaar_engine*, shaar_window*);
  bool HasTabID(shaar_engine*, shaar_window*, std::string_view) const;
  WindowState* EnsureWindowState(shaar_engine*, shaar_window*, Browser*,
                                 std::string_view profile_id);
  void BindTab(shaar_engine*, shaar_window*, shaar_tab*, std::string id,
               Browser*, content::WebContents*);
  void UnbindWindow(shaar_engine*, shaar_window*);
  shaar_engine* FindWindowOwner(shaar_window*) const;
  shaar_window* FindTabWindow(shaar_tab*) const;

 private:
  void DetachBrowserBindings(WindowState* state, Browser* browser);
  struct TabEntry {
    shaar_engine* engine;
    shaar_window* window;
    shaar_tab* handle;
    std::string id;
    Browser* browser;
    content::WebContents* contents;
  };
  std::vector<WindowState> windows_;
  std::vector<TabEntry> tabs_;
  std::unordered_set<shaar_engine*> quitting_engines_;
  // Addresses stay retired so a freed Browser cannot be stored again.
  std::unordered_set<Browser*> retired_browsers_;
};

BrowserTabRegistryImpl& Registry();
shaar_error_code ValidateSelectedTabScope(shaar_engine* engine,
                                         shaar_scope scope,
                                         shaar_window* window,
                                         shaar_tab* tab,
                                         content::WebContents* contents);
void StopObservingLifecycle();
// Ends the sessions of closed windows. False, with nothing done, while Chromium
// has not deleted the browser of such a window yet, because the profile of the
// session owns that browser.
bool EndSessionsOfClosedWindows();

// Validates a complete caller order against the IDs currently bound to this
// strip. The caller must perform this check before mutating Chromium state.
bool ValidatePlacement(const std::vector<std::string>& requested_ids,
                       const std::vector<std::string>& current_ids,
                       const std::vector<std::string>& pinned_ids);

// Applies a previously validated complete order using the Chromium 155
// TabStripModel API. Tab IDs are caller-owned identities, never Chromium IDs.
bool ApplyPlacement(TabStripModel* model,
                    const std::vector<std::string>& requested_ids,
                    const std::unordered_map<std::string,
                                             content::WebContents*>& current_tabs,
                    const std::vector<std::string>& pinned_ids);

// Test hooks for verifying lifecycle cleanup re-entrancy without real windows.
void SetWindowProfileIDForTesting(shaar_window* window, std::string profile_id);
void FinalizeWindowForTesting(shaar_window* window);
uint64_t RegisterTabForTesting(shaar_engine* engine,
                               shaar_window* window,
                               std::string profile_id,
                               std::string tab_id,
                               content::WebContents* contents = nullptr);
// What the end of a page does at once. CleanupTab follows in a posted task.
void EndPageForTesting(uint64_t serial);
void CleanupTabForTesting(uint64_t serial);
// A private window without a real browser. `browser` is only compared.
shaar_window* AddPrivateWindowForTesting(shaar_engine* engine,
                                         shaar_private_session* session,
                                         std::string window_id,
                                         BrowserWindowInterface* browser);
void ReportBrowserClosedForTesting(BrowserWindowInterface* browser);

}  // namespace shaar::windows_tabs

#endif  // CHROME_BROWSER_SHAAR_WINDOWS_TABS_SHAAR_WINDOWS_TABS_H_
