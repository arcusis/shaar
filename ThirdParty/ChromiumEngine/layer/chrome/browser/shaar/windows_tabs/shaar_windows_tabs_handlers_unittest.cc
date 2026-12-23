// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/navigation/shaar_local_file_url.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs_handlers.h"
#include "chrome/browser/shaar/windows_tabs/shaar_windows_tabs.h"
#include "chrome/browser/shaar/engine/shaar_event_bridge.h"
#include "chrome/browser/ui/tabs/tab_strip_model_observer.h"

#include <cstddef>
#include <functional>
#include <optional>
#include <string>
#include <string_view>
#include <memory>
#include <unordered_map>
#include <vector>

#include "base/files/file_path.h"
#include "base/json/json_reader.h"
#include "content/public/browser/save_page_type.h"
#include "testing/gtest/include/gtest/gtest.h"
#include "third_party/blink/public/mojom/window_features/window_features.mojom.h"
#include "ui/gfx/geometry/rect.h"
#include "url/gurl.h"

namespace shaar::windows_tabs {
namespace {

struct CapturedWindowRequest {
  shaar_request_id request_id = 0;
  shaar_window* window = nullptr;
  bool accepted = false;
  bool called = false;
};

struct CapturedTabActivation {
  shaar_request_id request_id = 0;
  shaar_window* window = nullptr;
  shaar_tab* tab = nullptr;
  bool accepted = false;
  bool called = false;
};

using EngineHandle = std::unique_ptr<shaar_engine, decltype(&shaar_engine_release)>;

EngineHandle MakeEngineHandle() {
  static constexpr char kDataRoot[] = ".";
  shaar_config config = {};
  config.size = sizeof(config);
  config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
  config.requested_minor = SHAAR_ENGINE_ABI_MINOR;
  config.data_root = {kDataRoot, sizeof(kDataRoot) - 1};
  config.on_event = [](void*, const shaar_event*) {};
  shaar_engine* engine = nullptr;
  shaar_error error = {.size = sizeof(shaar_error)};
  EXPECT_EQ(shaar_engine_create(&config, &engine, &error), SHAAR_OK);
  return EngineHandle(engine, shaar_engine_release);
}

shaar_error_code CaptureWindowRequest(void* context,
                                      shaar_request_id request_id,
                                      const shaar_scope* scope,
                                      shaar_window* window,
                                      bool accepted) {
  auto* captured = static_cast<CapturedWindowRequest*>(context);
  if (!scope || !scope->profile || scope->private_session)
    return SHAAR_WRONG_PROFILE;
  captured->request_id = request_id;
  captured->window = window;
  captured->accepted = accepted;
  captured->called = true;
  return SHAAR_OK;
}

shaar_error_code CaptureTabActivation(void* context,
                                      shaar_request_id request_id,
                                      const shaar_scope* scope,
                                      shaar_window* window,
                                      shaar_tab* tab,
                                      bool accepted) {
  auto* captured = static_cast<CapturedTabActivation*>(context);
  if (!scope || !scope->private_session || scope->profile)
    return SHAAR_WRONG_SESSION;
  captured->request_id = request_id;
  captured->window = window;
  captured->tab = tab;
  captured->accepted = accepted;
  captured->called = true;
  return SHAAR_OK;
}

TEST(ShaarWindowsTabsHandlersTest, PlacementRequiresExactUniqueMembership) {
  EXPECT_TRUE(ValidatePlacement({"a", "b", "c"}, {"c", "b", "a"},
                                {"a", "b"}));
  EXPECT_FALSE(ValidatePlacement({"a", "a"}, {"a", "b"}, {}));
  EXPECT_FALSE(ValidatePlacement({"a", "c"}, {"a", "b"}, {}));
}

TEST(ShaarWindowsTabsHandlersTest, PinnedTabsMustBeAnOrderedPrefix) {
  EXPECT_TRUE(ValidatePlacement({"a", "b", "c"}, {"a", "b", "c"},
                                {"a", "b"}));
  EXPECT_FALSE(ValidatePlacement({"a", "b", "c"}, {"a", "b", "c"},
                                 {"b"}));
  EXPECT_FALSE(ValidatePlacement({"a", "b"}, {"a", "b"}, {"outside"}));
}

TEST(ShaarWindowsTabsHandlersTest, WindowRegistryResolvesBrowserByProfile) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* alpha = reinterpret_cast<Browser*>(3);
  auto* beta = reinterpret_cast<Browser*>(4);
  ASSERT_TRUE(registry.ReserveWindow(engine, window, "native-window"));
  ASSERT_NE(registry.EnsureWindowState(engine, window, alpha, "alpha"), nullptr);
  ASSERT_NE(registry.EnsureWindowState(engine, window, beta, "beta"), nullptr);

  EXPECT_EQ(registry.FindBrowserForProfile(engine, window, "alpha"), alpha);
  EXPECT_EQ(registry.FindBrowserForProfile(engine, window, "beta"), beta);
  EXPECT_EQ(registry.FindBrowserForProfile(engine, window, "missing"), nullptr);
  EXPECT_EQ(registry.FindBrowserForProfile(
                reinterpret_cast<shaar_engine*>(5), window, "alpha"),
            nullptr);
}

TEST(ShaarWindowsTabsHandlersTest, PlaceHandlerRejectsWrongOperationBeforeMutation) {
  shaar::ModuleCall call = {};
  call.operation = SHAAR_OP_WINDOW_ACTIVATE_TAB;
  shaar_error error = {};
  error.size = sizeof(error);
  EXPECT_EQ(HandleWindowPlaceTabs(&call, &error), SHAAR_INVALID_ARGUMENT);
}

TEST(ShaarWindowsTabsHandlersTest, RegistryResolvesBoundWindowAndTabIDs) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* tab = reinterpret_cast<shaar_tab*>(3);
  auto* browser = reinterpret_cast<Browser*>(4);
  auto* contents = reinterpret_cast<content::WebContents*>(5);
  registry.BindWindow(engine, window, browser);
  auto* state = registry.EnsureWindowState(engine, window, browser, "profile-a");
  registry.BindTab(engine, window, tab, "tab-a", browser, contents);
  ASSERT_NE(state, nullptr);
  EXPECT_EQ(state->active_browser, browser);
  EXPECT_EQ(state->active_profile_id, "profile-a");
  EXPECT_EQ(state->browsers_by_profile.at("profile-a"), browser);
  EXPECT_EQ(registry.FindBrowser(engine, window), browser);
  EXPECT_EQ(registry.FindWebContents(engine, window, tab), contents);
  EXPECT_EQ(registry.FindWebContentsByID(engine, window, "tab-a"), contents);
  EXPECT_EQ(registry.TabID(engine, window, tab), "tab-a");
  EXPECT_EQ(registry.FindWindowOwner(window), engine);
  EXPECT_EQ(registry.FindTabWindow(tab), window);
  std::unordered_map<std::string, content::WebContents*> tabs;
  registry.GetTabs(engine, window, &tabs);
  EXPECT_EQ(tabs.at("tab-a"), contents);
  registry.UnbindWindow(engine, window);
  EXPECT_EQ(registry.FindBrowser(engine, window), nullptr);
  EXPECT_EQ(registry.FindWebContents(engine, window, tab), nullptr);
  EXPECT_EQ(registry.FindWindowOwner(window), nullptr);
  EXPECT_EQ(registry.FindTabWindow(tab), nullptr);
}

TEST(ShaarWindowsTabsHandlersTest,
     RegistryResolvesExtensionActivatedTabToItsShaarIdentity) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* tab = reinterpret_cast<shaar_tab*>(3);
  auto* browser = reinterpret_cast<Browser*>(4);
  auto* contents = reinterpret_cast<content::WebContents*>(5);
  registry.ReserveWindow(engine, window, "window-a");
  registry.EnsureWindowState(engine, window, browser, "profile-a");
  registry.BindTab(engine, window, tab, "tab-a", browser, contents);

  auto identity = registry.FindRegularTabForBrowser(browser, contents);
  ASSERT_TRUE(identity);
  EXPECT_EQ(identity->engine, engine);
  EXPECT_EQ(identity->profile_id, "profile-a");
  EXPECT_EQ(identity->window_id, "window-a");
  EXPECT_EQ(identity->tab_id, "tab-a");
  EXPECT_FALSE(registry.FindRegularTabForBrowser(
      reinterpret_cast<Browser*>(6), contents));
}

TEST(ShaarWindowsTabsHandlersTest,
     TabActivationIgnoresFallbackSelectionAfterTabRemoval) {
  TabStripSelectionChange selection;
  selection.old_contents = reinterpret_cast<content::WebContents*>(1);
  selection.new_contents = reinterpret_cast<content::WebContents*>(2);
  EXPECT_TRUE(ShouldEmitTabActivation(selection));

  selection.selected_tabs_were_removed = true;
  EXPECT_FALSE(ShouldEmitTabActivation(selection));
}

TEST(ShaarWindowsTabsHandlersTest, ReservedWindowBindsBrowserAndClosesCleanly) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* browser = reinterpret_cast<Browser*>(3);
  ASSERT_TRUE(registry.ReserveWindow(engine, window, "window-a"));
  EXPECT_EQ(registry.FindWindowOwner(window), engine);
  EXPECT_EQ(registry.FindBrowser(engine, window), nullptr);
  EXPECT_EQ(registry.WindowID(engine, window), "window-a");
  EXPECT_FALSE(registry.ReserveWindow(engine, reinterpret_cast<shaar_window*>(4),
                                      "window-a"));
  registry.BindWindow(engine, window, browser);
  EXPECT_EQ(registry.FindBrowser(engine, window), browser);
  registry.UnbindBrowser(engine, window, browser);
  EXPECT_EQ(registry.FindBrowser(engine, window), nullptr);
  EXPECT_EQ(registry.FindWindowOwner(window), engine);
  registry.BindWindow(engine, window, browser);
  registry.UnbindWindow(engine, window);
  EXPECT_EQ(registry.FindWindowOwner(window), nullptr);
}

TEST(ShaarWindowsTabsHandlersTest, OnlyWindowsThatNeverAppearAreClosed) {
  EXPECT_TRUE(IsKeptOffScreen(BrowserWindowInterface::TYPE_NORMAL));
  EXPECT_TRUE(IsKeptOffScreen(BrowserWindowInterface::TYPE_APP));
  for (const auto type : {BrowserWindowInterface::TYPE_POPUP,
                          BrowserWindowInterface::TYPE_APP_POPUP,
                          BrowserWindowInterface::TYPE_DEVTOOLS,
                          BrowserWindowInterface::TYPE_PICTURE_IN_PICTURE}) {
    EXPECT_FALSE(IsKeptOffScreen(type));
  }
}

TEST(ShaarWindowsTabsHandlersTest, WindowOwnsItsBrowsersUntilTheyAreClosed) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* first = reinterpret_cast<Browser*>(3);
  auto* second = reinterpret_cast<Browser*>(4);
  auto* stray = reinterpret_cast<Browser*>(5);
  ASSERT_TRUE(registry.ReserveWindow(engine, window, "window-a"));
  EXPECT_FALSE(registry.OwnsBrowser(nullptr));
  EXPECT_FALSE(registry.OwnsBrowser(first));
  ASSERT_NE(registry.EnsureWindowState(engine, window, first, "profile-a"),
            nullptr);
  ASSERT_NE(registry.EnsureWindowState(engine, window, second, "profile-b"),
            nullptr);
  EXPECT_TRUE(registry.OwnsBrowser(first));
  EXPECT_TRUE(registry.OwnsBrowser(second));
  EXPECT_FALSE(registry.OwnsBrowser(stray));

  ASSERT_TRUE(registry.BeginWindowClose(engine, window));
  registry.UnbindBrowser(engine, window, first);
  EXPECT_FALSE(registry.OwnsBrowser(first));
  EXPECT_TRUE(registry.OwnsBrowser(second));
  registry.CompleteBrowserClose(engine, window, second);
  EXPECT_FALSE(registry.OwnsBrowser(second));
  registry.UnbindWindow(engine, window);
}

TEST(ShaarWindowsTabsHandlersTest, ClosedTabCannotResolveOrReuseItsPublicID) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* tab = reinterpret_cast<shaar_tab*>(3);
  auto* contents = reinterpret_cast<content::WebContents*>(4);
  ASSERT_TRUE(registry.ReserveWindow(engine, window, "window-a"));
  ASSERT_TRUE(registry.ReserveTab(engine, window, tab, "tab-a"));
  EXPECT_FALSE(registry.ReserveTab(engine, window,
                                   reinterpret_cast<shaar_tab*>(5), "tab-a"));
  registry.BindTab(engine, window, tab, "tab-a",
                   reinterpret_cast<Browser*>(9), contents);
  EXPECT_EQ(registry.FindWebContents(engine, window, tab), contents);
  registry.UnbindTab(engine, window, tab);
  EXPECT_EQ(registry.FindTabWindow(tab), nullptr);
  EXPECT_EQ(registry.FindWebContentsByID(engine, window, "tab-a"), nullptr);
  EXPECT_TRUE(registry.ReserveTab(engine, window,
                                  reinterpret_cast<shaar_tab*>(5), "tab-a"));
  registry.UnbindWindow(engine, window);
}

TEST(ShaarWindowsTabsHandlersTest, ProfileTabsStayBoundToTheirOwnBrowser) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* browser_a = reinterpret_cast<Browser*>(3);
  auto* browser_b = reinterpret_cast<Browser*>(4);
  auto* tab_a = reinterpret_cast<shaar_tab*>(5);
  auto* tab_b = reinterpret_cast<shaar_tab*>(6);
  auto* contents_a = reinterpret_cast<content::WebContents*>(7);
  auto* contents_b = reinterpret_cast<content::WebContents*>(8);
  ASSERT_TRUE(registry.ReserveWindow(engine, window, "window-a"));
  registry.EnsureWindowState(engine, window, browser_a, "profile-a");
  registry.EnsureWindowState(engine, window, browser_b, "profile-b");
  ASSERT_TRUE(registry.ReserveTab(engine, window, tab_a, "tab-a"));
  ASSERT_TRUE(registry.ReserveTab(engine, window, tab_b, "tab-b"));
  registry.BindTab(engine, window, tab_a, "tab-a", browser_a, contents_a);
  registry.BindTab(engine, window, tab_b, "tab-b", browser_b, contents_b);
  EXPECT_EQ(registry.FindBrowserForTab(engine, window, tab_a), browser_a);
  EXPECT_EQ(registry.FindBrowserForTab(engine, window, tab_b), browser_b);
  std::unordered_map<std::string, content::WebContents*> tabs;
  registry.GetTabsForBrowser(engine, window, browser_a, &tabs);
  EXPECT_EQ(tabs.size(), 1u);
  EXPECT_EQ(tabs.at("tab-a"), contents_a);
  registry.UnbindWindow(engine, window);
}

TEST(ShaarWindowsTabsHandlersTest, LastTabCloseDropsBrowserSoReopenBindsAFreshOne) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* closing = reinterpret_cast<Browser*>(3);
  auto* fresh = reinterpret_cast<Browser*>(4);
  auto* other = reinterpret_cast<Browser*>(5);
  auto* tab = reinterpret_cast<shaar_tab*>(6);
  auto* other_tab = reinterpret_cast<shaar_tab*>(7);
  auto* contents = reinterpret_cast<content::WebContents*>(8);
  auto* other_contents = reinterpret_cast<content::WebContents*>(9);
  ASSERT_TRUE(registry.ReserveWindow(engine, window, "window-a"));
  ASSERT_NE(registry.EnsureWindowState(engine, window, closing, "profile-a"),
            nullptr);
  ASSERT_NE(registry.EnsureWindowState(engine, window, other, "profile-b"),
            nullptr);
  ASSERT_TRUE(registry.ReserveTab(engine, window, tab, "tab-a"));
  ASSERT_TRUE(registry.ReserveTab(engine, window, other_tab, "tab-b"));
  registry.BindTab(engine, window, tab, "tab-a", closing, contents);
  registry.BindTab(engine, window, other_tab, "tab-b", other, other_contents);

  registry.UnbindTab(engine, window, tab);
  EXPECT_FALSE(registry.BrowserHasBoundTabs(closing));
  EXPECT_TRUE(registry.BrowserHasBoundTabs(other));
  registry.RetireClosingBrowser(closing);

  auto* state = registry.FindWindowState(engine, window);
  ASSERT_NE(state, nullptr);
  EXPECT_TRUE(registry.IsClosingBrowser(closing));
  EXPECT_FALSE(registry.IsClosingBrowser(other));
  EXPECT_EQ(state->browsers_by_profile.find("profile-a"),
            state->browsers_by_profile.end());
  EXPECT_EQ(state->browsers_by_profile.at("profile-b"), other);
  EXPECT_NE(registry.FindBrowser(engine, window), closing);
  EXPECT_EQ(registry.FindBrowserForTab(engine, window, other_tab), other);

  EXPECT_EQ(registry.EnsureWindowState(engine, window, closing, "profile-a"),
            nullptr);
  EXPECT_EQ(state->browsers_by_profile.find("profile-a"),
            state->browsers_by_profile.end());
  EXPECT_FALSE(registry.BindWindow(engine, window, closing));

  auto* rebound =
      registry.EnsureWindowState(engine, window, fresh, "profile-a");
  ASSERT_NE(rebound, nullptr);
  EXPECT_EQ(rebound->browsers_by_profile.at("profile-a"), fresh);
  EXPECT_EQ(rebound->browsers_by_profile.at("profile-b"), other);
  EXPECT_NE(registry.FindBrowser(engine, window), closing);
  EXPECT_EQ(registry.EnsureWindowState(engine, window, closing, "profile-a"),
            nullptr);
  EXPECT_EQ(rebound->browsers_by_profile.at("profile-a"), fresh);

  // A later allocation may reuse the retired address. Clear that pointer
  // identity before associating the new live Browser.
  registry.MarkBrowserCreated(closing);
  auto* reused =
      registry.EnsureWindowState(engine, window, closing, "profile-c");
  ASSERT_NE(reused, nullptr);
  EXPECT_EQ(reused->browsers_by_profile.at("profile-c"), closing);
  registry.UnbindWindow(engine, window);
}

TEST(ShaarWindowsTabsHandlersTest, WindowCloseWaitsForEveryBrowser) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* first = reinterpret_cast<Browser*>(3);
  auto* second = reinterpret_cast<Browser*>(4);
  ASSERT_TRUE(registry.ReserveWindow(engine, window, "window-a"));
  registry.EnsureWindowState(engine, window, first, "profile-a");
  registry.EnsureWindowState(engine, window, second, "profile-b");
  EXPECT_TRUE(registry.BeginWindowClose(engine, window));
  EXPECT_FALSE(registry.WindowCloseReady(engine, window));
  registry.UnbindBrowser(engine, window, first);
  EXPECT_FALSE(registry.WindowCloseReady(engine, window));
  registry.UnbindBrowser(engine, window, second);
  EXPECT_TRUE(registry.WindowCloseReady(engine, window));
  registry.UnbindWindow(engine, window);
}

TEST(ShaarWindowsTabsHandlersTest, WindowCloseWaitsForLiveTabCleanup) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* browser = reinterpret_cast<Browser*>(3);
  auto* tab = reinterpret_cast<shaar_tab*>(4);
  ASSERT_TRUE(registry.ReserveWindow(engine, window, "private-window"));
  registry.EnsureWindowState(engine, window, browser, "private-profile");
  ASSERT_TRUE(registry.ReserveTab(engine, window, tab, "live-tab"));
  ASSERT_TRUE(registry.BeginWindowClose(engine, window));
  registry.UnbindBrowser(engine, window, browser);
  EXPECT_FALSE(registry.WindowCloseReady(engine, window));
  registry.UnbindTab(engine, window, tab);
  EXPECT_TRUE(registry.WindowCloseReady(engine, window));
  registry.UnbindWindow(engine, window);
}

TEST(ShaarWindowsTabsHandlersTest, MixedProfileWindowsCloseIndependently) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* regular = reinterpret_cast<shaar_window*>(2);
  auto* private_window = reinterpret_cast<shaar_window*>(3);
  auto* regular_browser = reinterpret_cast<Browser*>(4);
  auto* private_browser = reinterpret_cast<Browser*>(5);
  auto* regular_tab = reinterpret_cast<shaar_tab*>(6);
  auto* private_tab = reinterpret_cast<shaar_tab*>(7);
  ASSERT_TRUE(registry.ReserveWindow(engine, regular, "regular-window"));
  ASSERT_TRUE(registry.ReserveWindow(engine, private_window, "private-window"));
  registry.EnsureWindowState(engine, regular, regular_browser, "profile-a");
  registry.EnsureWindowState(engine, private_window, private_browser,
                             "profile-a-private");
  ASSERT_TRUE(registry.ReserveTab(engine, regular, regular_tab, "regular-tab"));
  ASSERT_TRUE(registry.ReserveTab(engine, private_window, private_tab,
                                  "private-tab"));
  ASSERT_TRUE(registry.BeginWindowClose(engine, regular));
  ASSERT_TRUE(registry.BeginWindowClose(engine, private_window));
  registry.UnbindBrowser(engine, regular, regular_browser);
  registry.UnbindTab(engine, regular, regular_tab);
  EXPECT_TRUE(registry.WindowCloseReady(engine, regular));
  EXPECT_FALSE(registry.WindowCloseReady(engine, private_window));
  registry.UnbindBrowser(engine, private_window, private_browser);
  registry.UnbindTab(engine, private_window, private_tab);
  EXPECT_TRUE(registry.WindowCloseReady(engine, private_window));
  registry.UnbindWindow(engine, regular);
  registry.UnbindWindow(engine, private_window);
}

TEST(ShaarWindowsTabsHandlersTest, RegularWindowABIReservesAndClosesHandle) {
  EngineHandle engine_storage = MakeEngineHandle();
  auto* engine = engine_storage.get();
  ASSERT_NE(engine, nullptr);
  static constexpr char kID[] = "window-api";
  shaar_window* window = nullptr;
  shaar_error error = {.size = sizeof(shaar_error)};
  EXPECT_EQ(shaar_window_open(engine, SHAAR_WINDOW_REGULAR, nullptr,
                              {kID, sizeof(kID) - 1}, &window, &error), SHAAR_OK);
  ASSERT_NE(window, nullptr);
  EXPECT_EQ(Registry().FindWindowOwner(window), engine);
  EXPECT_EQ(Registry().WindowID(engine, window), "window-api");
  EXPECT_EQ(shaar_window_close(window, &error), SHAAR_OK);
  EXPECT_EQ(Registry().FindWindowOwner(window), nullptr);
  EXPECT_EQ(shaar_window_close(window, &error), SHAAR_NOT_FOUND);
}

TEST(ShaarWindowsTabsHandlersTest, ClosedWindowHandleCannotNameNewWindow) {
  EngineHandle engine_storage = MakeEngineHandle();
  auto* engine = engine_storage.get();
  ASSERT_NE(engine, nullptr);
  shaar_error error = {.size = sizeof(shaar_error)};
  shaar_window* stale = nullptr;
  static constexpr char kFirst[] = "retired-window";
  static constexpr char kSecond[] = "replacement-window";
  static constexpr char kTab[] = "late-tab";
  ASSERT_EQ(shaar_window_open(engine, SHAAR_WINDOW_REGULAR, nullptr,
                              {kFirst, sizeof(kFirst) - 1}, &stale, &error),
            SHAAR_OK);
  ASSERT_EQ(shaar_window_close(stale, &error), SHAAR_OK);
  shaar_window* replacement = nullptr;
  ASSERT_EQ(shaar_window_open(engine, SHAAR_WINDOW_REGULAR, nullptr,
                              {kSecond, sizeof(kSecond) - 1}, &replacement,
                              &error),
            SHAAR_OK);
  ASSERT_NE(stale, replacement);
  EXPECT_EQ(shaar_window_host_view(stale), nullptr);
  EXPECT_EQ(shaar_window_native_window(stale), nullptr);
  shaar_tab* tab = nullptr;
  shaar_scope scope = {.size = sizeof(shaar_scope)};
  EXPECT_EQ(shaar_tab_open(scope, stale, {kTab, sizeof(kTab) - 1}, {}, 1,
                           &tab, &error),
            SHAAR_NOT_FOUND);
  EXPECT_EQ(tab, nullptr);
  auto* poisoned = reinterpret_cast<shaar_window*>(0xefefefefefeff157ULL);
  EXPECT_EQ(shaar_tab_open(scope, poisoned, {kTab, sizeof(kTab) - 1}, {}, 1,
                           &tab, &error),
            SHAAR_NOT_FOUND);
  EXPECT_EQ(tab, nullptr);
  EXPECT_EQ(shaar_window_close(stale, &error), SHAAR_NOT_FOUND);
  EXPECT_EQ(shaar_window_close(replacement, &error), SHAAR_OK);
}

TEST(ShaarWindowsTabsHandlersTest, ReleasedEngineCannotOpenWindow) {
  EngineHandle engine_storage = MakeEngineHandle();
  shaar_engine* stale = engine_storage.get();
  ASSERT_NE(stale, nullptr);
  engine_storage.reset();
  static constexpr char kID[] = "late-window";
  shaar_window* window = nullptr;
  shaar_error error = {.size = sizeof(shaar_error)};
  EXPECT_EQ(shaar_window_open(stale, SHAAR_WINDOW_REGULAR, nullptr,
                              {kID, sizeof(kID) - 1}, &window, &error),
            SHAAR_NOT_FOUND);
  EXPECT_EQ(window, nullptr);
  EXPECT_EQ(error.code, SHAAR_NOT_FOUND);
}

TEST(ShaarWindowsTabsHandlersTest, DevToolsRouteRejectsUnownedAndUnsafeURLs) {
  auto* profile = reinterpret_cast<Profile*>(1);
  EXPECT_FALSE(RouteDevToolsOpenURL(
      nullptr, profile, GURL("https://example.com/learn-more")));
  EXPECT_FALSE(RouteDevToolsOpenURL(nullptr, profile,
                                   GURL("javascript:alert(1)")));
  EXPECT_FALSE(RouteDevToolsOpenURL(nullptr, profile,
                                   GURL("file:///private/document")));
  EXPECT_FALSE(RouteDevToolsOpenURL(
      nullptr, profile, GURL("devtools://devtools/bundled/other.html")));
  EXPECT_FALSE(RouteDevToolsOpenURL(
      nullptr, profile, GURL("https://example.com/" + std::string(8192, 'a'))));
}

TEST(ShaarWindowsTabsHandlersTest, QuitRejectsLateWindowAndTabOpen) {
  EngineHandle engine_storage = MakeEngineHandle();
  auto* engine = engine_storage.get();
  ASSERT_NE(engine, nullptr);
  static constexpr char kFirst[] = "quit-window";
  static constexpr char kSecond[] = "late-window";
  static constexpr char kTab[] = "late-tab";
  shaar_error error = {.size = sizeof(shaar_error)};
  shaar_window* window = nullptr;
  EXPECT_EQ(shaar_window_open(engine, SHAAR_WINDOW_REGULAR, nullptr,
                              {kFirst, sizeof(kFirst) - 1}, &window, &error),
            SHAAR_OK);
  if (!window)
    return;

  Registry().BeginEngineQuit(engine);
  shaar_window* late_window = nullptr;
  EXPECT_EQ(shaar_window_open(engine, SHAAR_WINDOW_REGULAR, nullptr,
                              {kSecond, sizeof(kSecond) - 1}, &late_window,
                              &error),
            SHAAR_SHUTTING_DOWN);
  EXPECT_EQ(late_window, nullptr);
  shaar_scope scope = {.size = sizeof(shaar_scope),
                       .profile = reinterpret_cast<shaar_profile*>(1)};
  shaar_tab* late_tab = nullptr;
  EXPECT_EQ(shaar_tab_open(scope, window, {kTab, sizeof(kTab) - 1}, {}, 1,
                           &late_tab, &error),
            SHAAR_SHUTTING_DOWN);
  EXPECT_EQ(late_tab, nullptr);

  Registry().CancelEngineQuit(engine);
  EXPECT_EQ(shaar_window_open(engine, SHAAR_WINDOW_REGULAR, nullptr,
                              {kSecond, sizeof(kSecond) - 1}, &late_window,
                              &error),
            SHAAR_OK);
  if (late_window)
    EXPECT_EQ(shaar_window_close(late_window, &error), SHAAR_OK);
  EXPECT_EQ(shaar_window_close(window, &error), SHAAR_OK);
}

// BEGIN find
TEST(ShaarWindowsTabsHandlersTest, WindowOpenBindsPublicIDForScopedEvents) {
  BrowserTabRegistryImpl registry;
  auto* const engine = reinterpret_cast<shaar_engine*>(1);
  auto* const window = reinterpret_cast<shaar_window*>(2);
  auto* const browser = reinterpret_cast<Browser*>(3);

  registry.OnWindowOpened(engine, window, browser, "window-public-id",
                          "profile-a");

  EXPECT_EQ(registry.FindBrowser(engine, window), browser);
  EXPECT_EQ(registry.WindowID(engine, window), "window-public-id");
  EXPECT_EQ(registry.WindowID(engine, reinterpret_cast<shaar_window*>(4)), "");
}
// END find

TEST(ShaarWindowsTabsHandlersTest, RegularProfileBindingIsExplicitAndStable) {
  shaar::ModuleCall call = {};
  Browser* const browser = reinterpret_cast<Browser*>(1);
  std::unordered_map<std::string, Browser*> browsers;
  call.engine = reinterpret_cast<shaar_engine*>(1);
  call.scope.size = sizeof(shaar_scope);
  call.scope.profile = reinterpret_cast<shaar_profile*>(1);
  call.window = reinterpret_cast<shaar_window*>(1);
  call.operation = SHAAR_OP_WINDOW_BIND_PROFILE;
  static constexpr char kArgs[] = R"({"schemaVersion":1,"profileID":"p"})";
  call.args_json = {kArgs, sizeof(kArgs) - 1};
  call.scope_profile_id = "p";
  call.scoped_browser = browser;
  call.browsers_by_profile = &browsers;
  shaar_error error = {};
  error.size = sizeof(error);

  EXPECT_EQ(HandleWindowBindProfile(&call, &error), SHAAR_OK);
  EXPECT_EQ(browsers.at("p"), browser);
  EXPECT_EQ(HandleWindowBindProfile(&call, &error), SHAAR_OK);
  EXPECT_EQ(browsers.size(), 1u);
}

TEST(ShaarWindowsTabsHandlersTest, ProfileBindingRejectsPrivateScope) {
  shaar::ModuleCall call = {};
  call.scope.private_session = reinterpret_cast<shaar_private_session*>(1);
  shaar_error error = {};
  error.size = sizeof(error);
  EXPECT_EQ(HandleWindowBindProfile(&call, &error), SHAAR_WRONG_SESSION);
}

TEST(ShaarWindowsTabsHandlersTest, ProfileBindingRejectsUnexpectedFields) {
  shaar::ModuleCall call = {};
  call.engine = reinterpret_cast<shaar_engine*>(1);
  call.scope.size = sizeof(shaar_scope);
  call.scope.profile = reinterpret_cast<shaar_profile*>(1);
  call.window = reinterpret_cast<shaar_window*>(1);
  call.operation = SHAAR_OP_WINDOW_BIND_PROFILE;
  static constexpr char kArgs[] =
      R"({"schemaVersion":1,"profileID":"p","sessionID":"s"})";
  call.args_json = {kArgs, sizeof(kArgs) - 1};
  call.scope_profile_id = "p";
  call.scoped_browser = reinterpret_cast<Browser*>(1);
  std::unordered_map<std::string, Browser*> browsers;
  call.browsers_by_profile = &browsers;
  shaar_error error = {};
  error.size = sizeof(error);

  EXPECT_EQ(HandleWindowBindProfile(&call, &error), SHAAR_INVALID_ARGUMENT);
  EXPECT_TRUE(browsers.empty());
}

TEST(ShaarWindowsTabsHandlersTest, ProfileBindingRejectsConflictingBrowser) {
  shaar::ModuleCall call = {};
  call.engine = reinterpret_cast<shaar_engine*>(1);
  call.scope.size = sizeof(shaar_scope);
  call.scope.profile = reinterpret_cast<shaar_profile*>(1);
  call.window = reinterpret_cast<shaar_window*>(1);
  call.operation = SHAAR_OP_WINDOW_BIND_PROFILE;
  static constexpr char kArgs[] = R"({"schemaVersion":1,"profileID":"p"})";
  call.args_json = {kArgs, sizeof(kArgs) - 1};
  call.scope_profile_id = "p";
  call.scoped_browser = reinterpret_cast<Browser*>(2);
  std::unordered_map<std::string, Browser*> browsers = {
      {"p", reinterpret_cast<Browser*>(1)}};
  call.browsers_by_profile = &browsers;
  shaar_error error = {};
  error.size = sizeof(error);

  EXPECT_EQ(HandleWindowBindProfile(&call, &error), SHAAR_CONFLICT);
  EXPECT_EQ(browsers.at("p"), reinterpret_cast<Browser*>(1));
}

TEST(ShaarWindowsTabsHandlersTest, ActiveProfileMustAlreadyBeBound) {
  shaar::ModuleCall call = {};
  Browser* const browser = reinterpret_cast<Browser*>(1);
  Browser* active_browser = nullptr;
  std::string active_profile_id;
  std::unordered_map<std::string, Browser*> browsers = {{"p", browser}};
  call.engine = reinterpret_cast<shaar_engine*>(1);
  call.scope.size = sizeof(shaar_scope);
  call.scope.profile = reinterpret_cast<shaar_profile*>(1);
  call.window = reinterpret_cast<shaar_window*>(1);
  call.operation = SHAAR_OP_WINDOW_SET_ACTIVE_PROFILE;
  static constexpr char kArgs[] = R"({"schemaVersion":1,"profileID":"p"})";
  call.args_json = {kArgs, sizeof(kArgs) - 1};
  call.scope_profile_id = "p";
  call.active_browser = &active_browser;
  call.active_profile_id = &active_profile_id;
  call.browsers_by_profile = &browsers;
  shaar_error error = {};
  error.size = sizeof(error);

  EXPECT_EQ(HandleWindowSetActiveProfile(&call, &error), SHAAR_OK);
  EXPECT_EQ(active_browser, browser);
  EXPECT_EQ(active_profile_id, "p");
  static constexpr char kUnknown[] =
      R"({"schemaVersion":1,"profileID":"missing"})";
  call.args_json = {kUnknown, sizeof(kUnknown) - 1};
  EXPECT_EQ(HandleWindowSetActiveProfile(&call, &error), SHAAR_WRONG_PROFILE);
  static constexpr char kWrongScope[] =
      R"({"schemaVersion":1,"profileID":"p"})";
  call.scope_profile_id = "other-profile";
  call.args_json = {kWrongScope, sizeof(kWrongScope) - 1};
  EXPECT_EQ(HandleWindowSetActiveProfile(&call, &error), SHAAR_WRONG_PROFILE);
}

TEST(ShaarWindowsTabsHandlersTest, WindowRequestResolutionUsesLifecycleRegistry) {
  shaar::ModuleCall call = {};
  CapturedWindowRequest captured;
  shaar_window* const window = reinterpret_cast<shaar_window*>(1);
  call.engine = reinterpret_cast<shaar_engine*>(1);
  call.scope.size = sizeof(shaar_scope);
  call.scope.profile = reinterpret_cast<shaar_profile*>(1);
  call.operation = SHAAR_OP_WINDOW_REQUEST_RESOLVE;
  call.window = window;
  static constexpr char kArgs[] =
      R"({"schemaVersion":1,"requestID":"4294967298","accepted":true})";
  call.args_json = {kArgs, sizeof(kArgs) - 1};
  call.request_registry_context = &captured;
  call.resolve_window_request = CaptureWindowRequest;
  shaar_error error = {};
  error.size = sizeof(error);

  EXPECT_EQ(HandleWindowRequestResolve(&call, &error), SHAAR_OK);
  EXPECT_EQ(error.code, SHAAR_OK);
  EXPECT_TRUE(captured.called);
  EXPECT_EQ(captured.request_id, 4294967298ULL);
  EXPECT_EQ(captured.window, window);
  EXPECT_TRUE(captured.accepted);
}

TEST(ShaarWindowsTabsHandlersTest, WindowRequestResolutionRejectsMissingRegistry) {
  shaar::ModuleCall call = {};
  call.engine = reinterpret_cast<shaar_engine*>(1);
  call.scope.size = sizeof(shaar_scope);
  call.scope.profile = reinterpret_cast<shaar_profile*>(1);
  call.operation = SHAAR_OP_WINDOW_REQUEST_RESOLVE;
  static constexpr char kArgs[] =
      R"({"schemaVersion":1,"requestID":"7","accepted":false})";
  call.args_json = {kArgs, sizeof(kArgs) - 1};
  shaar_error error = {};
  error.size = sizeof(error);

  EXPECT_EQ(HandleWindowRequestResolve(&call, &error), SHAAR_NOT_READY);
  EXPECT_EQ(error.code, SHAAR_NOT_READY);
}

TEST(ShaarWindowsTabsHandlersTest, TabActivationResolutionUsesExactScope) {
  shaar::ModuleCall call = {};
  CapturedTabActivation captured;
  shaar_window* const window = reinterpret_cast<shaar_window*>(1);
  shaar_tab* const tab = reinterpret_cast<shaar_tab*>(2);
  call.engine = reinterpret_cast<shaar_engine*>(1);
  call.scope.size = sizeof(shaar_scope);
  call.scope.private_session = reinterpret_cast<shaar_private_session*>(1);
  call.window = window;
  call.tab = tab;
  call.operation = SHAAR_OP_TAB_ACTIVATION_RESOLVE;
  static constexpr char kArgs[] =
      R"({"schemaVersion":1,"requestID":"19","accepted":false})";
  call.args_json = {kArgs, sizeof(kArgs) - 1};
  call.request_registry_context = &captured;
  call.resolve_tab_activation = CaptureTabActivation;
  shaar_error error = {};
  error.size = sizeof(error);

  EXPECT_EQ(HandleTabActivationResolve(&call, &error), SHAAR_OK);
  EXPECT_TRUE(captured.called);
  EXPECT_EQ(captured.request_id, 19u);
  EXPECT_EQ(captured.window, window);
  EXPECT_EQ(captured.tab, tab);
  EXPECT_FALSE(captured.accepted);
}

TEST(ShaarWindowsTabsHandlersTest, ProbeStateRejectsUnregisteredHandles) {
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* tab = reinterpret_cast<shaar_tab*>(3);
  shaar_error error = {};
  error.size = sizeof(error);
  shaar_tab_probe_state state = {};
  state.size = sizeof(state);
  shaar_scope scope = {.size = sizeof(shaar_scope),
                       .profile = reinterpret_cast<shaar_profile*>(4)};
  EXPECT_EQ(shaar_tab_get_probe_state(engine, scope, window, tab, &state, &error),
            SHAAR_NOT_FOUND);
  EXPECT_EQ(error.code, SHAAR_NOT_FOUND);
  EXPECT_EQ(state.live_web_contents, 0);
  EXPECT_EQ(state.selected_native_tab, 0);
  EXPECT_EQ(state.displayed_native_web_contents, 0);
  EXPECT_EQ(state.context_is_private, 0);
  EXPECT_EQ(state.scope_owns_tab, 0);
  state.size = sizeof(state) - 1;
  EXPECT_EQ(shaar_tab_get_probe_state(engine, scope, window, tab, &state, &error),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(error.code, SHAAR_INVALID_ARGUMENT);
}

TEST(ShaarWindowsTabsHandlersTest, FaviconBytesRejectUnregisteredAndAmbiguousScope) {
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* tab = reinterpret_cast<shaar_tab*>(3);
  shaar_scope scope = {.size = sizeof(shaar_scope),
                       .profile = reinterpret_cast<shaar_profile*>(4)};
  shaar_bytes png = {"stale", 5};
  shaar_error error = {};
  error.size = sizeof(error);
  EXPECT_EQ(shaar_tab_favicon_png(engine, scope, window, tab, &png, &error),
            SHAAR_NOT_FOUND);
  EXPECT_EQ(error.code, SHAAR_NOT_FOUND);
  EXPECT_EQ(png.data, nullptr);
  EXPECT_EQ(png.size, 0u);

  scope.private_session = reinterpret_cast<shaar_private_session*>(5);
  EXPECT_EQ(shaar_tab_favicon_png(engine, scope, window, tab, &png, &error),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(error.code, SHAAR_INVALID_ARGUMENT);
}

shaar_bytes SavePath(const std::string& path) {
  return {path.data(), path.size()};
}

bool AcceptsSavePath(const std::string& path) {
  return ValidSavePagePath(SavePath(path)).has_value();
}

TEST(ShaarWindowsTabsHandlersTest, SavePageFormatsMapToOneFileTypesOnly) {
  EXPECT_EQ(ToSavePageType(SHAAR_SAVE_PAGE_HTML_ONLY),
            content::SAVE_PAGE_TYPE_AS_ONLY_HTML);
  EXPECT_EQ(ToSavePageType(SHAAR_SAVE_PAGE_SINGLE_FILE),
            content::SAVE_PAGE_TYPE_AS_MHTML);
  EXPECT_FALSE(ToSavePageType(static_cast<shaar_save_page_format>(0)).has_value());
  EXPECT_FALSE(ToSavePageType(static_cast<shaar_save_page_format>(3)).has_value());
}

TEST(ShaarWindowsTabsHandlersTest, SavePagePathMustBeAnAbsoluteFilePath) {
  const std::string page = "/tmp/Saved Pages/Release notes.mhtml";
  const std::optional<base::FilePath> file = ValidSavePagePath(SavePath(page));
  ASSERT_TRUE(file.has_value());
  EXPECT_EQ(file->value(), page);
  EXPECT_TRUE(AcceptsSavePath("/tmp/Saved Pages/\xD7\xA2\xD7\x9E.html"));

  EXPECT_FALSE(ValidSavePagePath({nullptr, 0}).has_value());
  EXPECT_FALSE(ValidSavePagePath({nullptr, 4}).has_value());
  EXPECT_FALSE(AcceptsSavePath(""));
  EXPECT_FALSE(AcceptsSavePath("page.html"));
  EXPECT_FALSE(AcceptsSavePath("Downloads/page.html"));
  EXPECT_FALSE(AcceptsSavePath("/tmp/Saved Pages/../other/page.html"));
  EXPECT_FALSE(AcceptsSavePath("/tmp/Saved Pages/.."));
  EXPECT_FALSE(AcceptsSavePath("/tmp/Saved Pages/"));
  EXPECT_FALSE(AcceptsSavePath(std::string("/tmp/a") + '\0' + "b.html"));
  EXPECT_FALSE(AcceptsSavePath("/tmp/\xFF.html"));
}

TEST(ShaarWindowsTabsHandlersTest, SavePagePathIsLimitedToPathMaxBytes) {
  const std::string longest = "/" + std::string(kMaxSavePagePathBytes - 1, 'a');
  ASSERT_EQ(longest.size(), kMaxSavePagePathBytes);
  EXPECT_TRUE(AcceptsSavePath(longest));
  EXPECT_FALSE(AcceptsSavePath(longest + "a"));
}

TEST(ShaarWindowsTabsHandlersTest, SavePageRejectsBadArgumentsBeforeLookup) {
  const std::string page = "/tmp/page.mhtml";
  auto* tab = reinterpret_cast<shaar_tab*>(3);
  shaar_error error = {};
  error.size = sizeof(error);
  EXPECT_EQ(shaar_tab_save_page(nullptr, SavePath(page),
                                SHAAR_SAVE_PAGE_SINGLE_FILE, &error),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(shaar_tab_save_page(tab, SavePath(page),
                                static_cast<shaar_save_page_format>(0), &error),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(shaar_tab_save_page(tab, SavePath("page.mhtml"),
                                SHAAR_SAVE_PAGE_SINGLE_FILE, &error),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(error.code, SHAAR_INVALID_ARGUMENT);
}

blink::mojom::WindowFeatures Features(const gfx::Rect& bounds,
                                      bool names_origin) {
  blink::mojom::WindowFeatures features;
  features.bounds = bounds;
  features.has_x = names_origin;
  features.has_y = names_origin;
  features.has_width = true;
  features.has_height = true;
  features.is_popup = true;
  return features;
}

struct SeenWindowRequest {
  int legacy_calls = 0;
  int bounded_calls = 0;
  std::string type;
  shaar_window_request request = {};
};

shaar_error_code ReplyWithWindow(char* buffer, size_t capacity, size_t* size) {
  static constexpr std::string_view kWindow = "window-a";
  if (capacity < kWindow.size())
    return SHAAR_INVALID_ARGUMENT;
  kWindow.copy(buffer, kWindow.size());
  *size = kWindow.size();
  return SHAAR_OK;
}

shaar_error_code SeeLegacyRequest(void* context, shaar_bytes, shaar_bytes type,
                                  int, char* buffer, size_t capacity,
                                  size_t* size) {
  auto* seen = static_cast<SeenWindowRequest*>(context);
  ++seen->legacy_calls;
  seen->type.assign(type.data, type.size);
  return ReplyWithWindow(buffer, capacity, size);
}

shaar_error_code SeeBoundedRequest(void* context,
                                   const shaar_window_request* request,
                                   char* buffer, size_t capacity,
                                   size_t* size) {
  auto* seen = static_cast<SeenWindowRequest*>(context);
  ++seen->bounded_calls;
  seen->type.assign(request->request_type.data, request->request_type.size);
  seen->request = *request;
  return ReplyWithWindow(buffer, capacity, size);
}

TEST(ShaarWindowsTabsHandlersTest, PopupBoundsKeepTheSizeAndPositionOfThePage) {
  const auto bounds =
      PopupBounds(WindowOpenDisposition::NEW_POPUP,
                  Features(gfx::Rect(40, 60, 360, 600), true));
  ASSERT_TRUE(bounds.has_value());
  EXPECT_EQ(bounds->x, 40);
  EXPECT_EQ(bounds->y, 60);
  EXPECT_EQ(bounds->width, 360);
  EXPECT_EQ(bounds->height, 600);
  EXPECT_TRUE(bounds->has_origin);
}

TEST(ShaarWindowsTabsHandlersTest, PopupOriginCountsOnlyWhenThePageNamedIt) {
  const gfx::Rect at_corner(0, 0, 360, 600);
  EXPECT_FALSE(PopupBounds(WindowOpenDisposition::NEW_POPUP,
                           Features(at_corner, false))->has_origin);
  EXPECT_TRUE(PopupBounds(WindowOpenDisposition::NEW_POPUP,
                          Features(at_corner, true))->has_origin);
  // An unnamed corner that Chromium moved below the menu bar.
  const gfx::Rect below_menu_bar(0, 25, 360, 600);
  EXPECT_FALSE(PopupBounds(WindowOpenDisposition::NEW_POPUP,
                           Features(below_menu_bar, false))->has_origin);
  auto only_left = Features(below_menu_bar, false);
  only_left.has_x = true;
  EXPECT_TRUE(
      PopupBounds(WindowOpenDisposition::NEW_POPUP, only_left)->has_origin);
}

TEST(ShaarWindowsTabsHandlersTest, OnlySizedPopupsCarryBounds) {
  const auto features = Features(gfx::Rect(40, 60, 360, 600), true);
  for (const auto disposition :
       {WindowOpenDisposition::NEW_WINDOW, WindowOpenDisposition::SINGLETON_TAB,
        WindowOpenDisposition::NEW_FOREGROUND_TAB,
        WindowOpenDisposition::NEW_BACKGROUND_TAB}) {
    EXPECT_FALSE(PopupBounds(disposition, features).has_value());
  }
  for (const gfx::Rect& unsized :
       {gfx::Rect(), gfx::Rect(40, 60, 360, 0), gfx::Rect(40, 60, 0, 600)}) {
    EXPECT_FALSE(PopupBounds(WindowOpenDisposition::NEW_POPUP,
                             Features(unsized, true)).has_value());
  }
}

TEST(ShaarWindowsTabsHandlersTest, PictureInPictureDocumentsAreNotTabs) {
  EXPECT_FALSE(IsTabDisposition(WindowOpenDisposition::NEW_PICTURE_IN_PICTURE));
  for (const auto disposition :
       {WindowOpenDisposition::NEW_FOREGROUND_TAB,
        WindowOpenDisposition::NEW_BACKGROUND_TAB,
        WindowOpenDisposition::NEW_POPUP, WindowOpenDisposition::NEW_WINDOW,
        WindowOpenDisposition::SINGLETON_TAB}) {
    EXPECT_TRUE(IsTabDisposition(disposition));
  }
}

TEST(ShaarWindowsTabsHandlersTest, AppWindowRequestDeliversBounds) {
  const EngineHandle engine = MakeEngineHandle();
  SeenWindowRequest seen;
  engine->window_request_context = &seen;
  engine->on_window_request = SeeLegacyRequest;
  engine->on_bounded_window_request = SeeBoundedRequest;

  std::string window;
  const RequestedWindowBounds bounds = {40, 60, 360, 600, true};
  ASSERT_TRUE(RequestAppWindow(engine.get(), "profile-a", "popup", true, bounds,
                               &window));
  EXPECT_EQ(window, "window-a");
  EXPECT_EQ(seen.bounded_calls, 1);
  EXPECT_EQ(seen.legacy_calls, 0);
  EXPECT_EQ(seen.type, "popup");
  EXPECT_EQ(seen.request.size, sizeof(shaar_window_request));
  EXPECT_EQ(seen.request.user_gesture, 1);
  EXPECT_EQ(seen.request.has_bounds, 1);
  EXPECT_EQ(seen.request.has_origin, 1);
  EXPECT_EQ(seen.request.x, 40);
  EXPECT_EQ(seen.request.y, 60);
  EXPECT_EQ(seen.request.width, 360);
  EXPECT_EQ(seen.request.height, 600);

  ASSERT_TRUE(RequestAppWindow(engine.get(), "profile-a", "normal", true,
                               std::nullopt, &window));
  EXPECT_EQ(seen.request.has_bounds, 0);
  EXPECT_FALSE(RequestAppWindow(engine.get(), "profile-a", "popup", false,
                                bounds, &window));
  EXPECT_EQ(seen.bounded_calls, 2);
}

TEST(ShaarWindowsTabsHandlersTest, AppWithoutBoundedCallbackStillGetsRequests) {
  const EngineHandle engine = MakeEngineHandle();
  SeenWindowRequest seen;
  engine->window_request_context = &seen;
  std::string window;
  const RequestedWindowBounds bounds = {40, 60, 360, 600, true};
  EXPECT_FALSE(RequestAppWindow(engine.get(), "profile-a", "popup", true,
                                bounds, &window));
  engine->on_window_request = SeeLegacyRequest;
  ASSERT_TRUE(RequestAppWindow(engine.get(), "profile-a", "popup", true, bounds,
                               &window));
  EXPECT_EQ(window, "window-a");
  EXPECT_EQ(seen.legacy_calls, 1);
}

TEST(ShaarWindowsTabsHandlersTest, OlderConfigLeavesLaterFieldsUnset) {
  static constexpr char kDataRoot[] = ".";
  shaar_config config = {};
  config.size = offsetof(shaar_config, on_bounded_window_request);
  config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
  config.data_root = {kDataRoot, sizeof(kDataRoot) - 1};
  config.on_event = [](void*, const shaar_event*) {};
  config.on_window_request = SeeLegacyRequest;
  config.on_bounded_window_request = SeeBoundedRequest;
  config.use_system_capture_picker = 1;
  for (const bool covers_field : {false, true}) {
    if (covers_field)
      config.size = sizeof(config);
    shaar_engine* engine = nullptr;
    shaar_error error = {.size = sizeof(shaar_error)};
    ASSERT_EQ(shaar_engine_create(&config, &engine, &error), SHAAR_OK);
    EXPECT_EQ(engine->on_window_request, SeeLegacyRequest);
    EXPECT_EQ(engine->on_bounded_window_request != nullptr, covers_field);
    EXPECT_EQ(engine->use_system_capture_picker, covers_field);
    shaar_engine_release(engine);
  }
}

TEST(ShaarWindowsTabsHandlersTest,
     PrivateWindowAdoptsWebAddressesInForegroundAndBackground) {
  EXPECT_TRUE(IsAllowedPrivateAdoptionURL(GURL()));
  EXPECT_TRUE(IsAllowedPrivateAdoptionURL(GURL("https://example.com/page")));
  EXPECT_TRUE(IsAllowedPrivateAdoptionURL(GURL("http://127.0.0.1:8080/test")));
  EXPECT_TRUE(IsAllowedPrivateAdoptionURL(GURL("about:blank")));
  EXPECT_FALSE(IsAllowedPrivateAdoptionURL(GURL("file:///tmp/document.html")));
  EXPECT_FALSE(IsAllowedPrivateAdoptionURL(GURL("data:text/html,<h1>doc</h1>")));
  EXPECT_FALSE(IsAllowedPrivateAdoptionURL(GURL("chrome://settings")));
  EXPECT_FALSE(
      IsAllowedPrivateAdoptionURL(GURL("chrome-extension://abcdef/popup.html")));
  EXPECT_FALSE(IsAllowedPrivateAdoptionURL(GURL("javascript:alert(1)")));
  EXPECT_FALSE(IsAllowedPrivateAdoptionURL(
      GURL("devtools://devtools/bundled/inspector.html")));

  const GURL web_url("https://example.com/next");
  const GURL blank_url("about:blank");
  EXPECT_EQ(DecidePageAdoptionAction(
                SHAAR_WINDOW_PRIVATE, WindowOpenDisposition::NEW_FOREGROUND_TAB,
                true, web_url, GURL(), true, true),
            TabAdoptionAction::kAdoptForeground);
  EXPECT_EQ(DecidePageAdoptionAction(
                SHAAR_WINDOW_PRIVATE, WindowOpenDisposition::NEW_BACKGROUND_TAB,
                true, web_url, GURL(), true, true),
            TabAdoptionAction::kAdoptBackground);
  EXPECT_EQ(DecidePageAdoptionAction(SHAAR_WINDOW_PRIVATE,
                                     WindowOpenDisposition::NEW_POPUP, true,
                                     blank_url, GURL(), true, true),
            TabAdoptionAction::kAdoptForeground);
  EXPECT_EQ(DecidePageAdoptionAction(
                SHAAR_WINDOW_REGULAR, WindowOpenDisposition::NEW_FOREGROUND_TAB,
                true, web_url, GURL(), true, true),
            TabAdoptionAction::kAdoptForeground);
  EXPECT_EQ(DecidePageAdoptionAction(
                SHAAR_WINDOW_REGULAR, WindowOpenDisposition::NEW_BACKGROUND_TAB,
                true, web_url, GURL(), true, true),
            TabAdoptionAction::kAdoptBackground);
  EXPECT_EQ(DecidePageAdoptionAction(
                SHAAR_WINDOW_PRIVATE,
                WindowOpenDisposition::NEW_PICTURE_IN_PICTURE, true, web_url,
                GURL(), true, true),
            TabAdoptionAction::kLeaveToChromium);

  EXPECT_EQ(DecideEngineCreatedTabAction(SHAAR_WINDOW_PRIVATE, web_url, GURL(),
                                         true, true, true),
            TabAdoptionAction::kAdoptForeground);
  EXPECT_EQ(DecideEngineCreatedTabAction(SHAAR_WINDOW_PRIVATE, web_url, GURL(),
                                         true, false, true),
            TabAdoptionAction::kAdoptBackground);
  EXPECT_EQ(DecideEngineCreatedTabAction(SHAAR_WINDOW_REGULAR, web_url, GURL(),
                                         true, true, true),
            TabAdoptionAction::kAdoptForeground);
  EXPECT_EQ(DecideEngineCreatedTabAction(SHAAR_WINDOW_REGULAR, web_url, GURL(),
                                         true, false, true),
            TabAdoptionAction::kAdoptBackground);
}

TEST(ShaarWindowsTabsHandlersTest, PrivateNavigationOpensTabsInItsOwnWindow) {
  const GURL page("https://example.test/page");
  for (const auto disposition :
       {WindowOpenDisposition::NEW_WINDOW, WindowOpenDisposition::NEW_POPUP,
        WindowOpenDisposition::OFF_THE_RECORD}) {
    for (const GURL& url :
         {page, GURL("http://example.test/"), GURL("about:blank"), GURL(),
          GURL("blob:https://example.test/3f0c")}) {
      EXPECT_EQ(DecidePrivateNavigation(true, url, disposition),
                WindowOpenDisposition::NEW_FOREGROUND_TAB)
          << url;
    }
    for (const GURL& url :
         {GURL("file:///tmp/page.html"), GURL("data:text/html,page"),
          GURL("chrome://version/")}) {
      EXPECT_EQ(DecidePrivateNavigation(true, url, disposition),
                WindowOpenDisposition::IGNORE_ACTION)
          << url;
    }
  }
  // Requests that stay in the window keep their disposition.
  for (const auto disposition :
       {WindowOpenDisposition::CURRENT_TAB,
        WindowOpenDisposition::NEW_FOREGROUND_TAB,
        WindowOpenDisposition::NEW_BACKGROUND_TAB,
        WindowOpenDisposition::NEW_PICTURE_IN_PICTURE}) {
    EXPECT_EQ(DecidePrivateNavigation(true, page, disposition), disposition);
  }
}

TEST(ShaarWindowsTabsHandlersTest, PrivateNavigationSkipsPagesWithoutAPrivateVersion) {
  for (const auto disposition :
       {WindowOpenDisposition::CURRENT_TAB,
        WindowOpenDisposition::NEW_FOREGROUND_TAB,
        WindowOpenDisposition::NEW_BACKGROUND_TAB,
        WindowOpenDisposition::NEW_WINDOW}) {
    for (const GURL& url :
         {GURL("chrome://settings/"), GURL("chrome://history/"),
          GURL("chrome://extensions/")}) {
      EXPECT_EQ(DecidePrivateNavigation(true, url, disposition),
                WindowOpenDisposition::IGNORE_ACTION)
          << url;
    }
  }
}

TEST(ShaarWindowsTabsHandlersTest, ClosingPrivateWindowOpensNoPage) {
  const GURL page("https://example.test/page");
  for (const auto disposition :
       {WindowOpenDisposition::NEW_FOREGROUND_TAB,
        WindowOpenDisposition::NEW_BACKGROUND_TAB,
        WindowOpenDisposition::NEW_WINDOW, WindowOpenDisposition::NEW_POPUP,
        WindowOpenDisposition::OFF_THE_RECORD}) {
    EXPECT_EQ(DecidePrivateNavigation(false, page, disposition),
              WindowOpenDisposition::IGNORE_ACTION);
  }
  EXPECT_EQ(DecidePrivateNavigation(false, page,
                                    WindowOpenDisposition::CURRENT_TAB),
            WindowOpenDisposition::CURRENT_TAB);
}

TEST(ShaarWindowsTabsHandlersTest, NavigationOutsidePrivateWindowsIsUnchanged) {
  for (const auto disposition :
       {WindowOpenDisposition::NEW_WINDOW, WindowOpenDisposition::NEW_POPUP,
        WindowOpenDisposition::OFF_THE_RECORD}) {
    EXPECT_EQ(DispositionForNavigation(nullptr, GURL("chrome://settings/"),
                                       disposition),
              disposition);
  }
}

TEST(ShaarWindowsTabsHandlersTest, PrivateTabAsksForEveryFloatingWindow) {
  EXPECT_TRUE(AsksForPictureInPictureOpener(/*is_private=*/true,
                                            /*has_floating_document=*/false));
  EXPECT_TRUE(AsksForPictureInPictureOpener(true, true));
  EXPECT_TRUE(AsksForPictureInPictureOpener(false, true));
  EXPECT_FALSE(AsksForPictureInPictureOpener(false, false));
}

TEST(ShaarWindowsTabsHandlersTest, PrivateWindowClosesFileAndDataURLs) {
  const GURL file_url("file:///tmp/example-page.html");
  const GURL data_url("data:text/html,<h1>blocked</h1>");
  for (const GURL& blocked_url : {file_url, data_url}) {
    EXPECT_EQ(DecidePageAdoptionAction(
                  SHAAR_WINDOW_PRIVATE,
                  WindowOpenDisposition::NEW_FOREGROUND_TAB, true, blocked_url,
                  GURL(), true, true),
              TabAdoptionAction::kCloseImmediately);
    EXPECT_EQ(DecidePageAdoptionAction(
                  SHAAR_WINDOW_PRIVATE,
                  WindowOpenDisposition::NEW_FOREGROUND_TAB, true, GURL(),
                  blocked_url, true, true),
              TabAdoptionAction::kCloseImmediately);
    EXPECT_EQ(DecideEngineCreatedTabAction(SHAAR_WINDOW_PRIVATE, blocked_url,
                                           GURL(), true, true, true),
              TabAdoptionAction::kCloseImmediately);
    EXPECT_EQ(DecideEngineCreatedTabAction(SHAAR_WINDOW_PRIVATE, GURL(),
                                           blocked_url, true, false, true),
              TabAdoptionAction::kCloseImmediately);
  }
}

TEST(ShaarWindowsTabsHandlersTest,
     PopupsApprovedByChromiumWithoutGestureAreAdopted) {
  const GURL web_url("https://example.com/page");
  for (const shaar_window_kind kind :
       {SHAAR_WINDOW_PRIVATE, SHAAR_WINDOW_REGULAR}) {
    for (const WindowOpenDisposition disposition :
         {WindowOpenDisposition::NEW_POPUP, WindowOpenDisposition::NEW_WINDOW,
          WindowOpenDisposition::NEW_FOREGROUND_TAB}) {
      EXPECT_EQ(DecidePageAdoptionAction(kind, disposition, false, web_url,
                                         GURL(), true, true),
                TabAdoptionAction::kAdoptForeground);
    }
    EXPECT_EQ(DecidePageAdoptionAction(
                  kind, WindowOpenDisposition::NEW_BACKGROUND_TAB, false,
                  web_url, GURL(), true, true),
              TabAdoptionAction::kAdoptBackground);
  }
}

TEST(ShaarWindowsTabsHandlersTest,
     OpenerWrittenAboutBlankPagesAreAdoptedInRegularAndPrivateWindows) {
  const GURL blank_url("about:blank");
  const GURL empty_url;
  for (const shaar_window_kind kind :
       {SHAAR_WINDOW_PRIVATE, SHAAR_WINDOW_REGULAR}) {
    for (const GURL& target : {blank_url, empty_url}) {
      for (const bool user_gesture : {true, false}) {
        EXPECT_EQ(DecidePageAdoptionAction(
                      kind, WindowOpenDisposition::NEW_FOREGROUND_TAB,
                      user_gesture, target, GURL(), true, true),
                  TabAdoptionAction::kAdoptForeground);
        EXPECT_EQ(DecidePageAdoptionAction(
                      kind, WindowOpenDisposition::NEW_BACKGROUND_TAB,
                      user_gesture, target, GURL(), true, true),
                  TabAdoptionAction::kAdoptBackground);
      }
      EXPECT_EQ(DecideEngineCreatedTabAction(kind, target, GURL(), true, true,
                                             true),
                TabAdoptionAction::kAdoptForeground);
      EXPECT_EQ(DecideEngineCreatedTabAction(kind, target, GURL(), true, false,
                                             true),
                TabAdoptionAction::kAdoptBackground);
    }
  }
}

TEST(ShaarWindowsTabsHandlersTest,
     PrivateWindowAdoptsHttpAndHttpsOriginBlobURLsAndRejectsOthers) {
  const GURL https_blob(
      "blob:https://example.com/550e8400-e29b-41d4-a716-446655440000");
  const GURL http_blob(
      "blob:http://127.0.0.1:8080/550e8400-e29b-41d4-a716-446655440001");
  for (const GURL& allowed_blob : {https_blob, http_blob}) {
    EXPECT_TRUE(IsAllowedPrivateAdoptionURL(allowed_blob));
    EXPECT_EQ(DecidePageAdoptionAction(
                  SHAAR_WINDOW_PRIVATE,
                  WindowOpenDisposition::NEW_FOREGROUND_TAB, true, allowed_blob,
                  GURL(), true, true),
              TabAdoptionAction::kAdoptForeground);
    EXPECT_EQ(DecidePageAdoptionAction(
                  SHAAR_WINDOW_PRIVATE,
                  WindowOpenDisposition::NEW_BACKGROUND_TAB, true, allowed_blob,
                  GURL(), true, true),
              TabAdoptionAction::kAdoptBackground);
    EXPECT_EQ(DecideEngineCreatedTabAction(SHAAR_WINDOW_PRIVATE, allowed_blob,
                                           GURL(), true, true, true),
              TabAdoptionAction::kAdoptForeground);
    EXPECT_EQ(DecideEngineCreatedTabAction(SHAAR_WINDOW_PRIVATE, GURL(),
                                           allowed_blob, true, false, true),
              TabAdoptionAction::kAdoptBackground);
  }

  for (const char* rejected : {
           "blob:null/550e8400-e29b-41d4-a716-446655440000",
           "blob:file:///tmp/example-page.html",
           "blob:data:text/html,<h1>blocked</h1>",
           "blob:javascript:alert(1)",
           "blob:chrome://settings/550e8400-e29b-41d4-a716-446655440000",
           "blob:chrome-extension://abcdef/550e8400-e29b-41d4-a716-446655440000",
           "blob:blob:https://example.com/550e8400-e29b-41d4-a716-446655440000",
           "blob:https://user:pass@example.com/550e8400-e29b-41d4-a716-446655440000",
           "blob:https://user@example.com/550e8400-e29b-41d4-a716-446655440000",
           "blob:https://example.com",
           "blob:https://example.com/",
       }) {
    const GURL blocked_blob(rejected);
    EXPECT_FALSE(IsAllowedPrivateAdoptionURL(blocked_blob)) << rejected;
    EXPECT_EQ(DecidePageAdoptionAction(
                  SHAAR_WINDOW_PRIVATE,
                  WindowOpenDisposition::NEW_FOREGROUND_TAB, true, blocked_blob,
                  GURL(), true, true),
              TabAdoptionAction::kCloseImmediately)
        << rejected;
    EXPECT_EQ(DecideEngineCreatedTabAction(SHAAR_WINDOW_PRIVATE, blocked_blob,
                                           GURL(), true, true, true),
              TabAdoptionAction::kCloseImmediately)
        << rejected;
    EXPECT_EQ(DecideEngineCreatedTabAction(SHAAR_WINDOW_PRIVATE, GURL(),
                                           blocked_blob, true, false, true),
              TabAdoptionAction::kCloseImmediately)
        << rejected;
  }
}

TEST(ShaarWindowsTabsHandlersTest, FailedAdoptionClosesPageImmediately) {
  const GURL web_url("https://example.com/page");
  for (const shaar_window_kind kind :
       {SHAAR_WINDOW_PRIVATE, SHAAR_WINDOW_REGULAR}) {
    EXPECT_EQ(DecidePageAdoptionAction(
                  kind, WindowOpenDisposition::NEW_FOREGROUND_TAB, true,
                  web_url, GURL(), false, true),
              TabAdoptionAction::kCloseImmediately);
    EXPECT_EQ(DecidePageAdoptionAction(
                  kind, WindowOpenDisposition::NEW_FOREGROUND_TAB, true,
                  web_url, GURL(), true, false),
              TabAdoptionAction::kCloseImmediately);
    EXPECT_EQ(DecideEngineCreatedTabAction(kind, web_url, GURL(), false, true,
                                           true),
              TabAdoptionAction::kCloseImmediately);
    EXPECT_EQ(DecideEngineCreatedTabAction(kind, web_url, GURL(), true, true,
                                           false),
              TabAdoptionAction::kCloseImmediately);
  }
  EXPECT_EQ(DecideEngineCreatedTabAction(std::nullopt, web_url, GURL(), true,
                                         true, true),
            TabAdoptionAction::kCloseImmediately);
}

TEST(ShaarWindowsTabsHandlersTest,
     TabDestroyKeepsBrowserBoundUntilTabStripIsEmpty) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* browser = reinterpret_cast<Browser*>(3);
  auto* tab = reinterpret_cast<shaar_tab*>(4);
  auto* contents = reinterpret_cast<content::WebContents*>(5);

  ASSERT_TRUE(registry.ReserveWindow(engine, window, "private-window"));
  ASSERT_TRUE(registry.BindWindow(engine, window, browser));
  ASSERT_TRUE(registry.ReserveTab(engine, window, tab, "tab-1"));
  registry.BindTab(engine, window, tab, "tab-1", browser, contents);
  EXPECT_TRUE(registry.HasBoundTabForBrowser(browser, contents));

  registry.UnbindTab(engine, window, tab);
  EXPECT_FALSE(registry.BrowserHasBoundTabs(browser));
  EXPECT_FALSE(
      registry.ShouldRetireBrowserOnTabDestroy(browser, /*tab_strip_empty=*/false));
  EXPECT_EQ(registry.FindBrowser(engine, window), browser);

  ASSERT_TRUE(registry.BeginWindowClose(engine, window));
  EXPECT_FALSE(registry.WindowCloseReady(engine, window));
  registry.UnbindBrowser(engine, window, browser);
  EXPECT_TRUE(registry.WindowCloseReady(engine, window));
  registry.UnbindWindow(engine, window);
  EXPECT_EQ(registry.FindBrowser(engine, window), nullptr);
}

TEST(ShaarWindowsTabsHandlersTest,
     ClosingAllTrackedTabsThenClosingWindowWaitsForBrowserClose) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* window = reinterpret_cast<shaar_window*>(2);
  auto* browser = reinterpret_cast<Browser*>(3);
  auto* tab = reinterpret_cast<shaar_tab*>(4);
  auto* contents = reinterpret_cast<content::WebContents*>(5);

  ASSERT_TRUE(registry.ReserveWindow(engine, window, "private-window"));
  ASSERT_TRUE(registry.BindWindow(engine, window, browser));
  ASSERT_TRUE(registry.ReserveTab(engine, window, tab, "tab-1"));
  registry.BindTab(engine, window, tab, "tab-1", browser, contents);

  registry.UnbindTab(engine, window, tab);
  EXPECT_TRUE(
      registry.ShouldRetireBrowserOnTabDestroy(browser, /*tab_strip_empty=*/true));
  registry.RetireClosingBrowser(browser);
  EXPECT_EQ(registry.FindBrowser(engine, window), nullptr);

  ASSERT_TRUE(registry.BeginWindowClose(engine, window));
  EXPECT_FALSE(registry.WindowCloseReady(engine, window));
  registry.CompleteBrowserClose(engine, window, browser);
  EXPECT_TRUE(registry.WindowCloseReady(engine, window));
  registry.UnbindWindow(engine, window);
}

TEST(ShaarWindowsTabsHandlersTest,
     ClosingOnePrivateWindowKeepsSecondOpenAndLastCloseClearsAll) {
  BrowserTabRegistryImpl registry;
  auto* engine = reinterpret_cast<shaar_engine*>(1);
  auto* first_window = reinterpret_cast<shaar_window*>(2);
  auto* second_window = reinterpret_cast<shaar_window*>(3);
  auto* first_browser = reinterpret_cast<Browser*>(4);
  auto* second_browser = reinterpret_cast<Browser*>(5);
  auto* first_tab = reinterpret_cast<shaar_tab*>(6);
  auto* second_tab = reinterpret_cast<shaar_tab*>(7);
  auto* first_contents = reinterpret_cast<content::WebContents*>(8);
  auto* second_contents = reinterpret_cast<content::WebContents*>(9);

  ASSERT_TRUE(registry.ReserveWindow(engine, first_window, "private-1"));
  ASSERT_TRUE(registry.ReserveWindow(engine, second_window, "private-2"));
  ASSERT_TRUE(registry.BindWindow(engine, first_window, first_browser));
  ASSERT_TRUE(registry.BindWindow(engine, second_window, second_browser));
  ASSERT_TRUE(registry.ReserveTab(engine, first_window, first_tab, "tab-1"));
  ASSERT_TRUE(registry.ReserveTab(engine, second_window, second_tab, "tab-2"));
  registry.BindTab(engine, first_window, first_tab, "tab-1", first_browser,
                   first_contents);
  registry.BindTab(engine, second_window, second_tab, "tab-2", second_browser,
                   second_contents);

  ASSERT_TRUE(registry.BeginWindowClose(engine, first_window));
  registry.UnbindTab(engine, first_window, first_tab);
  registry.UnbindBrowser(engine, first_window, first_browser);
  EXPECT_TRUE(registry.WindowCloseReady(engine, first_window));
  registry.UnbindWindow(engine, first_window);

  EXPECT_EQ(registry.FindWindowOwner(first_window), nullptr);
  EXPECT_EQ(registry.FindBrowser(engine, first_window), nullptr);
  EXPECT_EQ(registry.FindWindowOwner(second_window), engine);
  EXPECT_EQ(registry.FindBrowser(engine, second_window), second_browser);
  EXPECT_TRUE(registry.HasBoundTabForBrowser(second_browser, second_contents));
  EXPECT_FALSE(registry.WindowCloseReady(engine, second_window));

  ASSERT_TRUE(registry.BeginWindowClose(engine, second_window));
  registry.UnbindTab(engine, second_window, second_tab);
  registry.UnbindBrowser(engine, second_window, second_browser);
  EXPECT_TRUE(registry.WindowCloseReady(engine, second_window));
  registry.UnbindWindow(engine, second_window);

  EXPECT_EQ(registry.FindWindowOwner(second_window), nullptr);
  EXPECT_EQ(registry.FindBrowser(engine, second_window), nullptr);
  EXPECT_EQ(registry.FindTabWindow(second_tab), nullptr);
}

TEST(ShaarWindowsTabsHandlersTest,
     PrivateRuntimeAuditFormatsNumericPayloadAndEnforcesGate) {
  const PrivateRuntimeAuditSnapshot zero;
  EXPECT_EQ(FormatPrivateRuntimeAuditJSON(zero),
            R"({"schemaVersion":1,"hasPrimaryOTR":false,"otrProfileCount":0,"otrBrowserCount":0,"otrTabStripWebContentsCount":0,"otrWebContentsCount":0,"otrRenderProcessHostCount":0,"otrLiveRendererProcessCount":0})");

  PrivateRuntimeAuditSnapshot active;
  active.has_primary_otr = true;
  active.otr_profile_count = 1;
  active.otr_browser_count = 2;
  active.otr_tab_strip_web_contents_count = 3;
  active.otr_web_contents_count = 4;
  active.otr_render_process_host_count = 5;
  active.otr_live_renderer_process_count = 2;
  EXPECT_EQ(FormatPrivateRuntimeAuditJSON(active),
            R"({"schemaVersion":1,"hasPrimaryOTR":true,"otrProfileCount":1,"otrBrowserCount":2,"otrTabStripWebContentsCount":3,"otrWebContentsCount":4,"otrRenderProcessHostCount":5,"otrLiveRendererProcessCount":2})");

  shaar_bytes out = {"stale", 5};
  shaar_error error = {.size = sizeof(shaar_error)};
  EXPECT_EQ(shaar_test_private_runtime_audit(nullptr, &out, &error),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(out.data, nullptr);
  EXPECT_EQ(out.size, 0u);
  EXPECT_EQ(shaar_test_private_runtime_audit(nullptr, nullptr, &error),
            SHAAR_INVALID_ARGUMENT);

  const EngineHandle engine = MakeEngineHandle();
  ASSERT_NE(engine.get(), nullptr);
  EXPECT_EQ(shaar_test_private_runtime_audit(engine.get(), &out, &error),
            SHAAR_NOT_READY);
  EXPECT_EQ(out.data, nullptr);
  EXPECT_EQ(out.size, 0u);
}

TEST(ShaarWindowsTabsHandlersTest,
     UnhandledFileDropFiltersLexicallyWithoutUIBlockingAndCapsAt64) {
  const std::vector<std::string> filtered =
      FilterUnhandledExternalFileDropURLs({
          base::FilePath(FILE_PATH_LITERAL("/tmp/example/doc.html")),
          base::FilePath(FILE_PATH_LITERAL("/tmp/example/folder/")),
          base::FilePath(FILE_PATH_LITERAL("/tmp/example/../secret.html")),
          base::FilePath(FILE_PATH_LITERAL("relative.html")),
          base::FilePath(),
      });
  ASSERT_EQ(filtered.size(), 1u);
  EXPECT_EQ(filtered[0], "file:///tmp/example/doc.html");

  std::vector<base::FilePath> many_files;
  many_files.reserve(70);
  for (int i = 0; i < 70; ++i) {
    many_files.push_back(base::FilePath(
        "/tmp/example/file_" + std::to_string(i) + ".html"));
  }
  const std::vector<std::string> capped =
      FilterUnhandledExternalFileDropURLs(many_files);
  EXPECT_EQ(capped.size(), kMaxUnhandledFileDropCount);
}

TEST(ShaarWindowsTabsHandlersTest,
     UnhandledFileDropPayloadBuildsSchemaV1ForegroundAndBackground) {
  EXPECT_FALSE(BuildUnhandledFileDropPayload({}).has_value());

  const auto foreground_payload = BuildUnhandledFileDropPayload(
      {"file:///tmp/one.html", "file:///tmp/two.html"});
  ASSERT_TRUE(foreground_payload.has_value());
  const auto parsed =
      base::JSONReader::Read(*foreground_payload, base::JSON_PARSE_RFC);
  ASSERT_TRUE(parsed && parsed->is_dict());
  const base::DictValue& dict = parsed->GetDict();
  EXPECT_EQ(*dict.FindString("kind"), "unhandled_file_drop");
  EXPECT_EQ(dict.FindInt("schemaVersion"), 1);
  EXPECT_EQ(dict.FindBool("foreground"), true);
  const base::ListValue* urls = dict.FindList("urls");
  ASSERT_NE(urls, nullptr);
  ASSERT_EQ(urls->size(), 2u);
  EXPECT_EQ((*urls)[0].GetString(), "file:///tmp/one.html");
  EXPECT_EQ((*urls)[1].GetString(), "file:///tmp/two.html");

  const auto background_payload = BuildUnhandledFileDropPayload(
      {"file:///tmp/linked.html"}, /*foreground=*/false);
  ASSERT_TRUE(background_payload.has_value());
  const auto bg_parsed =
      base::JSONReader::Read(*background_payload, base::JSON_PARSE_RFC);
  ASSERT_TRUE(bg_parsed && bg_parsed->is_dict());
  EXPECT_EQ(bg_parsed->GetDict().FindBool("foreground"), false);
}

TEST(ShaarWindowsTabsHandlersTest,
     PendingExternalFileDropGateEnforcesSingleUseWidgetBindingAndNavigationScope) {
  PendingExternalFileDropGate gate;
  const int widget_a = 1;
  const int widget_b = 2;
  const std::vector<base::FilePath> files = {
      base::FilePath(FILE_PATH_LITERAL("/tmp/a.html"))};

  // Null widget or empty file list is rejected.
  EXPECT_EQ(gate.Register(nullptr, files), 0u);
  EXPECT_EQ(gate.Register(&widget_a, {}), 0u);
  EXPECT_FALSE(gate.HasPending());

  // Single-use consumption: second reply with the same token is discarded.
  const uint64_t t1 = gate.Register(&widget_a, files);
  ASSERT_NE(t1, 0u);
  EXPECT_TRUE(gate.HasPending());
  const auto consumed = gate.Consume(&widget_a, t1, true);
  ASSERT_TRUE(consumed.has_value());
  EXPECT_EQ(*consumed, files);
  EXPECT_FALSE(gate.HasPending());
  EXPECT_FALSE(gate.Consume(&widget_a, t1, true).has_value());

  // Handled drop (false) consumes pending state and blocks subsequent replay.
  const uint64_t t2 = gate.Register(&widget_a, files);
  EXPECT_FALSE(gate.Consume(&widget_a, t2, false).has_value());
  EXPECT_FALSE(gate.HasPending());
  EXPECT_FALSE(gate.Consume(&widget_a, t2, true).has_value());

  // Same-process subframe (shares target widget, not a local root) and
  // unrelated OOPIF navigations do NOT discard the pending drop.
  const uint64_t t_subframe = gate.Register(&widget_a, files);
  gate.OnNavigationStarted(/*is_primary_main_frame=*/false,
                           /*navigating_frame_is_local_root=*/false, &widget_a);
  gate.OnNavigationStarted(/*is_primary_main_frame=*/false,
                           /*navigating_frame_is_local_root=*/true, &widget_b);
  gate.OnNavigationStarted(/*is_primary_main_frame=*/false,
                           /*navigating_frame_is_local_root=*/false, nullptr);
  EXPECT_TRUE(gate.HasPending());
  const auto subframe_kept = gate.Consume(&widget_a, t_subframe, true);
  ASSERT_TRUE(subframe_kept.has_value());
  EXPECT_EQ(*subframe_kept, files);

  // Navigation of the target local root widget itself invalidates the drop.
  const uint64_t t_target_nav = gate.Register(&widget_a, files);
  gate.OnNavigationStarted(/*is_primary_main_frame=*/false,
                           /*navigating_frame_is_local_root=*/true, &widget_a);
  EXPECT_FALSE(gate.HasPending());
  EXPECT_FALSE(gate.Consume(&widget_a, t_target_nav, true).has_value());

  // Primary main-frame navigation invalidates the pending drop.
  const uint64_t t_main_nav = gate.Register(&widget_a, files);
  gate.OnNavigationStarted(/*is_primary_main_frame=*/true,
                           /*navigating_frame_is_local_root=*/true, &widget_b);
  EXPECT_FALSE(gate.HasPending());
  EXPECT_FALSE(gate.Consume(&widget_a, t_main_nav, true).has_value());

  // Tab close / discard invalidates pending state; late reply emits nothing.
  const uint64_t t3 = gate.Register(&widget_a, files);
  gate.Invalidate();
  EXPECT_FALSE(gate.HasPending());
  EXPECT_FALSE(gate.Consume(&widget_a, t3, true).has_value());

  // Mismatched or dead widget reply is discarded and clears pending state.
  const uint64_t t4 = gate.Register(&widget_a, files);
  EXPECT_FALSE(gate.Consume(&widget_b, t4, true).has_value());
  EXPECT_FALSE(gate.HasPending());
  const uint64_t t5 = gate.Register(&widget_a, files);
  EXPECT_FALSE(gate.Consume(nullptr, t5, true).has_value());
  EXPECT_FALSE(gate.HasPending());

  // Starting a new drop invalidates the prior token.
  const std::vector<base::FilePath> files2 = {
      base::FilePath(FILE_PATH_LITERAL("/tmp/b.html"))};
  const uint64_t old_token = gate.Register(&widget_a, files);
  const uint64_t new_token = gate.Register(&widget_a, files2);
  EXPECT_NE(old_token, new_token);
  EXPECT_FALSE(gate.Consume(&widget_a, old_token, true).has_value());
  const auto second = gate.Consume(&widget_a, new_token, true);
  ASSERT_TRUE(second.has_value());
  EXPECT_EQ(*second, files2);
}

TEST(ShaarWindowsTabsHandlersTest,
     LocalFileLinkClassificationRoutesRegularFileToFileAndBlocksWebAndPrivate) {
  const GURL local_source("file:///tmp/example/index.html");
  const GURL local_target("file:///tmp/example/next.html");
  const GURL web_source("https://example.test/page");
  const GURL web_target("https://example.test/other");

  // Non-file targets are never intercepted.
  EXPECT_EQ(
      ClassifyLocalFileLinkOpen(true, web_source, web_target,
                                WindowOpenDisposition::NEW_FOREGROUND_TAB),
      LocalFileLinkDecision::kNotApplicable);

  // Regular window file: -> file: preserves in-tab clicks and routes new-tab
  // clicks (Cmd-click, middle-click, target="_blank") with foreground state.
  EXPECT_EQ(ClassifyLocalFileLinkOpen(true, local_source, local_target,
                                      WindowOpenDisposition::CURRENT_TAB),
            LocalFileLinkDecision::kAllowInCurrentTab);
  EXPECT_EQ(
      ClassifyLocalFileLinkOpen(true, local_source, local_target,
                                WindowOpenDisposition::NEW_FOREGROUND_TAB),
      LocalFileLinkDecision::kRouteToAppForeground);
  EXPECT_EQ(
      ClassifyLocalFileLinkOpen(true, local_source, local_target,
                                WindowOpenDisposition::NEW_BACKGROUND_TAB),
      LocalFileLinkDecision::kRouteToAppBackground);
  EXPECT_EQ(ClassifyLocalFileLinkOpen(true, local_source, local_target,
                                      WindowOpenDisposition::NEW_WINDOW),
            LocalFileLinkDecision::kBlock);
  EXPECT_EQ(ClassifyLocalFileLinkOpen(true, local_source, local_target,
                                      WindowOpenDisposition::NEW_POPUP),
            LocalFileLinkDecision::kBlock);

  // Local file-to-file links with query or fragment strip query/ref and open
  // the target file cleanly (e.g. chapter2.html#section -> chapter2.html).
  GURL normalized;
  EXPECT_EQ(
      ClassifyLocalFileLinkOpen(
          true, local_source, GURL("file:///tmp/example/chapter2.html#section"),
          WindowOpenDisposition::NEW_BACKGROUND_TAB, &normalized),
      LocalFileLinkDecision::kRouteToAppBackground);
  EXPECT_EQ(normalized.spec(), "file:///tmp/example/chapter2.html");

  EXPECT_EQ(
      ClassifyLocalFileLinkOpen(
          true, local_source,
          GURL("file:///tmp/example/chapter2.html?page=2#top"),
          WindowOpenDisposition::NEW_FOREGROUND_TAB, &normalized),
      LocalFileLinkDecision::kRouteToAppForeground);
  EXPECT_EQ(normalized.spec(), "file:///tmp/example/chapter2.html");

  // External drops and shaar_tab_open_file keep rejecting query and fragment.
  EXPECT_FALSE(shaar::navigation::IsAllowedLocalFileURL(
      "file:///tmp/example/chapter2.html#section",
      GURL("file:///tmp/example/chapter2.html#section")));
  EXPECT_FALSE(shaar::navigation::IsAllowedLocalFileURL(
      "file:///tmp/example/chapter2.html?page=2#top",
      GURL("file:///tmp/example/chapter2.html?page=2#top")));

  // Invalid local file targets are blocked even from a local file source.
  for (const char* unsafe : {
           "file://remote.example/share/a.html",
           "file://remote.example/share/a.html#section",
           "file:///tmp/example/",
           "file:///tmp/example/#section",
           "file:///tmp/example/%2fsecret.html#top",
           "file:///tmp/example/%5csecret.html#top",
           "file:///tmp/example/%00secret.html#top",
       }) {
    EXPECT_EQ(
        ClassifyLocalFileLinkOpen(true, local_source, GURL(unsafe),
                                  WindowOpenDisposition::NEW_FOREGROUND_TAB,
                                  &normalized),
        LocalFileLinkDecision::kBlock);
    EXPECT_TRUE(normalized.is_empty());
  }

  // Web -> file: (including with query/fragment) is refused in every disposition.
  for (const auto disposition : {
           WindowOpenDisposition::CURRENT_TAB,
           WindowOpenDisposition::NEW_FOREGROUND_TAB,
           WindowOpenDisposition::NEW_BACKGROUND_TAB,
           WindowOpenDisposition::NEW_WINDOW,
           WindowOpenDisposition::NEW_POPUP,
       }) {
    EXPECT_EQ(ClassifyLocalFileLinkOpen(true, web_source, local_target,
                                        disposition),
              LocalFileLinkDecision::kBlock);
    EXPECT_EQ(ClassifyLocalFileLinkOpen(
                  true, web_source,
                  GURL("file:///tmp/example/chapter2.html?page=2#top"),
                  disposition),
              LocalFileLinkDecision::kBlock);
  }

  // Private windows refuse file: opens (including with query/fragment) in every disposition.
  for (const auto disposition : {
           WindowOpenDisposition::CURRENT_TAB,
           WindowOpenDisposition::NEW_FOREGROUND_TAB,
           WindowOpenDisposition::NEW_BACKGROUND_TAB,
           WindowOpenDisposition::NEW_WINDOW,
           WindowOpenDisposition::NEW_POPUP,
       }) {
    EXPECT_EQ(ClassifyLocalFileLinkOpen(false, local_source, local_target,
                                        disposition),
              LocalFileLinkDecision::kBlock);
    EXPECT_EQ(ClassifyLocalFileLinkOpen(
                  false, local_source,
                  GURL("file:///tmp/example/chapter2.html#section"),
                  disposition),
              LocalFileLinkDecision::kBlock);
  }
}

TEST(ShaarWindowsTabsHandlersTest,
     UnhandledFileDropLifecycleHooksIgnoreNullWebContents) {
  const std::vector<base::FilePath> files = {
      base::FilePath(FILE_PATH_LITERAL("/tmp/a.html"))};
  EXPECT_EQ(RegisterPendingExternalFileDrop(nullptr, nullptr, files), 0u);
  CompletePendingExternalFileDrop(nullptr, nullptr, 1, true);
  CancelPendingExternalFileDrop(nullptr);
  HandleUnhandledExternalFileDrop(nullptr, files);
  EXPECT_TRUE(HandleFileOpenURLFromTab(
      nullptr, GURL("file:///tmp/a.html"),
      WindowOpenDisposition::NEW_FOREGROUND_TAB));
  EXPECT_FALSE(HandleFileOpenURLFromTab(
      nullptr, GURL("https://example.test/"),
      WindowOpenDisposition::NEW_FOREGROUND_TAB));
}

TEST(ShaarWindowsTabsHandlersTest,
     QueuedOpenedEventDefersUnclaimedCloseAcrossNestedRunLoopWhenClaimed) {
  struct State {
    shaar_engine* engine = nullptr;
    std::vector<std::function<void()>> posted_tasks;
    bool tab_open = false;
    bool claimed_by_host = false;
    bool delivered_opened = false;
    bool after_delivery_ran = false;
    bool tab_open_during_nested_loop = false;
    bool after_delivery_ran_during_nested_loop = false;
    shaar_error_code opened_status = SHAAR_CONFLICT;
    std::vector<std::string> sequence_log;
  } state;

  static constexpr char kDataRoot[] = ".";
  static constexpr char kProfile[] = "profile-1";
  static constexpr char kWindow[] = "window-1";
  static constexpr char kTab[] = "tab-1";
  static constexpr char kOuter[] = "{\"kind\":\"outer\",\"schemaVersion\":1}";
  static constexpr char kOpened[] =
      "{\"kind\":\"opened\",\"schemaVersion\":1,\"url\":\"https://example.test/\"}";

  shaar_config config = {};
  config.size = sizeof(config);
  config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
  config.requested_minor = SHAAR_ENGINE_ABI_MINOR;
  config.data_root = {kDataRoot, sizeof(kDataRoot) - 1};
  config.event_context = &state;
  config.on_event = [](void* context, const shaar_event* event) {
    auto* s = static_cast<State*>(context);
    const std::string payload(event->payload_json.data,
                              event->payload_json.size);
    if (payload.find("\"outer\"") != std::string::npos) {
      s->sequence_log.push_back("outer_start");
      s->tab_open = true;
      s->opened_status = shaar::EmitEventWithAfterDelivery(
          s->engine, SHAAR_EVENT_TAB, {kProfile, sizeof(kProfile) - 1}, {},
          {kWindow, sizeof(kWindow) - 1}, {kTab, sizeof(kTab) - 1},
          {kOpened, sizeof(kOpened) - 1}, [s]() {
            s->after_delivery_ran = true;
            s->sequence_log.push_back("after_delivery_posted");
            s->posted_tasks.push_back([s]() {
              s->sequence_log.push_back("close_check");
              if (!s->claimed_by_host)
                s->tab_open = false;
            });
          });
      // Simulate a nested run loop draining all posted tasks before the outer
      // callback returns (e.g., modal panel or sheet tracking).
      auto nested = std::move(s->posted_tasks);
      s->posted_tasks.clear();
      for (auto& task : nested)
        task();
      s->tab_open_during_nested_loop = s->tab_open;
      s->after_delivery_ran_during_nested_loop = s->after_delivery_ran;
      s->sequence_log.push_back("outer_end");
      return;
    }
    if (payload.find("\"opened\"") != std::string::npos) {
      s->delivered_opened = true;
      s->sequence_log.push_back("opened_delivered");
      s->claimed_by_host = true;
    }
  };

  shaar_engine* engine = nullptr;
  shaar_error error = {.size = sizeof(error)};
  ASSERT_EQ(shaar_engine_create(&config, &engine, &error), SHAAR_OK);
  EngineHandle guard(engine, shaar_engine_release);
  state.engine = engine;

  ASSERT_EQ(shaar::EmitEvent(engine, SHAAR_EVENT_ENGINE, {}, {}, {}, {},
                             {kOuter, sizeof(kOuter) - 1}),
            SHAAR_OK);
  EXPECT_EQ(state.opened_status, SHAAR_OK);
  EXPECT_TRUE(state.tab_open_during_nested_loop);
  EXPECT_FALSE(state.after_delivery_ran_during_nested_loop);
  EXPECT_TRUE(state.delivered_opened);
  EXPECT_TRUE(state.after_delivery_ran);
  ASSERT_EQ(state.posted_tasks.size(), 1u);
  for (auto& task : state.posted_tasks)
    task();
  EXPECT_TRUE(state.tab_open);
  EXPECT_EQ(state.sequence_log,
            (std::vector<std::string>{"outer_start", "outer_end",
                                      "opened_delivered",
                                      "after_delivery_posted", "close_check"}));
}

TEST(ShaarWindowsTabsHandlersTest,
     QueuedOpenedEventClosesUnclaimedTabOnlyAfterDelivery) {
  struct State {
    shaar_engine* engine = nullptr;
    std::vector<std::function<void()>> posted_tasks;
    bool tab_open = false;
    bool delivered_opened = false;
    bool after_delivery_ran = false;
    bool tab_open_during_nested_loop = false;
    shaar_error_code opened_status = SHAAR_CONFLICT;
  } state;

  static constexpr char kDataRoot[] = ".";
  static constexpr char kProfile[] = "profile-1";
  static constexpr char kWindow[] = "window-1";
  static constexpr char kTab[] = "tab-1";
  static constexpr char kOuter[] = "{\"kind\":\"outer\",\"schemaVersion\":1}";
  static constexpr char kOpened[] =
      "{\"kind\":\"opened\",\"schemaVersion\":1,\"url\":\"https://example.test/\"}";

  shaar_config config = {};
  config.size = sizeof(config);
  config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
  config.requested_minor = SHAAR_ENGINE_ABI_MINOR;
  config.data_root = {kDataRoot, sizeof(kDataRoot) - 1};
  config.event_context = &state;
  config.on_event = [](void* context, const shaar_event* event) {
    auto* s = static_cast<State*>(context);
    const std::string payload(event->payload_json.data,
                              event->payload_json.size);
    if (payload.find("\"outer\"") != std::string::npos) {
      s->tab_open = true;
      s->opened_status = shaar::EmitEventWithAfterDelivery(
          s->engine, SHAAR_EVENT_TAB, {kProfile, sizeof(kProfile) - 1}, {},
          {kWindow, sizeof(kWindow) - 1}, {kTab, sizeof(kTab) - 1},
          {kOpened, sizeof(kOpened) - 1}, [s]() {
            s->after_delivery_ran = true;
            s->posted_tasks.push_back([s]() { s->tab_open = false; });
          });
      auto nested = std::move(s->posted_tasks);
      s->posted_tasks.clear();
      for (auto& task : nested)
        task();
      s->tab_open_during_nested_loop = s->tab_open;
      return;
    }
    if (payload.find("\"opened\"") != std::string::npos) {
      s->delivered_opened = true;
      // Host intentionally does not claim the tab.
    }
  };

  shaar_engine* engine = nullptr;
  shaar_error error = {.size = sizeof(error)};
  ASSERT_EQ(shaar_engine_create(&config, &engine, &error), SHAAR_OK);
  EngineHandle guard(engine, shaar_engine_release);
  state.engine = engine;

  ASSERT_EQ(shaar::EmitEvent(engine, SHAAR_EVENT_ENGINE, {}, {}, {}, {},
                             {kOuter, sizeof(kOuter) - 1}),
            SHAAR_OK);
  EXPECT_EQ(state.opened_status, SHAAR_OK);
  EXPECT_TRUE(state.tab_open_during_nested_loop);
  EXPECT_TRUE(state.delivered_opened);
  EXPECT_TRUE(state.after_delivery_ran);
  EXPECT_TRUE(state.tab_open);
  ASSERT_EQ(state.posted_tasks.size(), 1u);
  for (auto& task : state.posted_tasks)
    task();
  EXPECT_FALSE(state.tab_open);
}

TEST(ShaarWindowsTabsHandlersTest,
     EmitEventWithAfterDeliveryDropsHookOnQueueFullAndEngineRelease) {
  struct State {
    shaar_engine* engine = nullptr;
    int delivered_count = 0;
    int after_delivery_count = 0;
    bool overflow_failed = false;
    bool release_during_outer = false;
    shaar_error_code queued_status = SHAAR_CONFLICT;
  } state;

  static constexpr char kDataRoot[] = ".";
  static constexpr char kProfile[] = "profile-1";
  static constexpr char kWindow[] = "window-1";
  static constexpr char kTab[] = "tab-1";
  static constexpr char kOuter[] = "{\"kind\":\"outer\",\"schemaVersion\":1}";
  static constexpr char kQueued[] = "{\"kind\":\"queued\",\"schemaVersion\":1}";

  shaar_config config = {};
  config.size = sizeof(config);
  config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
  config.requested_minor = SHAAR_ENGINE_ABI_MINOR;
  config.data_root = {kDataRoot, sizeof(kDataRoot) - 1};
  config.event_context = &state;
  config.on_event = [](void* context, const shaar_event* event) {
    auto* s = static_cast<State*>(context);
    ++s->delivered_count;
    const std::string payload(event->payload_json.data,
                              event->payload_json.size);
    if (payload.find("\"outer\"") == std::string::npos)
      return;
    if (s->release_during_outer) {
      s->queued_status = shaar::EmitEventWithAfterDelivery(
          s->engine, SHAAR_EVENT_TAB, {kProfile, sizeof(kProfile) - 1}, {},
          {kWindow, sizeof(kWindow) - 1}, {kTab, sizeof(kTab) - 1},
          {kQueued, sizeof(kQueued) - 1},
          [s]() { ++s->after_delivery_count; });
      shaar_engine_release(s->engine);
      return;
    }
    for (int i = 0; i < 256; ++i) {
      ASSERT_EQ(shaar::EmitEvent(s->engine, SHAAR_EVENT_ENGINE, {}, {}, {}, {},
                                 {kQueued, sizeof(kQueued) - 1}),
                SHAAR_OK);
    }
    s->overflow_failed =
        shaar::EmitEventWithAfterDelivery(
            s->engine, SHAAR_EVENT_TAB, {kProfile, sizeof(kProfile) - 1}, {},
            {kWindow, sizeof(kWindow) - 1}, {kTab, sizeof(kTab) - 1},
            {kQueued, sizeof(kQueued) - 1},
            [s]() { ++s->after_delivery_count; }) == SHAAR_CONFLICT;
  };

  shaar_engine* engine = nullptr;
  shaar_error error = {.size = sizeof(error)};
  ASSERT_EQ(shaar_engine_create(&config, &engine, &error), SHAAR_OK);
  {
    EngineHandle guard(engine, shaar_engine_release);
    state.engine = engine;
    ASSERT_EQ(shaar::EmitEvent(engine, SHAAR_EVENT_ENGINE, {}, {}, {}, {},
                               {kOuter, sizeof(kOuter) - 1}),
              SHAAR_OK);
    EXPECT_TRUE(state.overflow_failed);
    EXPECT_EQ(state.after_delivery_count, 0);
  }

  State release_state;
  release_state.release_during_outer = true;
  config.event_context = &release_state;
  ASSERT_EQ(shaar_engine_create(&config, &engine, &error), SHAAR_OK);
  release_state.engine = engine;
  ASSERT_EQ(shaar::EmitEvent(engine, SHAAR_EVENT_ENGINE, {}, {}, {}, {},
                             {kOuter, sizeof(kOuter) - 1}),
            SHAAR_OK);
  EXPECT_EQ(release_state.queued_status, SHAAR_OK);
  EXPECT_EQ(release_state.delivered_count, 1);
  EXPECT_EQ(release_state.after_delivery_count, 0);
}

TEST(ShaarWindowsTabsHandlersTest,
     EmptyRegularWindowWithKnownProfileAdoptsWithoutOpener) {
  EXPECT_TRUE(CanAdoptRegularEngineCreatedTab(/*has_opener=*/false,
                                              /*has_known_profile=*/true));
  EXPECT_TRUE(CanAdoptRegularEngineCreatedTab(/*has_opener=*/true,
                                              /*has_known_profile=*/false));
  EXPECT_FALSE(CanAdoptRegularEngineCreatedTab(/*has_opener=*/false,
                                               /*has_known_profile=*/false));
  const bool has_owner = CanAdoptRegularEngineCreatedTab(
      /*has_opener=*/false, /*has_known_profile=*/true);
  EXPECT_EQ(DecideEngineCreatedTabAction(
                SHAAR_WINDOW_REGULAR,
                GURL("chrome-extension://abcdefghijkl/welcome.html"), GURL(),
                has_owner, /*is_active_contents=*/true,
                /*has_event_callback=*/true),
            TabAdoptionAction::kAdoptForeground);
  EXPECT_EQ(DecideEngineCreatedTabAction(
                SHAAR_WINDOW_REGULAR,
                GURL("chrome-extension://abcdefghijkl/welcome.html"), GURL(),
                CanAdoptRegularEngineCreatedTab(/*has_opener=*/false,
                                                /*has_known_profile=*/false),
                /*is_active_contents=*/true, /*has_event_callback=*/true),
            TabAdoptionAction::kCloseImmediately);
}

TEST(ShaarWindowsTabsHandlersTest,
     FinalizeWindowReentrancyEmitsSingleClosedEventAndReleasesEngine) {
  struct State {
    shaar_engine* engine = nullptr;
    shaar_window* first = nullptr;
    shaar_window* second = nullptr;
    int first_closed = 0;
    int second_closed = 0;
    shaar_error_code reenter_close_status = SHAAR_OK;
    shaar_error_code second_close_status = SHAAR_INVALID_ARGUMENT;
    shaar_engine* owner_during_event = nullptr;
    bool released = false;
  };
  State state;
  static constexpr char kDataRoot[] = ".";
  static constexpr char kFirst[] = "reenter-win-1";
  static constexpr char kSecond[] = "reenter-win-2";
  shaar_config config = {};
  config.size = sizeof(config);
  config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
  config.requested_minor = SHAAR_ENGINE_ABI_MINOR;
  config.data_root = {kDataRoot, sizeof(kDataRoot) - 1};
  config.event_context = &state;
  config.on_event = [](void* context, const shaar_event* event) {
    auto* s = static_cast<State*>(context);
    if (!event || event->kind != SHAAR_EVENT_WINDOW)
      return;
    const std::string_view window_id(event->window_id.data,
                                     event->window_id.size);
    if (window_id == kFirst) {
      ++s->first_closed;
      s->owner_during_event = Registry().FindWindowOwner(s->first);
      // Re-entering FinalizeWindow for the same window must be a no-op.
      FinalizeWindowForTesting(s->first);
      shaar_error error = {.size = sizeof(shaar_error)};
      s->reenter_close_status = shaar_window_close(s->first, &error);
      // Closing a sibling window synchronously must not invalidate state.
      if (s->second)
        s->second_close_status = shaar_window_close(s->second, &error);
    } else if (window_id == kSecond) {
      ++s->second_closed;
      // Releasing the engine inside the callback must remain safe.
      if (!s->released && s->engine) {
        s->released = true;
        shaar_engine_release(s->engine);
      }
    }
  };
  shaar_engine* engine = nullptr;
  shaar_error error = {.size = sizeof(shaar_error)};
  ASSERT_EQ(shaar_engine_create(&config, &engine, &error), SHAAR_OK);
  state.engine = engine;
  ASSERT_EQ(shaar_window_open(engine, SHAAR_WINDOW_REGULAR, nullptr,
                              {kFirst, sizeof(kFirst) - 1}, &state.first,
                              &error),
            SHAAR_OK);
  ASSERT_EQ(shaar_window_open(engine, SHAAR_WINDOW_REGULAR, nullptr,
                              {kSecond, sizeof(kSecond) - 1}, &state.second,
                              &error),
            SHAAR_OK);
  SetWindowProfileIDForTesting(state.first, "profile-reenter");
  SetWindowProfileIDForTesting(state.second, "profile-reenter");

  FinalizeWindowForTesting(state.first);
  FinalizeWindowForTesting(state.first);
  if (!state.released) {
    state.released = true;
    shaar_engine_release(engine);
  }
  EXPECT_EQ(state.first_closed, 1);
  EXPECT_EQ(state.second_closed, 1);
  EXPECT_EQ(state.owner_during_event, nullptr);
  EXPECT_EQ(state.reenter_close_status, SHAAR_NOT_FOUND);
  EXPECT_EQ(state.second_close_status, SHAAR_OK);
}

TEST(ShaarWindowsTabsHandlersTest,
     CleanupTabReentrancyEmitsSingleClosedEvent) {
  struct State {
    uint64_t serial = 0;
    int tab_closed = 0;
  };
  State state;
  static constexpr char kDataRoot[] = ".";
  static constexpr char kWindow[] = "reenter-tab-win";
  shaar_config config = {};
  config.size = sizeof(config);
  config.requested_major = SHAAR_ENGINE_ABI_MAJOR;
  config.requested_minor = SHAAR_ENGINE_ABI_MINOR;
  config.data_root = {kDataRoot, sizeof(kDataRoot) - 1};
  config.event_context = &state;
  config.on_event = [](void* context, const shaar_event* event) {
    auto* s = static_cast<State*>(context);
    if (!event || event->kind != SHAAR_EVENT_TAB)
      return;
    ++s->tab_closed;
    CleanupTabForTesting(s->serial);
  };
  shaar_engine* engine = nullptr;
  shaar_error error = {.size = sizeof(shaar_error)};
  ASSERT_EQ(shaar_engine_create(&config, &engine, &error), SHAAR_OK);
  EngineHandle guard(engine, shaar_engine_release);
  shaar_window* window = nullptr;
  ASSERT_EQ(shaar_window_open(engine, SHAAR_WINDOW_REGULAR, nullptr,
                              {kWindow, sizeof(kWindow) - 1}, &window, &error),
            SHAAR_OK);
  state.serial =
      RegisterTabForTesting(engine, window, "profile-reenter", "tab-reenter-1");
  ASSERT_NE(state.serial, 0u);
  CleanupTabForTesting(state.serial);
  CleanupTabForTesting(state.serial);
  EXPECT_EQ(state.tab_closed, 1);
  EXPECT_EQ(shaar_window_close(window, &error), SHAAR_OK);
}

TEST(ShaarWindowsTabsHandlersTest,
     UnbindWindowClearsWindowAndTabRegistryEntries) {
  BrowserTabRegistryImpl registry;
  auto* const engine = reinterpret_cast<shaar_engine*>(0x101);
  auto* const window = reinterpret_cast<shaar_window*>(0x202);
  auto* const tab = reinterpret_cast<shaar_tab*>(0x303);
  ASSERT_TRUE(registry.ReserveWindow(engine, window, "unbind-win"));
  ASSERT_TRUE(registry.ReserveTab(engine, window, tab, "unbind-tab"));
  EXPECT_EQ(registry.FindWindowOwner(window), engine);
  EXPECT_EQ(registry.FindTabWindow(tab), window);
  registry.UnbindWindow(engine, window);
  EXPECT_EQ(registry.FindWindowOwner(window), nullptr);
  EXPECT_EQ(registry.FindTabWindow(tab), nullptr);
  EXPECT_FALSE(registry.WindowCloseReady(engine, window));
}

}  // namespace
}  // namespace shaar::windows_tabs
