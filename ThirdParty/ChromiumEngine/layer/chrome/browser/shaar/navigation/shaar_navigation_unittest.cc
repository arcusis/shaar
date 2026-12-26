// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

#include "chrome/browser/shaar/navigation/shaar_navigation.h"
#include "chrome/browser/shaar/navigation/shaar_local_file_url.h"

#include <algorithm>
#include <string>

#include "testing/gtest/include/gtest/gtest.h"
#include "ui/base/page_transition_types.h"

namespace shaar::navigation {
namespace {

class FakeBackend final : public Backend {
 public:
  shaar_error_code Navigate(const std::string& url,
                            bool user_initiated) override {
    navigated_url = url;
    was_user_initiated = user_initiated;
    return SHAAR_OK;
  }
  shaar_error_code Go(bool forward) override {
    went_forward = forward;
    return history_available ? SHAAR_OK : SHAAR_CONFLICT;
  }
  shaar_error_code Reload(bool bypass_cache) override {
    did_bypass_cache = bypass_cache;
    return SHAAR_OK;
  }
  shaar_error_code Stop() override {
    did_stop = true;
    return SHAAR_OK;
  }
  shaar_error_code ExitFullscreen() override {
    ++fullscreen_exits;
    return SHAAR_OK;
  }

  std::string navigated_url;
  bool was_user_initiated = false;
  bool went_forward = false;
  bool history_available = true;
  bool did_bypass_cache = false;
  bool did_stop = false;
  int fullscreen_exits = 0;
};

shaar_bytes Bytes(const std::string& value) {
  return {value.data(), value.size()};
}

TEST(ShaarNavigationHandlerTest,
     NavigatePreservesGestureAndRedactsCredentials) {
  FakeBackend backend;
  const std::string args =
      R"({"schemaVersion":1,"url":"https://user:secret@example.test/path","userInitiated":true})";
  std::string reason;

  EXPECT_EQ(
      HandleCommand(&backend, SHAAR_OP_TAB_NAVIGATE, Bytes(args), &reason),
      SHAAR_OK);
  EXPECT_EQ(backend.navigated_url, "https://example.test/path");
  EXPECT_TRUE(backend.was_user_initiated);
  EXPECT_TRUE(reason.empty());
}

TEST(ShaarNavigationHandlerTest,
     RejectsBlockedSchemesUnknownFieldsAndBadTypes) {
  FakeBackend backend;
  std::string reason;
  const std::string blocked =
      R"json({"schemaVersion":1,"url":"javascript:alert(1)","userInitiated":true})json";
  EXPECT_EQ(
      HandleCommand(&backend, SHAAR_OP_TAB_NAVIGATE, Bytes(blocked), &reason),
      SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(reason, "scheme_blocked");

  const std::string extra =
      R"({"schemaVersion":1,"direction":"back","unexpected":false})";
  EXPECT_EQ(HandleCommand(&backend, SHAAR_OP_TAB_GO, Bytes(extra), &reason),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(reason, "unknown_argument_field");

  const std::string wrong_type =
      R"({"schemaVersion":1,"direction":"sideways"})";
  EXPECT_EQ(
      HandleCommand(&backend, SHAAR_OP_TAB_GO, Bytes(wrong_type), &reason),
      SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(reason, "invalid_history_direction");
}

TEST(ShaarNavigationHandlerTest,
     URLPolicyRejectsEmptyControlAndMalformedHostPort) {
  std::string canonical;
  EXPECT_EQ(ValidateURL("", &canonical), SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(ValidateURL("https://example.test/a\n", &canonical),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(ValidateURL("https://example.test:99999/", &canonical),
            SHAAR_INVALID_ARGUMENT);
  EXPECT_EQ(ValidateURL("data:text/html,blocked", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateURL("file:///etc/passwd", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateURL("https://example.test/", &canonical), SHAAR_OK);
  EXPECT_EQ(canonical, "https://example.test/");
}

TEST(ShaarNavigationHandlerTest, TheAddressOfASourcePageHasNoCredentials) {
  EXPECT_EQ(PageReadableURL(GURL("view-source:https://name:word@site.test/a")),
            "view-source:https://site.test/a");
  EXPECT_EQ(PageReadableURL(GURL("view-source:")), "");
}

TEST(ShaarNavigationHandlerTest, ReportsHistoryBoundaryAndMapsReloadModes) {
  FakeBackend backend;
  std::string reason;
  const std::string back = R"({"schemaVersion":1,"direction":"back"})";
  backend.history_available = false;
  EXPECT_EQ(HandleCommand(&backend, SHAAR_OP_TAB_GO, Bytes(back), &reason),
            SHAAR_CONFLICT);
  EXPECT_EQ(reason, "no_back_entry");

  const std::string reload = R"({"schemaVersion":1,"mode":"bypass_cache"})";
  EXPECT_EQ(
      HandleCommand(&backend, SHAAR_OP_TAB_RELOAD, Bytes(reload), &reason),
      SHAAR_OK);
  EXPECT_TRUE(backend.did_bypass_cache);

  const std::string normal = R"({"schemaVersion":1,"mode":"normal"})";
  EXPECT_EQ(
      HandleCommand(&backend, SHAAR_OP_TAB_RELOAD, Bytes(normal), &reason),
      SHAAR_OK);
  EXPECT_FALSE(backend.did_bypass_cache);
}

TEST(ShaarNavigationHandlerTest,
     ReloadDuringNavigationKeepsPendingDestination) {
  const GURL committed("https://example.test/previous");
  const GURL pending("https://example.test/slow");
  EXPECT_EQ(ReloadTargetURL(pending, committed), pending);
  EXPECT_EQ(ReloadTargetURL(GURL(), committed), committed);
  const auto normal = MakePendingReloadParams(pending, false);
  EXPECT_EQ(normal.url, pending);
  EXPECT_TRUE(ui::PageTransitionTypeIncludingQualifiersIs(
      normal.transition_type, ui::PAGE_TRANSITION_RELOAD));
  EXPECT_EQ(normal.reload_type, content::ReloadType::NORMAL);
  EXPECT_FALSE(normal.should_replace_current_entry);
  const auto bypass = MakePendingReloadParams(pending, true);
  EXPECT_EQ(bypass.reload_type, content::ReloadType::BYPASSING_CACHE);
  EXPECT_FALSE(bypass.should_replace_current_entry);
}

TEST(ShaarNavigationHandlerTest, StopIsDispatchedAndNullBackendIsNotFound) {
  FakeBackend backend;
  std::string reason;
  const std::string stop = R"({"schemaVersion":1})";
  EXPECT_EQ(HandleCommand(&backend, SHAAR_OP_TAB_STOP, Bytes(stop), &reason),
            SHAAR_OK);
  EXPECT_TRUE(backend.did_stop);
  EXPECT_EQ(HandleCommand(nullptr, SHAAR_OP_TAB_STOP, Bytes(stop), &reason),
            SHAAR_NOT_FOUND);
  EXPECT_EQ(reason, "tab_not_found");
}

TEST(ShaarNavigationHandlerTest, FullscreenExitIsSeparateFromStopAndEvaluate) {
  ShaarModuleRegistry registry;
  shaar_navigation_register(&registry);
  EXPECT_NE(registry.Find(SHAAR_OP_TAB_EXIT_FULLSCREEN), nullptr);
  EXPECT_EQ(registry.Find(SHAAR_OP_TAB_EVALUATE), nullptr);

  FakeBackend backend;
  std::string reason;
  const std::string args = R"({"schemaVersion":1})";
  EXPECT_EQ(HandleCommand(&backend, SHAAR_OP_TAB_EXIT_FULLSCREEN, Bytes(args),
                          &reason),
            SHAAR_OK);
  EXPECT_EQ(backend.fullscreen_exits, 1);
  EXPECT_FALSE(backend.did_stop);
  EXPECT_EQ(HandleCommand(nullptr, SHAAR_OP_TAB_EXIT_FULLSCREEN, Bytes(args),
                          &reason),
            SHAAR_NOT_FOUND);
}

TEST(ShaarNavigationHandlerTest, InvalidFullscreenExitCannotReachBackend) {
  FakeBackend backend;
  std::string reason;
  for (const char* args : {"{}", R"({"schemaVersion":2})",
                           R"({"schemaVersion":true})",
                           R"({"schemaVersion":"1"})",
                           R"({"schemaVersion":1,"tabID":"other"})",
                           R"({"schemaVersion":1,"willCauseResize":true})"}) {
    EXPECT_EQ(HandleCommand(&backend, SHAAR_OP_TAB_EXIT_FULLSCREEN, Bytes(args),
                            &reason),
              SHAAR_INVALID_ARGUMENT);
  }
  EXPECT_EQ(backend.fullscreen_exits, 0);
  EXPECT_FALSE(backend.did_stop);
}

TEST(ShaarNavigationHandlerTest, ChromeBrandIsScopedToWebStoreOrigin) {
  EXPECT_TRUE(IsChromeWebStoreURL(GURL("https://chromewebstore.google.com/detail/example")));
  EXPECT_FALSE(IsChromeWebStoreURL(GURL("http://chromewebstore.google.com/")));
  EXPECT_FALSE(IsChromeWebStoreURL(GURL("https://chromewebstore.google.com:8443/")));
  EXPECT_FALSE(IsChromeWebStoreURL(GURL("https://sub.chromewebstore.google.com/")));
  EXPECT_FALSE(IsChromeWebStoreURL(GURL("https://example.com/")));

  const auto override = ChromeWebStoreUserAgentOverride();
  ASSERT_TRUE(override.ua_metadata_override.has_value());
  const auto& metadata = *override.ua_metadata_override;
  const auto has_chrome_brand = [](const auto& brands) {
    return std::any_of(brands.begin(), brands.end(), [](const auto& brand) {
      return brand.brand == "Google Chrome";
    });
  };
  EXPECT_TRUE(has_chrome_brand(metadata.brand_version_list));
  EXPECT_TRUE(has_chrome_brand(metadata.brand_full_version_list));
  EXPECT_NE(override.ua_string_override.find("Chrome/"), std::string::npos);
}

TEST(ShaarNavigationHandlerTest, OpenTabURLAllowsOnlySafeLocalFiles) {
  std::string canonical;
  EXPECT_EQ(ValidateOpenTabURL("file:///Users/example/page.html", &canonical),
            SHAAR_OK);
  EXPECT_EQ(canonical, "file:///Users/example/page.html");
  EXPECT_EQ(ValidateOpenTabURL("file:///Users/example/single.mht", &canonical),
            SHAAR_OK);
  EXPECT_EQ(
      ValidateOpenTabURL(
          "file:///Users/example/%D7%A2%D7%9E%D7%95%D7%93%20%D7%9E%D7%A7%D7%95%D7%9E%D7%99.html",
          &canonical),
      SHAAR_OK);
  EXPECT_EQ(
      ValidateOpenTabURL("file://localhost/Users/example/page.html", &canonical),
      SHAAR_OK);

  EXPECT_EQ(ValidateOpenTabURL("file:///", &canonical), SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file:///Users/example/", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file://remote.example/share/a.html", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file:///Users/example/a.html?x=1", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file:///Users/example/a.html#top", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file://u:p@localhost/a.html", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file://u@/a.html", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file://127.0.0.1/a.html", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file://[::1]/a.html", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file://localhost:8080/a.html", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file:///Users/example/a%00.html", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file:///Users/example/../etc/passwd", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file:///Users/example/%2e%2e/etc/passwd", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("file:///Users/example/sub%2f..%2fa.html", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("FILE://remote.example/a.html", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("FILE:///Users/example/a.html", &canonical),
            SHAAR_OK);
  EXPECT_EQ(ValidateOpenTabURL("javascript:alert(1)", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("data:text/html,hi", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("chrome://settings", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateOpenTabURL("devtools://devtools/bundled/inspector.html", &canonical),
            SHAAR_POLICY_BLOCKED);

  // Navigation command and default shaar_tab_open keep blocking file: URLs.
  EXPECT_EQ(ValidateURL("file:///Users/example/page.html", &canonical),
            SHAAR_POLICY_BLOCKED);
  EXPECT_EQ(ValidateURL("FILE:///Users/example/page.html", &canonical),
            SHAAR_POLICY_BLOCKED);
}

TEST(ShaarNavigationHandlerTest, SharedLocalFileURLValidatorChecksRawAndParsed) {
  const auto allowed = [](std::string_view raw) {
    return IsAllowedLocalFileURL(raw, GURL(raw));
  };
  EXPECT_TRUE(allowed("file:///tmp/example/document.html"));
  EXPECT_TRUE(allowed("file://localhost/tmp/example/document.html"));
  EXPECT_TRUE(allowed("FILE:///tmp/example/document.html"));

  EXPECT_FALSE(allowed("https://example.test/document.html"));
  EXPECT_FALSE(allowed("file:///"));
  EXPECT_FALSE(allowed("file:///tmp/example/"));
  EXPECT_FALSE(allowed("file://remote.example/tmp/document.html"));
  EXPECT_FALSE(allowed("file:///tmp/example/document.html?q=1"));
  EXPECT_FALSE(allowed("file:///tmp/example/document.html#top"));
  EXPECT_FALSE(allowed("file:///tmp/example/../secret.html"));
  EXPECT_FALSE(allowed("file:///tmp/example/%2e%2e/secret.html"));
  EXPECT_FALSE(allowed("file:///tmp/example/sub%2f..%2fsecret.html"));
  EXPECT_FALSE(allowed("file:///tmp/example/a%00.html"));
}

}  // namespace
}  // namespace shaar::navigation
